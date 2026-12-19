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
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        config.httpShouldSetCookies = true
        config.requestCachePolicy = .returnCacheDataElseLoad
        self.session = URLSession(configuration: config)
    }

    func fetchImage(
        dataURLOrNil: String?,
        imageURLString: String?,
        pageURLString: String?
    ) async throws -> UIImage {
        // Tầng 1: Nếu JS trích xuất trực tiếp được base64 (cùng domain, CORS mở hoặc blob:)
        if let dataURL = dataURLOrNil, dataURL.hasPrefix("data:image/"),
           let commaIdx = dataURL.firstIndex(of: ",") {
            let base64Part = String(dataURL[dataURL.index(after: commaIdx)...])
            if let data = Data(base64Encoded: base64Part, options: .ignoreUnknownCharacters),
               let img = UIImage(data: data) {
                if let key = imageURLString, !key.isEmpty {
                    memoryCache.setObject(img, forKey: key as NSString)
                }
                return img
            }
        }

        // Tầng 2: Tải trực tiếp bằng URLSession kèm Cookie của WKWebView + Referer chống chặn hotlink
        guard let rawURL = imageURLString, !rawURL.isEmpty,
              let url = URL(string: rawURL) else {
            throw URLError(.badURL)
        }

        if let cached = memoryCache.object(forKey: rawURL as NSString) {
            return cached
        }

        let cookies = await readWebKitCookies(for: url)
        var request = URLRequest(url: url)
        request.setValue(safariUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        if let pageStr = pageURLString, !pageStr.isEmpty {
            request.setValue(pageStr, forHTTPHeaderField: "Referer")
            if let pageURL = URL(string: pageStr),
               let scheme = pageURL.scheme,
               let host = pageURL.host {
                request.setValue("\(scheme)://\(host)", forHTTPHeaderField: "Origin")
            }
        }

        if !cookies.isEmpty {
            let cookieHeaders = HTTPCookie.requestHeaderFields(with: cookies)
            for (k, v) in cookieHeaders {
                request.setValue(v, forHTTPHeaderField: k)
            }
        }

        var lastError: Error = URLError(.badServerResponse)
        let retryDelays: [UInt64] = [0, 400_000_000, 950_000_000]

        for (attempt, delayNs) in retryDelays.enumerated() {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            do {
                let (data, response) = try await session.data(for: request)
                if let httpResp = response as? HTTPURLResponse, !(200...299).contains(httpResp.statusCode) {
                    lastError = URLError(.badServerResponse)
                    continue
                }
                guard let image = UIImage(data: data) else {
                    lastError = URLError(.cannotDecodeContentData)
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
    private func readWebKitCookies(for url: URL) async -> [HTTPCookie] {
        let allCookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        guard let host = url.host?.lowercased() else { return [] }
        return allCookies.filter { cookie in
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return host == domain || host.hasSuffix("." + domain)
        }
    }
}
