import Foundation
import SwiftUI
import WebKit

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
final class BrowserViewModel: NSObject, ObservableObject {
    @Published var addressText: String = ""
    @Published var currentURLString: String = ""
    @Published var pageTitle: String = "Trình duyệt Dịch Truyện"
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0

    @Published var overlaysVisible: Bool = true
    @Published var translatedCount: Int = 0
    @Published var pendingCount: Int = 0
    @Published var blockedAdsCount: Int = 0
    @Published var zapAdMode: Bool = false
    @Published var lastEngineLabel: String = "Offline"
    @Published var isSavingChapter: Bool = false

    fileprivate(set) var webView: WKWebView?
    weak var translationCoordinator: TranslationCoordinator?
    weak var settingsStore: AppSettingsStore?

    private var kvoObservations: [NSKeyValueObservation] = []
    private var hasLoadedInitialPage = false
    /// Đánh dấu lần chuyển trang do chính người dùng gõ thanh địa chỉ hoặc chọn Dấu trang
    private var allowNextCrossDomainLoadUntil: Date = .distantPast

    func attach(coordinator: TranslationCoordinator, settings: AppSettingsStore) {
        self.translationCoordinator = coordinator
        self.settingsStore = settings
        syncJSConfig()
    }

    func ensureWebViewCreated() -> WKWebView {
        if let existing = webView {
            return existing
        }

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let contentController = WKUserContentController()
        // Chạy khiên khóa popup & quảng cáo ngay từ .atDocumentStart (trước mọi script quảng cáo của trang)
        let earlyShieldScript = WKUserScript(
            source: ComicScannerScript.earlyShieldSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        let scannerScript = WKUserScript(
            source: ComicScannerScript.source,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        contentController.addUserScript(earlyShieldScript)
        contentController.addUserScript(scannerScript)
        contentController.add(WeakScriptMessageHandler(target: self), name: "comicTrans")
        config.userContentController = contentController

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.allowsBackForwardNavigationGestures = true
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.customUserAgent =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

        setupObservers(for: wv)
        self.webView = wv

        let adBlockOn = settingsStore?.adBlockEnabled ?? true
        Task {
            await AdBlockRules.apply(to: contentController, enabled: adBlockOn)
        }

        if !hasLoadedInitialPage {
            hasLoadedInitialPage = true
            let startURL = settingsStore?.homeURL ?? "https://m.baozimh.com"
            loadInput(startURL)
        }

        return wv
    }

    private func setupObservers(for wv: WKWebView) {
        kvoObservations.removeAll()

        kvoObservations.append(wv.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in self?.canGoBack = view.canGoBack }
        })
        kvoObservations.append(wv.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in self?.canGoForward = view.canGoForward }
        })
        kvoObservations.append(wv.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in self?.isLoading = view.isLoading }
        })
        kvoObservations.append(wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in self?.estimatedProgress = view.estimatedProgress }
        })
        kvoObservations.append(wv.observe(\.title, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in
                if let t = view.title, !t.isEmpty {
                    self?.pageTitle = t
                }
            }
        })
        kvoObservations.append(wv.observe(\.url, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in
                if let u = view.url?.absoluteString, !u.isEmpty {
                    self?.currentURLString = u
                    self?.addressText = u
                }
            }
        })
    }

    func loadInput(_ rawInput: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let targetURL: URL?
        if let direct = URL(string: trimmed), let scheme = direct.scheme,
           (scheme == "http" || scheme == "https") {
            targetURL = direct
        } else if !trimmed.contains(" ") && trimmed.contains(".") {
            targetURL = URL(string: "https://\(trimmed)")
        } else {
            var comps = URLComponents(string: "https://www.google.com/search")
            comps?.queryItems = [URLQueryItem(name: "q", value: trimmed)]
            targetURL = comps?.url
        }

        guard let url = targetURL else { return }
        let wv = ensureWebViewCreated()
        allowNextCrossDomainLoadUntil = Date().addingTimeInterval(6.0)
        addressText = url.absoluteString
        wv.load(URLRequest(url: url))
    }

    func goBack() {
        allowNextCrossDomainLoadUntil = Date().addingTimeInterval(3.0)
        webView?.goBack()
    }

    func goForward() {
        allowNextCrossDomainLoadUntil = Date().addingTimeInterval(3.0)
        webView?.goForward()
    }

    func reload() {
        webView?.reload()
    }

    func refreshAdBlocker(enabled: Bool) {
        guard let controller = webView?.configuration.userContentController else { return }
        Task {
            await AdBlockRules.apply(to: controller, enabled: enabled)
            syncJSConfig()
        }
    }

    func toggleZapAdMode() {
        zapAdMode.toggle()
        syncJSConfig()
    }

    func syncJSConfig() {
        guard let wv = webView else { return }
        let autoOn = settingsStore?.autoTranslateOnScroll ?? true
        let adBlockOn = settingsStore?.adBlockEnabled ?? true
        let scale = settingsStore?.fontScale ?? 0.95
        let maxPx = settingsStore?.maxFontPx ?? 15.0
        let fontCSS = (settingsStore?.fontStyle ?? .comicChalk).cssFontFamily
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let js = """
        window.__ComicTrans && window.__ComicTrans.setConfig({
          autoTranslate: \(autoOn ? "true" : "false"),
          overlaysVisible: \(overlaysVisible ? "true" : "false"),
          adBlock: \(adBlockOn ? "true" : "false"),
          zapMode: \(zapAdMode ? "true" : "false"),
          fontScale: \(String(format: "%.2f", scale)),
          maxFontPx: \(String(format: "%.1f", maxPx)),
          fontFamily: "\(fontCSS)"
        });
        """
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    func toggleOverlays() {
        overlaysVisible.toggle()
        syncJSConfig()
    }

    func translateVisibleNow() {
        if !overlaysVisible {
            overlaysVisible = true
            syncJSConfig()
        }
        webView?.evaluateJavaScript(
            "window.__ComicTrans && window.__ComicTrans.translateVisibleNow();",
            completionHandler: nil
        )
    }

    func retranslateEntirePage() {
        translationCoordinator?.clearCaches()
        overlaysVisible = true
        syncJSConfig()
        webView?.evaluateJavaScript(
            "window.__ComicTrans && window.__ComicTrans.retranslateAll();",
            completionHandler: nil
        )
    }

    func clearZappedAdsOnCurrentSite() {
        webView?.evaluateJavaScript(
            "window.__ComicTrans && window.__ComicTrans.clearZappedAds();",
            completionHandler: nil
        )
    }

    func collectChapterImagesForOffline() async -> (title: String, pageURL: String, images: [String])? {
        guard let wv = webView else { return nil }
        let script = "window.__ComicTrans ? window.__ComicTrans.collectChapterImages() : null;"
        let rawResult: Any? = await withCheckedContinuation { continuation in
            wv.evaluateJavaScript(script) { result, _ in
                continuation.resume(returning: result)
            }
        }
        guard let dict = rawResult as? [String: Any],
              let images = dict["images"] as? [String],
              !images.isEmpty else {
            return nil
        }
        let title = (dict["title"] as? String) ?? pageTitle
        let pageURL = (dict["pageUrl"] as? String) ?? currentURLString
        return (title, pageURL, images)
    }

    // MARK: - So sánh tên miền gốc (Root Domain) để khóa chặt không cho trang truyện tự nhảy sang web quảng cáo khác

    fileprivate static func rootDomain(of host: String) -> String {
        let parts = host.lowercased().split(separator: ".").map(String.init)
        guard parts.count > 2 else { return parts.joined(separator: ".") }
        let secondLast = parts[parts.count - 2]
        let multiPartTLDs: Set<String> = ["com", "net", "org", "co", "gov", "edu"]
        if multiPartTLDs.contains(secondLast) && parts.last?.count == 2 && parts.count >= 3 {
            return parts.suffix(3).joined(separator: ".")
        }
        return parts.suffix(2).joined(separator: ".")
    }

    fileprivate static func isSearchEngineHost(_ host: String) -> Bool {
        let h = host.lowercased()
        return h.contains("google.") || h.contains("bing.com") || h.contains("duckduckgo.com") || h.contains("yahoo.com")
    }

    fileprivate static func isSafeVerificationHost(_ urlString: String) -> Bool {
        let s = urlString.lowercased()
        return s.contains("challenges.cloudflare.com") ||
               s.contains("turnstile") ||
               s.contains("recaptcha") ||
               s.contains("hcaptcha")
    }
}

// MARK: - WKNavigationDelegate & WKUIDelegate (Khóa tên miền gốc chống mất trang đang đọc 100%)

extension BrowserViewModel: WKNavigationDelegate, WKUIDelegate {

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        let scheme = (url.scheme ?? "").lowercased()
        // Chặn mọi custom URL scheme tự gọi mở App khác (Shopee, Lazada, App Store...)
        if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
            blockedAdsCount += 1
            decisionHandler(.cancel)
            return
        }

        let adBlockOn = settingsStore?.adBlockEnabled ?? true
        guard adBlockOn else {
            decisionHandler(.allow)
            return
        }

        let fullURL = url.absoluteString.lowercased()
        if Self.isSafeVerificationHost(fullURL) {
            decisionHandler(.allow)
            return
        }

        let currentHost = webView.url?.host?.lowercased() ?? ""
        let targetHost = url.host?.lowercased() ?? ""
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true

        // 1. Đối với khung con (<iframe>): Chặn sạch mọi iframe bên thứ 3 (nơi chứa 99% banner & script quảng cáo)
        if !isMainFrame {
            if targetHost.isEmpty || currentHost.isEmpty {
                decisionHandler(.allow)
                return
            }
            if Self.rootDomain(of: targetHost) != Self.rootDomain(of: currentHost) {
                blockedAdsCount += 1
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
            return
        }

        // 2. Đối với trang chính (Main Frame):
        // Cho phép nếu người dùng vừa gõ địa chỉ / bấm Dấu trang / bấm Back-Forward / đang ở Google Tìm kiếm
        if Date() < allowNextCrossDomainLoadUntil ||
           currentHost.isEmpty ||
           targetHost.isEmpty ||
           navigationAction.navigationType == .backForward ||
           navigationAction.navigationType == .reload ||
           Self.isSearchEngineHost(currentHost) {
            decisionHandler(.allow)
            return
        }

        let currentRoot = Self.rootDomain(of: currentHost)
        let targetRoot = Self.rootDomain(of: targetHost)

        // KHÓA TÊN MIỀN GỐC: Đang đọc truyện ở web A mà trang tự động nhảy hoặc gài bẫy sang domain B -> HỦY NGAY LẬP TỨC!
        // Giữ nguyên trang truyện đang đọc 100%, bất chấp bọn quảng cáo đổi tên miền mới mỗi ngày!
        if targetRoot != currentRoot {
            blockedAdsCount += 1
            decisionHandler(.cancel)
            return
        }

        // Chặn luôn các đường dẫn redirect quảng cáo nội bộ kiểu /ads/click, /out?url=...
        let pathAndQuery = ((url.path) + "?" + (url.query ?? "")).lowercased()
        if pathAndQuery.contains("/popunder") || pathAndQuery.contains("/tabunder") ||
           pathAndQuery.contains("/ads/click") || pathAndQuery.contains("/banner/click") {
            blockedAdsCount += 1
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        translatedCount = 0
        pendingCount = 0
        zapAdMode = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        syncJSConfig()
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let targetURL = navigationAction.request.url else { return nil }
        let adBlockOn = settingsStore?.adBlockEnabled ?? true

        if !adBlockOn {
            webView.load(URLRequest(url: targetURL))
            return nil
        }

        // Nếu đang bật khiên chặn: chỉ cho phép mở link cùng trang truyện (và không trùng chính URL hiện tại - chống Tab-Under!)
        let currentHost = webView.url?.host?.lowercased() ?? ""
        let targetHost = targetURL.host?.lowercased() ?? ""
        if !currentHost.isEmpty && !targetHost.isEmpty &&
           Self.rootDomain(of: currentHost) == Self.rootDomain(of: targetHost) {
            let cleanCur = (webView.url?.absoluteString ?? "").components(separatedBy: "#").first ?? ""
            let cleanTgt = targetURL.absoluteString.components(separatedBy: "#").first ?? ""
            if cleanCur != cleanTgt {
                webView.load(URLRequest(url: targetURL))
            } else {
                blockedAdsCount += 1
            }
        } else {
            blockedAdsCount += 1
        }
        return nil
    }
}

// MARK: - Nhận yêu cầu dịch từng ảnh từ JavaScript và trả tọa độ Tiếng Việt về WebView

extension BrowserViewModel: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "comicTrans",
              let body = message.body as? [String: Any],
              let msgType = body["type"] as? String else {
            return
        }

        if msgType == "stats" {
            translatedCount = (body["doneCount"] as? Int) ?? 0
            pendingCount = (body["pendingCount"] as? Int) ?? 0
            return
        }

        if msgType == "adBlocked" {
            blockedAdsCount += 1
            return
        }

        if msgType == "zapExited" {
            zapAdMode = false
            return
        }

        guard msgType == "translateImage",
              let requestId = body["requestId"] as? String,
              let imageKey = body["imageKey"] as? String else {
            return
        }

        let imageUrl = body["imageUrl"] as? String
        let pageUrl = body["pageUrl"] as? String
        let dataUrl = body["dataUrl"] as? String

        guard let coordinator = translationCoordinator else { return }
        let sourceLang = settingsStore?.sourceLanguage ?? .auto
        let engineMode = settingsStore?.engineMode ?? .appleOfflineFirst

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let uiImage = try await ImageFetcher.shared.fetchImage(
                    dataURLOrNil: dataUrl,
                    imageURLString: imageUrl,
                    pageURLString: pageUrl
                )
                let outcome = await coordinator.processComicImage(
                    uiImage,
                    imageKey: imageKey,
                    sourceLanguage: sourceLang,
                    engineMode: engineMode
                )
                self.lastEngineLabel = outcome.engineName

                let payload = WebImageTranslationPayload(
                    requestId: requestId,
                    imageKey: imageKey,
                    bubbles: outcome.bubbles,
                    engineUsed: outcome.engineName,
                    errorMessage: outcome.error
                )
                self.sendPayloadToWeb(payload)
            } catch {
                let payload = WebImageTranslationPayload(
                    requestId: requestId,
                    imageKey: imageKey,
                    bubbles: [],
                    engineUsed: "Lỗi tải ảnh",
                    errorMessage: error.localizedDescription
                )
                self.sendPayloadToWeb(payload)
            }
        }
    }

    private func sendPayloadToWeb(_ payload: WebImageTranslationPayload) {
        guard let wv = webView,
              let jsonData = try? JSONEncoder().encode(payload),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return
        }
        let js = "window.__ComicTrans && window.__ComicTrans.applyTranslation(\(jsonString));"
        wv.evaluateJavaScript(js, completionHandler: nil)
    }
}

// MARK: - SwiftUI Representable

struct ComicWebViewRepresentable: UIViewRepresentable {
    @ObservedObject var viewModel: BrowserViewModel

    func makeUIView(context: Context) -> WKWebView {
        viewModel.ensureWebViewCreated()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
