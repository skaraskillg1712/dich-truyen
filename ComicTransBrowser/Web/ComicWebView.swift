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

    /// Trạng thái chế độ Tự động Cuộn -> Tự Dịch -> Tự Lưu
    @Published var isAutoPilotRunning: Bool = false
    @Published var autoPilotStatusText: String? = nil
    @Published var toastMessage: String? = nil

    fileprivate(set) var webView: WKWebView?
    weak var translationCoordinator: TranslationCoordinator?
    weak var settingsStore: AppSettingsStore?
    weak var libraryStore: OfflineLibraryStore?

    private var kvoObservations: [NSKeyValueObservation] = []
    private var hasLoadedInitialPage = false
    private var allowNextCrossDomainLoadUntil: Date = .distantPast
    private var lastAutoSavedNormalizedURL: String = ""

    func attach(
        coordinator: TranslationCoordinator,
        settings: AppSettingsStore,
        library: OfflineLibraryStore
    ) {
        self.translationCoordinator = coordinator
        self.settingsStore = settings
        self.libraryStore = library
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
            let savedLast = settingsStore?.lastVisitedURL ?? ""
            let remember = settingsStore?.rememberLastURL ?? true
            let startURL = (remember && !savedLast.isEmpty)
                ? savedLast
                : (settingsStore?.homeURL ?? "https://m.baozimh.com")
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
                    if u.hasPrefix("http") {
                        self?.settingsStore?.lastVisitedURL = u
                    }
                }
            }
        })
    }

    func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.toastMessage == text {
                self?.toastMessage = nil
            }
        }
    }

    func loadInput(_ rawInput: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stopAutoPilot()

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
        stopAutoPilot()
        allowNextCrossDomainLoadUntil = Date().addingTimeInterval(3.0)
        webView?.goBack()
    }

    func goForward() {
        stopAutoPilot()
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

    // MARK: - Bật / Tắt Tự động Cuộn -> Tự Dịch -> Tự Lưu

    func toggleAutoPilot() {
        if isAutoPilotRunning {
            stopAutoPilot()
            showToast("Đã dừng chế độ Tự cuộn & Lưu.")
        } else {
            startAutoPilot()
        }
    }

    func startAutoPilot() {
        isAutoPilotRunning = true
        overlaysVisible = true
        settingsStore?.autoTranslateOnScroll = true
        syncJSConfig()
        autoPilotStatusText = "Đang bắt đầu tự cuộn & dịch..."
        webView?.evaluateJavaScript(
            "window.__ComicTrans && window.__ComicTrans.startAutoPilot();",
            completionHandler: nil
        )
    }

    func stopAutoPilot() {
        isAutoPilotRunning = false
        autoPilotStatusText = nil
        webView?.evaluateJavaScript(
            "window.__ComicTrans && window.__ComicTrans.stopAutoPilot();",
            completionHandler: nil
        )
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

    // MARK: - Thu thập trang ảnh + bản dịch Tiếng Việt & Lưu vào Kho Offline

    func collectChapterPagesForOffline() async -> (title: String, pageURL: String, items: [CollectedWebPageItem])? {
        guard let wv = webView else { return nil }
        let script = "window.__ComicTrans ? window.__ComicTrans.collectChapterImages() : null;"
        let rawResult: Any? = await withCheckedContinuation { continuation in
            wv.evaluateJavaScript(script) { result, _ in
                continuation.resume(returning: result)
            }
        }
        guard let dict = rawResult as? [String: Any],
              let rawPages = dict["pages"] as? [[String: Any]],
              !rawPages.isEmpty else {
            return nil
        }

        var collected: [CollectedWebPageItem] = []
        collected.reserveCapacity(rawPages.count)

        for entry in rawPages {
            guard let urlStr = entry["url"] as? String, !urlStr.isEmpty else { continue }
            let dataUrl = entry["dataUrl"] as? String

            var decodedBubbles: [TranslatedBubble]? = nil
            if let rawBubbles = entry["bubbles"] as? [[String: Any]] {
                if let jsonData = try? JSONSerialization.data(withJSONObject: rawBubbles),
                   let parsed = try? JSONDecoder().decode([TranslatedBubble].self, from: jsonData) {
                    decodedBubbles = parsed
                }
            }

            collected.append(
                CollectedWebPageItem(
                    imageURL: urlStr,
                    dataURL: dataUrl,
                    preTranslatedBubbles: decodedBubbles
                )
            )
        }

        guard !collected.isEmpty else { return nil }
        let title = (dict["title"] as? String) ?? pageTitle
        let pageURL = (dict["pageUrl"] as? String) ?? currentURLString
        return (title, pageURL, collected)
    }

    func saveCurrentChapterToOfflineLibrary(isAutoTriggered: Bool) async {
        guard !isSavingChapter, let store = libraryStore else { return }
        isSavingChapter = true
        defer { isSavingChapter = false }

        guard let collected = await collectChapterPagesForOffline() else {
            if !isAutoTriggered {
                showToast("Chưa thấy ảnh truyện trên trang. Hãy bấm 'Cuộn & Lưu' để tải hết trang.")
            }
            return
        }

        let normURL = collected.pageURL.components(separatedBy: "#").first ?? collected.pageURL
        if isAutoTriggered && normURL == lastAutoSavedNormalizedURL {
            return
        }

        do {
            let saved = try await store.saveTranslatedChapter(
                title: collected.title,
                pageURL: collected.pageURL,
                items: collected.items,
                coordinator: translationCoordinator,
                sourceLanguage: settingsStore?.sourceLanguage ?? .auto,
                engineMode: settingsStore?.engineMode ?? .appleOfflineFirst
            )
            lastAutoSavedNormalizedURL = normURL
            showToast("✅ Đã lưu \"\(saved.title)\" (\(saved.pages.count) trang đã dịch) vào Kho Offline!")
        } catch {
            if !isAutoTriggered {
                showToast("Lỗi lưu chương: \(error.localizedDescription)")
            }
        }
    }

    private func advanceToNextChapterIfAvailable() async -> Bool {
        guard let wv = webView else { return false }
        let script = "window.__ComicTrans ? window.__ComicTrans.clickNextChapter() : false;"
        let raw: Any? = await withCheckedContinuation { continuation in
            wv.evaluateJavaScript(script) { res, _ in
                continuation.resume(returning: res)
            }
        }
        return (raw as? Bool) ?? false
    }

    // MARK: - So sánh tên miền gốc (Root Domain)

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

// MARK: - WKNavigationDelegate & WKUIDelegate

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

        if targetRoot != currentRoot {
            blockedAdsCount += 1
            decisionHandler(.cancel)
            return
        }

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
        // Nếu đang ở chế độ Tự cuộn liên chương (Auto-Next Chapter), vừa sang chương mới là tự cuộn-dịch-lưu tiếp!
        if isAutoPilotRunning {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard let self = self, self.isAutoPilotRunning else { return }
                self.autoPilotStatusText = "Đã sang chương mới, đang tự cuộn & dịch..."
                self.webView?.evaluateJavaScript(
                    "window.__ComicTrans && window.__ComicTrans.startAutoPilot();",
                    completionHandler: nil
                )
            }
        }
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

// MARK: - Nhận sự kiện từ JavaScript

extension BrowserViewModel: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "comicTrans",
              let body = message.body as? [String: Any],
              let msgType = body["type"] as? String else {
            return
        }

        switch msgType {
        case "stats":
            translatedCount = (body["doneCount"] as? Int) ?? 0
            pendingCount = (body["pendingCount"] as? Int) ?? 0
            return

        case "adBlocked":
            blockedAdsCount += 1
            return

        case "zapExited":
            zapAdMode = false
            return

        case "autoPilotProgress":
            let pct = (body["percent"] as? Int) ?? 0
            let done = (body["doneCount"] as? Int) ?? 0
            let pend = (body["pendingCount"] as? Int) ?? 0
            autoPilotStatusText = "Đang tự cuộn \(pct)% • Đã dịch \(done) ảnh (chờ \(pend))..."
            return

        case "autoPilotFinished":
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.autoPilotStatusText = "Đã cuộn & dịch xong 100%! Đang lưu chương Offline..."
                await self.saveCurrentChapterToOfflineLibrary(isAutoTriggered: false)

                let shouldGoNext = self.settingsStore?.autoPilotNextChapter ?? false
                if self.isAutoPilotRunning && shouldGoNext {
                    self.autoPilotStatusText = "Đang tìm nút chuyển sang Chương tiếp theo..."
                    let moved = await self.advanceToNextChapterIfAvailable()
                    if !moved {
                        self.stopAutoPilot()
                        self.showToast("🎉 Đã tự cuộn, dịch & lưu xong tới chương cuối cùng!")
                    }
                } else {
                    self.stopAutoPilot()
                }
            }
            return

        case "manualChapterFinished":
            // Khi nút "Tự lưu: BẬT" đang mở, người đọc tự vuốt hết chương cũng tự động lưu lại luôn!
            if settingsStore?.autoSaveTranslatedChapter == true && !isAutoPilotRunning {
                Task { @MainActor [weak self] in
                    await self?.saveCurrentChapterToOfflineLibrary(isAutoTriggered: true)
                }
            }
            return

        case "translateImage":
            break

        default:
            return
        }

        guard let requestId = body["requestId"] as? String,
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

struct ComicWebViewRepresentable: UIViewRepresentable {
    @ObservedObject var viewModel: BrowserViewModel

    func makeUIView(context: Context) -> WKWebView {
        viewModel.ensureWebViewCreated()
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
