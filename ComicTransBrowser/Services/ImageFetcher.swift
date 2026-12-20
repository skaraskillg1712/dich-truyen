import Foundation
import UIKit
import WebKit

actor ImageFetcher {
    static let shared = ImageFetcher()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let session: URLSession

    private let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    init() {
        memoryCache.countLimit = 18
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 36
        config.httpShouldSetCookies = true
        config.requestCachePolicy = .returnCacheDataElseLoad
        self.session = URLSession(configuration: config)
    }

    func fetchImage(
        dataURLOrNil: String?,
        imageURLString: String?,
        pageURLString: String?,
        expectedNaturalWidth: Int = 0,
        expectedNaturalHeight: Int = 0
    ) async throws -> UIImage {
        // Tầng 1: Nếu JS trích xuất trực tiếp được base64 từ <canvas>, blob:, hoặc fetch(force-cache) trong WebKit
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

        // Tầng 2: Tải bằng URLSession giả lập chuẩn header thẻ <img> của Safari (TUYỆT ĐỐI KHÔNG gửi header Origin gây kích hoạt bẫy Anti-Hotlink!)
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

        let cookies = await readWebKitCookies(for: url, pageURLString: pageURLString)
        var request = URLRequest(url: url)
        request.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/webp,image/avif,image/apng,image/svg+xml,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("vi-VN,vi;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        request.setValue("image", forHTTPHeaderField: "Sec-Fetch-Dest")
        request.setValue("no-cors", forHTTPHeaderField: "Sec-Fetch-Mode")

        if let pageStr = pageURLString, !pageStr.isEmpty {
            request.setValue(pageStr, forHTTPHeaderField: "Referer")
            if let pageHost = URL(string: pageStr)?.host?.lowercased(),
               let imgHost = url.host?.lowercased() {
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

        var lastError: Error = URLError(.badServerResponse)
        let retryDelays: [UInt64] = [0, 350_000_000, 850_000_000]

        for (attempt, delayNs) in retryDelays.enumerated() {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            do {
                // Nếu lần 2 bị chặn vì Referer đầy đủ, thử gửi Referer chỉ gồm domain gốc (chính sách strict-origin-when-cross-origin)
                if attempt == 2, let pageStr = pageURLString,
                   let pURL = URL(string: pageStr), let scheme = pURL.scheme, let host = pURL.host {
                    request.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
                }

                let (data, response) = try await session.data(for: request)
                if let httpResp = response as? HTTPURLResponse, !(200...299).contains(httpResp.statusCode) {
                    lastError = URLError(.badServerResponse)
                    continue
                }
                guard let image = UIImage(data: data) else {
                    lastError = URLError(.cannotDecodeContentData)
                    continue
                }

                // Kiểm tra chống ảnh giả Anti-Hotlink: Nhiều server truyện trả HTTP 200 nhưng là tấm ảnh cảnh báo nhỏ xíu 100x100 hoặc 400x120 không có thoại!
                guard isDimensionPlausible(image: image, expectedW: expectedNaturalWidth, expectedH: expectedNaturalHeight) else {
                    lastError = URLError(.resourceUnavailable)
                    continue
                }

                memoryCache.setObject(image, forKey: rawURL as NSString)
                return image
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    /// Đối chiếu kích thước ảnh tải về với kích thước ảnh thật đang hiển thị trên WebView để bắt bài ảnh giả Anti-Hotlink
    private func isDimensionPlausible(image: UIImage, expectedW: Int, expectedH: Int) -> Bool {
        let pixelW = Int(image.size.width * image.scale)
        let pixelH = Int(image.size.height * image.scale)
        guard pixelW >= 64, pixelH >= 36 else { return false }

        guard expectedW >= 240, expectedH >= 120 else {
            return true
        }

        // Nếu ảnh tải về bé hơn 42% chiều ngang hoặc 35% chiều dọc so với ảnh thật trên trang -> chắc chắn là ảnh rỗng/banner Anti-Hotlink!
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

    func fetchRawImageData(imageURLString: String, pageURLString: String?) async throws -> Data {
        let img = try await fetchImage(dataURLOrNil: nil, imageURLString: imageURLString, pageURLString: pageURLString)
        if let jpg = img.jpegData(compressionQuality: 0.9) {
            return jpg
        }
        if let png = img.pngData() {
            return png
        }
        throw URLError(.cannotDecodeContentData)
    }

    func clearCache() {
        memoryCache.removeAllObjects()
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
