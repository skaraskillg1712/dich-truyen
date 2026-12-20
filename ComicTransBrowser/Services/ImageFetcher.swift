import Foundation
import UIKit
import WebKit

actor ImageFetcher {
    static let shared = ImageFetcher()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let session: URLSession
    /// Ghi nhớ các máy chủ CDN chặn tải ngầm / treo timeout (-1001) để từ ảnh thứ 2 trở đi chuyển thẳng sang chụp khung thật trong 0ms!
    private var blockedHotlinkHosts: [String: Date] = [:]

    private let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    init() {
        memoryCache.countLimit = 20
        let config = URLSessionConfiguration.default
        // Timeout ngắn 3.6 giây để KHÔNG BAO GIỜ bắt người dùng chờ 18-54 giây gây lỗi -1001 trên các web khóa CDN!
        config.timeoutIntervalForRequest = 3.6
        config.timeoutIntervalForResource = 7.0
        config.httpShouldSetCookies = true
        config.requestCachePolicy = .returnCacheDataElseLoad
        self.session = URLSession(configuration: config)
    }

    func fetchImage(
        dataURLOrNil: String?,
        imageURLString: String?,
        pageURLString: String?,
        expectedNaturalWidth: Int = 0,
        expectedNaturalHeight: Int = 0,
        bypassBlockedHostFastFail: Bool = false
    ) async throws -> UIImage {
        // Tầng 1: Base64 trực tiếp từ WebKit (<canvas>, blob:, cùng domain hoặc CORS cache) -> 0ms không tốn mạng!
        if let dataURL = dataURLOrNil, dataURL.hasPrefix("data:image/"),
           let commaIdx = dataURL.firstIndex(of: ",") {
            let base64Part = String(dataURL[dataURL.index(after: commaIdx)...])
            if let data = Data(base64Encoded: base64Part, options: .ignoreUnknownCharacters),
               let img = UIImage(data: data) {
                if let key = imageURLString, !key.isEmpty, !key.hasPrefix("canvas:"), !key.hasPrefix("snapshot:") {
                    memoryCache.setObject(img, forKey: key as NSString)
                }
                return img
            }
        }

        // Tầng 2: Tải qua URLSession
        guard let rawURL = imageURLString, !rawURL.isEmpty,
              rawURL.hasPrefix("http"),
              let url = URL(string: rawURL) else {
            throw URLError(.badURL)
        }

        if let cached = memoryCache.object(forKey: rawURL as NSString) {
            if isDimensionPlausible(image: cached, expectedW: expectedNaturalWidth, expectedH: expectedNaturalHeight) {
                return cached
            } else {
                memoryCache.removeObject(forKey: rawURL as NSString)
            }
        }

        let imgHost = url.host?.lowercased() ?? ""
        if !bypassBlockedHostFastFail, !imgHost.isEmpty, let blockedAt = blockedHotlinkHosts[imgHost] {
            if Date().timeIntervalSince(blockedAt) < 900 {
                // Máy chủ này đã bị phát hiện chặn tải ngầm / treo mạng -> Bỏ qua ngay trong 0ms để dùng chế độ quét khung màn hình thật tức thì!
                throw URLError(.resourceUnavailable)
            } else {
                blockedHotlinkHosts.removeValue(forKey: imgHost)
            }
        }

        let cookies = await readWebKitCookies(for: url, pageURLString: pageURLString)
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.6
        request.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/webp,image/avif,image/apng,image/svg+xml,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        request.setValue("image", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue("no-cors", forHTTPHeaderField: "Sec-Fetch-Mode")

        if let pageStr = pageURLString, !pageStr.isEmpty {
            request.setValue(pageStr, forHTTPHeaderField: "Referer")
            if let pageHost = URL(string: pageStr)?.host?.lowercased() {
                request.setValue(pageHost == imgHost ? "same-origin" : "cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
            } else {
                request.setValue("cross-site", forHTTPHeaderField: "Sec-Fetch-Site")
            }
        }

        if !cookies.isEmpty {
            let cookieHeaders = HTTPCookie.requestHeaderFields(with: cookies)
            for (k, v) in cookieHeaders {
                request.setValue(v, forHTTPHeaderField: k)
            }
        }

        do {
            let (data, response) = try await session.data(for: request)
            if let httpResp = response as? HTTPURLResponse, !(200...299).contains(httpResp.statusCode) {
                if [401, 403, 404, 429, 451].contains(httpResp.statusCode), !imgHost.isEmpty {
                    blockedHotlinkHosts[imgHost] = Date()
                }
                throw URLError(.badServerResponse)
            }

            guard let image = UIImage(data: data) else {
                throw URLError(.cannotDecodeContentData)
            }

            guard isDimensionPlausible(image: image, expectedW: expectedNaturalWidth, expectedH: expectedNaturalHeight) else {
                if !imgHost.isEmpty {
                    blockedHotlinkHosts[imgHost] = Date()
                }
                throw URLError(.resourceUnavailable)
            }

            memoryCache.setObject(image, forKey: rawURL as NSString)
            return image
        } catch {
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorTimedOut {
                // Ghi nhớ máy chủ treo kết nối (-1001) để toàn bộ các ảnh tiếp theo không bao giờ bị chậm 3.6s nữa!
                if !imgHost.isEmpty {
                    blockedHotlinkHosts[imgHost] = Date()
                }
            }
            throw error
        }
    }

    private func isDimensionPlausible(image: UIImage, expectedW: Int, expectedH: Int) -> Bool {
        let pixelW = Int(image.size.width * image.scale)
        let pixelH = Int(image.size.height * image.scale)
        guard pixelW >= 64, pixelH >= 36 else { return false }

        guard expectedW >= 240, expectedH >= 120 else {
            return true
        }

        if Double(pixelW) < Double(expectedW) * 0.42 || Double(pixelH) < Double(expectedH) * 0.35 {
            return false
        }

        let expectedAspect = Double(expectedW) / Double(max(1, expectedH))
        let actualAspect = Double(pixelW) / Double(max(1, pixelH))
        let ratioDiff = max(expectedAspect / max(0.01, actualAspect), actualAspect / max(0.01, expectedAspect))
        if ratioDiff > 1.75 {
            return false
        }

        return true
    }

    func clearCache() {
        memoryCache.removeAllObjects()
        blockedHotlinkHosts.removeAll()
    }

    @MainActor
    private func readWebKitCookies(for url: URL, pageURLString: String?) async -> [HTTPCookie] {
        let allCookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let imgHost = url.host?.lowercased() ?? ""
        let pageHost = (pageURLString.flatMap { URL(string: $0)?.host?.lowercased() }) ?? ""

        return allCookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !domain.isEmpty else { return false }
            let matchImg = !imgHost.isEmpty && (imgHost == domain || imgHost.hasSuffix("." + domain))
            let matchPage = !pageHost.isEmpty && (pageHost == domain || pageHost.hasSuffix("." + domain)) && cookie.name.lowercased().contains("cf_")
            return matchImg || matchPage
        }
    }
}
