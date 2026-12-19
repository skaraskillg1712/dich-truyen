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
    @Published var lastEngineLabel: String = "Offline"
    @Published var isSavingChapter: Bool = false

    fileprivate(set) var webView: WKWebView?
    weak var translationCoordinator: TranslationCoordinator?
    weak var settingsStore: AppSettingsStore?

    private var kvoObservations: [NSKeyValueObservation] = []
    private var hasLoadedInitialPage = false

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

        let contentController = WKUserContentController()
        let userScript = WKUserScript(
            source: ComicScannerScript.source,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        contentController.addUserScript(userScript)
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
        addressText = url.absoluteString
        wv.load(URLRequest(url: url))
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() { webView?.reload() }

    func refreshAdBlocker(enabled: Bool) {
        guard let controller = webView?.configuration.userContentController else { return }
        Task {
            await AdBlockRules.apply(to: controller, enabled: enabled)
            webView?.reload()
        }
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
        overlaysVisible = true
        syncJSConfig()
        webView?.evaluateJavaScript(
            "window.__ComicTrans && window.__ComicTrans.retranslateAll();",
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
}

// MARK: - WKNavigationDelegate & WKUIDelegate (Khóa cứng Tab-Under & Redirect quảng cáo từ nhân WebKit)

extension BrowserViewModel: WKNavigationDelegate, WKUIDelegate {
    private static let blockedRedirectHosts: [String] = [
        "doubleclick.", "googlesyndication.", "googleadservices.", "popads.", "popcash.",
        "exoclick.", "juicyads.", "trafficjunky.", "propellerads.", "adsterra.",
        "hilltopads.", "tsyndicate.", "onclick", "magsrv.", "realsrv.", "clksite.",
        "acscdn.", "bet88", "8xbet", "okvip", "f8bet", "jun88", "new88", "hi88",
        "mb66", "789bet", "kubet", "shbet", "go88", "sunwin", "rikvip", "fb88",
        "w88", "188bet", "fun88", "shopee.", "shope.ee", "lazada.", "vt.tiktok.com",
        "itunes.apple.com", "apps.apple.com"
    ]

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
        let adBlockOn = settingsStore?.adBlockEnabled ?? true

        // Chặn tuyệt đối mọi deep-link tự bật App ngoài (Shopee, Lazada, App Store...)
        if scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
            decisionHandler(.cancel)
            return
        }

        if adBlockOn {
            let fullLower = url.absoluteString.lowercased()
            let currentHost = webView.url?.host?.lowercased() ?? ""
            let targetHost = url.host?.lowercased() ?? ""

            // Nếu đang ở trên trang truyện mà trang web tự redirect sang domain quảng cáo/nhà cái/shopee -> HỦY NGAY!
            if !currentHost.isEmpty && targetHost != currentHost && !targetHost.hasSuffix("." + currentHost) {
                if Self.blockedRedirectHosts.contains(where: { fullLower.contains($0) }) {
                    decisionHandler(.cancel)
                    return
                }
            }
        }

        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        translatedCount = 0
        pendingCount = 0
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
        // Chỉ cho phép mở link target="_blank" nếu cùng tên miền với web truyện đang đọc (chặn quảng cáo nhảy tab)
        guard let targetURL = navigationAction.request.url else { return nil }
        let currentHost = webView.url?.host?.lowercased() ?? ""
        let targetHost = targetURL.host?.lowercased() ?? ""

        let adBlockOn = settingsStore?.adBlockEnabled ?? true
        if !adBlockOn || currentHost.isEmpty || targetHost == currentHost || targetHost.hasSuffix("." + currentHost) || currentHost.hasSuffix("." + targetHost) {
            webView.load(URLRequest(url: targetURL))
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
