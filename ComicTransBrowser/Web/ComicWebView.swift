import Foundation
import SwiftUI
import UIKit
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
final class BrowserViewModel: NSObject, ObservableObject, Identifiable {
    let id: UUID

    @Published var addressText: String
    @Published var currentURLString: String
    @Published var pageTitle: String
    @Published var lastKnownScrollY: Double
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0

    @Published var overlaysVisible: Bool = true
    @Published var translatedCount: Int = 0
    @Published var translatedBubblesCount: Int = 0
    @Published var pendingCount: Int = 0
    @Published var isTranslatingWebText: Bool = false
    @Published var translatedWebTextNodesCount: Int = 0
    @Published var blockedAdsCount: Int = 0
    @Published var zapAdMode: Bool = false
    @Published var lastEngineLabel: String = "Offline"
    @Published var isSavingChapter: Bool = false

    @Published var isAutoPilotRunning: Bool = false
    @Published var isAutoPilotPaused: Bool = false
    @Published var pausedCheckpointPercent: Int = 0
    @Published var pausedCheckpointScrollY: Double = 0
    @Published var pausedCheckpointURL: String = ""
    @Published var pausedDoneCount: Int = 0
    @Published var autoPilotStatusText: String? = nil
    @Published var sessionTotalSavedPages: Int = 0
    @Published var toastMessage: String? = nil

    fileprivate(set) var webView: WKWebView?
    weak var translationCoordinator: TranslationCoordinator?
    weak var settingsStore: AppSettingsStore?
    weak var libraryStore: OfflineLibraryStore?

    /// Gọi về BrowserTabManager để lưu bền vững xuống ổ cứng mỗi khi URL, tiêu đề hoặc vị trí cuộn thay đổi
    var onPersistTabState: ((_ tabID: UUID, _ url: String, _ title: String, _ scrollY: Double, _ immediate: Bool) -> Void)?
    /// Khi người dùng mở liên kết sang Tab mới (có thể chuyển ngay sang Tab mới hoặc mở ngầm)
    var onRequestOpenNewTab: ((_ url: String, _ switchToNew: Bool) -> Void)?
    /// Đồng bộ tiến độ Cày & Lưu ngầm sang thanh thông báo toàn ứng dụng (kể cả khi đang đọc ở Kho Offline!)
    var onAutoPilotStateChanged: (() -> Void)?
    /// Thông báo khi Cày & Lưu ngầm hoàn tất 100% để báo cho người dùng chuyển sang chạy Tập tiếp theo
    var onAutoPilotCompleted: ((_ tabID: UUID, _ chapterID: UUID?, _ chapterTitle: String, _ pageCount: Int) -> Void)?

    private var kvoObservations: [NSKeyValueObservation] = []
    private var hasLoadedInitialPage = false
    private var pendingRestoreScrollY: Double?
    private var allowNextCrossDomainLoadUntil: Date = .distantPast
    private var lastAutoSavedNormalizedURL: String = ""

    private var activeSessionChapterID: UUID? = nil
    private var sessionSavedImageURLs: Set<String> = []
    private var sessionVisitedPageURLs: Set<String> = []
    private var consecutiveStallSteps: Int = 0
    private var pendingFinishWaitRetries: Int = 0
    private var autoPilotGeneration: Int = 0
    private var maxReachedAutoPilotScrollY: Double = 0
    private var maxReachedAutoPilotPercent: Int = 0
    private var pendingResumeScrollYAfterLoad: Double? = nil
    private var swiftAutoPilotHeartbeatTask: Task<Void, Never>? = nil

    init(
        tabID: UUID,
        initialURL: String,
        initialTitle: String = "Tab mới",
        initialScrollY: Double = 0
    ) {
        self.id = tabID
        self.addressText = initialURL
        self.currentURLString = initialURL
        self.pageTitle = initialTitle.isEmpty ? "Đang tải..." : initialTitle
        self.lastKnownScrollY = initialScrollY
        self.pendingRestoreScrollY = initialScrollY > 15 ? initialScrollY : nil
        super.init()
    }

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

    /// Thu hồi WKWebView khi tab ở dưới nền lâu hoặc máy thiếu RAM (nhưng vẫn giữ nguyên URL & vị trí cuộn để khôi phục!)
    func hibernateWebView() {
        stopAutoPilot()
        kvoObservations.removeAll()
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "comicTrans")
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView = nil
        hasLoadedInitialPage = false
        pendingRestoreScrollY = lastKnownScrollY > 15 ? lastKnownScrollY : nil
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
            forMainFrameOnly: false
        )
        contentController.addUserScript(earlyShieldScript)
        contentController.addUserScript(scannerScript)
        contentController.add(WeakScriptMessageHandler(target: self), name: "comicTrans")
        config.userContentController = contentController

        let wv = WKWebView(frame: UIScreen.main.bounds, configuration: config)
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
            // Luôn ưu tiên đúng URL đã lưu của chính Tab này (đã nạp từ ổ cứng ngay từ init, không bao giờ bị mất!)
            let restoreURL = currentURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackHome = settingsStore?.homeURL ?? "https://m.baozimh.com"
            loadInitialOrRestoredURL(restoreURL.isEmpty ? fallbackHome : restoreURL)
        }

        return wv
    }

    private func loadInitialOrRestoredURL(_ rawURL: String) {
        guard let url = URL(string: rawURL) ?? URL(string: "https://m.baozimh.com"),
              let wv = webView else { return }
        allowNextCrossDomainLoadUntil = Date().addingTimeInterval(8.0)
        let resolvedStr = url.absoluteString
        if addressText != resolvedStr || currentURLString != resolvedStr {
            Task { @MainActor [weak self] in
                self?.addressText = resolvedStr
                self?.currentURLString = resolvedStr
            }
        }
        wv.load(URLRequest(url: url))
    }

    /// Kích hoạt quét dịch ngay khi chuyển sang Tab này (hoặc tạm nghỉ quét ngầm khi Tab bị ẩn phía sau để nhường 100% chip dịch cho Tab mới!)
    func setTabForegroundActive(_ isActive: Bool) {
        if isActive {
            syncJSConfig()
            webView?.evaluateJavaScript(
                "window.__ComicTrans && window.__ComicTrans.onTabActivated();",
                completionHandler: nil
            )
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self = self else { return }
                self.syncJSConfig()
                self.webView?.evaluateJavaScript(
                    "window.__ComicTrans && window.__ComicTrans.onTabActivated();",
                    completionHandler: nil
                )
            }
        } else {
            webView?.evaluateJavaScript(
                "window.__ComicTrans && window.__ComicTrans.onTabDeactivated();",
                completionHandler: nil
            )
        }
    }

    private func notifyPersist(immediate: Bool) {
        guard !currentURLString.isEmpty, currentURLString != "about:blank" else { return }
        onPersistTabState?(id, currentURLString, pageTitle, lastKnownScrollY, immediate)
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
                guard let self = self else { return }
                if let t = view.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                    self.pageTitle = t
                    self.notifyPersist(immediate: false)
                }
            }
        })
        kvoObservations.append(wv.observe(\.url, options: [.new]) { [weak self] view, _ in
            Task { @MainActor in
                guard let self = self else { return }
                if let u = view.url?.absoluteString, !u.isEmpty, u != "about:blank" {
                    let urlChanged = (u != self.currentURLString)
                    self.currentURLString = u
                    self.addressText = u
                    if urlChanged && self.pendingRestoreScrollY == nil {
                        self.lastKnownScrollY = 0
                    }
                    if u.hasPrefix("http") {
                        self.settingsStore?.lastVisitedURL = u
                        self.notifyPersist(immediate: true)
                    }
                }
            }
        })
    }

    func showToast(_ text: String) {
        toastMessage = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_200_000_000)
            if self?.toastMessage == text {
                self?.toastMessage = nil
            }
        }
    }

    func loadInput(_ rawInput: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if isAutoPilotRunning {
            pauseAutoPilot()
        }
        pendingRestoreScrollY = nil
        lastKnownScrollY = 0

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
        currentURLString = url.absoluteString
        notifyPersist(immediate: true)
        wv.load(URLRequest(url: url))
    }

    func goBack() {
        if isAutoPilotRunning {
            pauseAutoPilot()
        }
        pendingRestoreScrollY = nil
        allowNextCrossDomainLoadUntil = Date().addingTimeInterval(3.0)
        webView?.goBack()
    }

    func goForward() {
        if isAutoPilotRunning {
            pauseAutoPilot()
        }
        pendingRestoreScrollY = nil
        allowNextCrossDomainLoadUntil = Date().addingTimeInterval(3.0)
        webView?.goForward()
    }

    func reload() {
        pendingRestoreScrollY = lastKnownScrollY > 15 ? lastKnownScrollY : nil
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

    // MARK: - Bật / Tạm Dừng / Tiếp Tục đúng từ mốc % cũ / Hủy Chế độ Tự Cày & Lưu

    func toggleAutoPilot() {
        if isAutoPilotRunning {
            pauseAutoPilot()
        } else if isAutoPilotPaused {
            resumeAutoPilot()
        } else {
            startAutoPilot()
        }
    }

    func startAutoPilot() {
        autoPilotGeneration += 1
        isAutoPilotRunning = true
        isAutoPilotPaused = false
        UIApplication.shared.isIdleTimerDisabled = true

        activeSessionChapterID = nil
        sessionSavedImageURLs.removeAll()
        sessionVisitedPageURLs.removeAll()
        sessionTotalSavedPages = 0
        consecutiveStallSteps = 0
        pendingFinishWaitRetries = 0
        maxReachedAutoPilotScrollY = lastKnownScrollY
        maxReachedAutoPilotPercent = 0
        pausedCheckpointPercent = 0
        pausedCheckpointScrollY = 0
        pausedCheckpointURL = ""
        pausedDoneCount = 0
        pendingResumeScrollYAfterLoad = nil

        overlaysVisible = true
        settingsStore?.autoTranslateOnScroll = true
        syncJSConfig()
        let modeBadge = (settingsStore?.autoPilotMode ?? .scrollSinglePage).shortBadge
        autoPilotStatusText = "\(modeBadge) • Đang bắt đầu quét & dịch 100% ảnh..."
        startSwiftAutoPilotHeartbeat()
        onAutoPilotStateChanged?()
        webView?.evaluateJavaScript(
            "window.__ComicTrans && window.__ComicTrans.startAutoPilot(0);",
            completionHandler: nil
        )
    }

    private func startSwiftAutoPilotHeartbeat() {
        swiftAutoPilotHeartbeatTask?.cancel()
        swiftAutoPilotHeartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 560_000_000)
                guard !Task.isCancelled, let self = self, self.isAutoPilotRunning else { break }
                self.webView?.evaluateJavaScript(
                    "window.__ComicTrans && window.__ComicTrans.tickAutoPilot();",
                    completionHandler: nil
                )
            }
        }
    }

    /// Tạm dừng tại chỗ: lưu lại chính xác URL, tọa độ cuộn & % đã quét xong để người dùng làm việc riêng, khi bấm Tiếp tục sẽ chạy tiếp đúng từ mốc đó!
    func pauseAutoPilot() {
        guard isAutoPilotRunning else { return }
        autoPilotGeneration += 1
        swiftAutoPilotHeartbeatTask?.cancel()
        swiftAutoPilotHeartbeatTask = nil
        isAutoPilotRunning = false
        isAutoPilotPaused = true
        autoPilotStatusText = nil
        onAutoPilotStateChanged?()
        UIApplication.shared.isIdleTimerDisabled = false

        pausedCheckpointURL = currentURLString
        pausedCheckpointScrollY = max(maxReachedAutoPilotScrollY, lastKnownScrollY)
        pausedCheckpointPercent = maxReachedAutoPilotPercent
        pausedDoneCount = max(pausedDoneCount, translatedCount)

        webView?.evaluateJavaScript("window.__ComicTrans ? window.__ComicTrans.pauseAutoPilot() : null;") { [weak self] res, _ in
            Task { @MainActor in
                guard let self = self, self.isAutoPilotPaused else { return }
                if let dict = res as? [String: Any] {
                    if let sy = dict["scrollY"] as? Double {
                        self.pausedCheckpointScrollY = max(self.pausedCheckpointScrollY, sy)
                    } else if let syInt = dict["scrollY"] as? Int {
                        self.pausedCheckpointScrollY = max(self.pausedCheckpointScrollY, Double(syInt))
                    }
                    if let pct = dict["percent"] as? Int {
                        self.pausedCheckpointPercent = max(self.pausedCheckpointPercent, pct)
                    }
                    if let dc = dict["doneCount"] as? Int {
                        self.pausedDoneCount = max(self.pausedDoneCount, dc)
                    }
                }
            }
        }
    }

    /// Tiếp tục chạy nốt phần còn lại đúng từ mốc % đã dừng (kể cả khi trong lúc tạm dừng bạn vừa kéo lên đầu trang hoặc bấm xem trang khác!)
    func resumeAutoPilot() {
        guard isAutoPilotPaused else {
            startAutoPilot()
            return
        }

        autoPilotGeneration += 1
        isAutoPilotPaused = false
        isAutoPilotRunning = true
        pendingFinishWaitRetries = 0
        UIApplication.shared.isIdleTimerDisabled = true

        overlaysVisible = true
        settingsStore?.autoTranslateOnScroll = true
        syncJSConfig()

        let modeBadge = (settingsStore?.autoPilotMode ?? .scrollSinglePage).shortBadge
        let resumePct = pausedCheckpointPercent
        let resumeY = pausedCheckpointScrollY
        maxReachedAutoPilotScrollY = resumeY
        maxReachedAutoPilotPercent = resumePct
        autoPilotStatusText = "\(modeBadge) • Đang tiếp tục quét từ mốc \(resumePct)%..."
        startSwiftAutoPilotHeartbeat()
        onAutoPilotStateChanged?()

        let cleanCur = currentURLString.components(separatedBy: "#").first ?? currentURLString
        let cleanPaused = pausedCheckpointURL.components(separatedBy: "#").first ?? pausedCheckpointURL

        if !cleanPaused.isEmpty && cleanCur != cleanPaused, let url = URL(string: pausedCheckpointURL) {
            // Nếu lúc tạm dừng bạn lỡ bấm sang trang khác ngay trên Tab này -> tự quay về đúng trang đang cày và nhảy tới mốc % cũ!
            pendingResumeScrollYAfterLoad = resumeY
            allowNextCrossDomainLoadUntil = Date().addingTimeInterval(6.0)
            addressText = url.absoluteString
            currentURLString = url.absoluteString
            webView?.load(URLRequest(url: url))
        } else {
            webView?.evaluateJavaScript(
                "window.__ComicTrans && window.__ComicTrans.startAutoPilot(\(Int(resumeY)));",
                completionHandler: nil
            )
        }
    }

    /// Hủy hẳn phiên Tự cày & Lưu hiện tại (xóa mốc tạm dừng)
    func cancelAutoPilot() {
        let savedPages = sessionTotalSavedPages
        let wasTurnPages = (settingsStore?.autoPilotMode == .turnPages)
        stopAutoPilot()
        if wasTurnPages && savedPages > 0 {
            showToast("✕ Đã hủy cày tiếp. (\(savedPages) trang đã dịch xong trước đó vẫn nằm trong Kho Offline).")
        } else {
            showToast("✕ Đã hủy phiên Tự cày & Lưu.")
        }
    }

    func stopAutoPilot() {
        autoPilotGeneration += 1
        swiftAutoPilotHeartbeatTask?.cancel()
        swiftAutoPilotHeartbeatTask = nil
        isAutoPilotRunning = false
        isAutoPilotPaused = false
        autoPilotStatusText = nil
        pausedCheckpointPercent = 0
        pausedCheckpointScrollY = 0
        pausedCheckpointURL = ""
        pausedDoneCount = 0
        maxReachedAutoPilotScrollY = 0
        maxReachedAutoPilotPercent = 0
        pendingResumeScrollYAfterLoad = nil

        if let chapID = activeSessionChapterID {
            libraryStore?.removeChapterIfEmpty(chapterID: chapID)
        }
        activeSessionChapterID = nil
        onAutoPilotStateChanged?()

        webView?.evaluateJavaScript(
            "window.__ComicTrans && window.__ComicTrans.stopAutoPilot();",
            completionHandler: nil
        )
    }

    func syncJSConfig() {
        guard let wv = webView else { return }
        let autoOn = settingsStore?.autoTranslateOnScroll ?? true
        let webTransOn = settingsStore?.translateWebTextEnabled ?? true
        let adBlockOn = settingsStore?.adBlockEnabled ?? true
        let scale = settingsStore?.fontScale ?? 0.95
        let maxPx = settingsStore?.maxFontPx ?? 15.0
        let fontCSS = (settingsStore?.fontStyle ?? .comicChalk).cssFontFamily
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let js = """
        window.__ComicTrans && window.__ComicTrans.setConfig({
          autoTranslate: \(autoOn ? "true" : "false"),
          webTranslate: \(webTransOn ? "true" : "false"),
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

    func triggerWebTextTranslateNow() {
        syncJSConfig()
        webView?.evaluateJavaScript(
            "window.__ComicTrans && window.__ComicTrans.translateWebNow();",
            completionHandler: nil
        )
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
            "window.__ComicTrans && window.__ComicTrans.translateVisibleNow(true);",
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

    func collectChapterPagesForOffline() async -> (title: String, pageURL: String, items: [CollectedWebPageItem], remainingWorkCount: Int)? {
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
        let remainingWork = (dict["remainingWorkCount"] as? Int) ?? 0
        return (title, pageURL, collected, remainingWork)
    }

    func saveCurrentChapterToOfflineLibrary(isAutoTriggered: Bool) async {
        guard !isSavingChapter, let store = libraryStore else { return }
        isSavingChapter = true
        defer { isSavingChapter = false }

        guard let collected = await collectChapterPagesForOffline() else {
            if !isAutoTriggered {
                showToast("Chưa thấy ảnh truyện trên trang. Hãy bấm 'Tự cày & Lưu' để máy tự tải & dịch.")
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
            showToast("✅ Đã lưu \"\(saved.title)\" (\(saved.pages.count) trang Tiếng Việt) vào Kho Offline!")
        } catch {
            if !isAutoTriggered {
                showToast("Lỗi lưu chương: \(error.localizedDescription)")
            }
        }
    }

    fileprivate func handleAutoPilotStepFinished() async {
        guard isAutoPilotRunning, let store = libraryStore else { return }
        let gen = autoPilotGeneration
        let crawlMode = settingsStore?.autoPilotMode ?? .scrollSinglePage

        guard let collected = await collectChapterPagesForOffline() else {
            stopAutoPilot()
            showToast("Không tìm thấy ảnh truyện trên trang này.")
            return
        }

        // Khóa bảo hiểm lần 2 bên phía Swift: Nếu vẫn còn ảnh chưa tải/dịch xong trên trang thì bắt đợi dịch xong 100% rồi mới lưu!
        let missingTranslations = collected.items.filter { $0.preTranslatedBubbles == nil }.count
        let totalUnfinished = max(collected.remainingWorkCount, missingTranslations)
        if totalUnfinished > 0 && pendingFinishWaitRetries < 4 {
            pendingFinishWaitRetries += 1
            autoPilotStatusText = "\(crawlMode.shortBadge) • Đang đợi dịch nốt \(totalUnfinished) ảnh còn lại rồi mới lưu..."
            webView?.evaluateJavaScript(
                "window.__ComicTrans && window.__ComicTrans.startAutoPilot();",
                completionHandler: nil
            )
            return
        }
        pendingFinishWaitRetries = 0

        // CHẾ ĐỘ 1: Truyện tải sẵn trên 1 trang dài (kéo từ trên xuống) -> Lưu trọn 1 chương duy nhất rồi DỪNG LẠI, TUYỆT ĐỐI KHÔNG SANG TRANG!
        if crawlMode == .scrollSinglePage {
            autoPilotStatusText = "CĐ1 • Đã dịch xong 100%! Đang lưu trọn chương (\(collected.items.count) ảnh)..."
            onAutoPilotStateChanged?()
            do {
                let saved = try await store.saveTranslatedChapter(
                    title: collected.title,
                    pageURL: collected.pageURL,
                    items: collected.items,
                    coordinator: translationCoordinator,
                    sourceLanguage: settingsStore?.sourceLanguage ?? .auto,
                    engineMode: settingsStore?.engineMode ?? .appleOfflineFirst
                )
                let normURL = collected.pageURL.components(separatedBy: "#").first ?? collected.pageURL
                lastAutoSavedNormalizedURL = normURL
                sessionTotalSavedPages = saved.pages.count
                stopAutoPilot()
                showToast("🎉 Hoàn tất Chế độ 1! Đã dịch 100% & lưu trọn chương (\(saved.pages.count) trang Tiếng Việt) vào Kho Offline!")
                onAutoPilotCompleted?(id, saved.id, saved.title, saved.pages.count)
            } catch {
                stopAutoPilot()
                showToast("Lỗi lưu chương: \(error.localizedDescription)")
            }
            return
        }

        // CHẾ ĐỘ 2: Truyện chia lẻ từng trang / từng ảnh phải bấm mới sang trang -> Lưu trang hiện tại rồi mới tự bấm sang trang kế tiếp!
        var newlyAdded = 0
        let currentCleanURL = collected.pageURL.components(separatedBy: "#").first ?? collected.pageURL
        sessionVisitedPageURLs.insert(currentCleanURL)

        let freshItems = collected.items.filter { !sessionSavedImageURLs.contains($0.imageURL) }
        if !freshItems.isEmpty {
            if activeSessionChapterID == nil {
                if let created = try? store.createIncrementalChapterSession(
                    title: collected.title,
                    sourceURL: collected.pageURL
                ) {
                    activeSessionChapterID = created.id
                }
            }

            if let chapID = activeSessionChapterID {
                autoPilotStatusText = "CĐ2 • Đã lưu \(sessionTotalSavedPages) trang • Đang lưu thêm \(freshItems.count) trang đã dịch..."
                let added = await store.appendPagesToSessionChapter(
                    chapterID: chapID,
                    pageURL: collected.pageURL,
                    items: freshItems,
                    coordinator: translationCoordinator,
                    sourceLanguage: settingsStore?.sourceLanguage ?? .auto,
                    engineMode: settingsStore?.engineMode ?? .appleOfflineFirst
                )
                for it in freshItems {
                    sessionSavedImageURLs.insert(it.imageURL)
                }
                newlyAdded = added
                sessionTotalSavedPages += added
            }
        }

        guard isAutoPilotRunning, gen == autoPilotGeneration else { return }

        let maxPages = max(10, settingsStore?.autoPilotMaxPages ?? 150)
        if sessionTotalSavedPages >= maxPages {
            let total = sessionTotalSavedPages
            let finishedChapID = activeSessionChapterID
            let finishedTitle = store.chapters.first(where: { $0.id == finishedChapID })?.title ?? collected.title
            stopAutoPilot()
            showToast("🎉 Đã tự dịch & lưu đủ \(total) trang vào Kho Offline!")
            onAutoPilotCompleted?(id, finishedChapID, finishedTitle, total)
            return
        }

        if newlyAdded == 0 {
            consecutiveStallSteps += 1
        } else {
            consecutiveStallSteps = 0
        }

        if consecutiveStallSteps >= 2 {
            let total = sessionTotalSavedPages
            let finishedChapID = activeSessionChapterID
            let finishedTitle = store.chapters.first(where: { $0.id == finishedChapID })?.title ?? collected.title
            stopAutoPilot()
            showToast("🎉 Hoàn tất Chế độ 2! Đã tự lật trang, dịch & lưu trọn bộ \(total) trang vào Kho Offline!")
            if total > 0 {
                onAutoPilotCompleted?(id, finishedChapID, finishedTitle, total)
            }
            return
        }

        autoPilotStatusText = "CĐ2 • Đã lưu \(sessionTotalSavedPages) trang • Đang tự bấm sang ảnh/trang kế tiếp..."
        onAutoPilotStateChanged?()
        let advanceOutcome = await requestJSAdvanceToNextPage()
        guard isAutoPilotRunning, gen == autoPilotGeneration else { return }

        switch advanceOutcome {
        case "navigating":
            maxReachedAutoPilotScrollY = 0
            maxReachedAutoPilotPercent = 0
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_500_000_000)
                guard let self = self, self.isAutoPilotRunning, self.autoPilotGeneration == gen else { return }
                if !self.isLoading {
                    self.webView?.evaluateJavaScript(
                        "window.__ComicTrans && window.__ComicTrans.startAutoPilot(0);",
                        completionHandler: nil
                    )
                }
            }

        case "clicked_in_page":
            maxReachedAutoPilotScrollY = 0
            maxReachedAutoPilotPercent = 0
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_350_000_000)
                guard let self = self, self.isAutoPilotRunning, self.autoPilotGeneration == gen else { return }
                self.webView?.evaluateJavaScript(
                    "window.__ComicTrans && window.__ComicTrans.startAutoPilot(0);",
                    completionHandler: nil
                )
            }

        default:
            let total = sessionTotalSavedPages
            let finishedChapID = activeSessionChapterID
            let finishedTitle = store.chapters.first(where: { $0.id == finishedChapID })?.title ?? collected.title
            stopAutoPilot()
            if total > 0 {
                showToast("🎉 Đã tới trang cuối! Lưu trọn bộ \(total) trang Tiếng Việt trong Kho Offline.")
                onAutoPilotCompleted?(id, finishedChapID, finishedTitle, total)
            } else {
                showToast("Không tìm thấy ảnh truyện hoặc nút sang trang kế tiếp.")
            }
        }
    }

    private func requestJSAdvanceToNextPage() async -> String {
        guard let wv = webView else { return "no_next_found" }
        let urlsArray = Array(sessionVisitedPageURLs)
        let jsonData = (try? JSONSerialization.data(withJSONObject: urlsArray)) ?? Data("[]".utf8)
        let jsonStr = String(data: jsonData, encoding: .utf8) ?? "[]"
        let script = "window.__ComicTrans ? window.__ComicTrans.advanceToNextPageOrImage(\(jsonStr)) : null;"

        let raw: Any? = await withCheckedContinuation { continuation in
            wv.evaluateJavaScript(script) { res, _ in
                continuation.resume(returning: res)
            }
        }
        if let dict = raw as? [String: Any], let status = dict["status"] as? String {
            return status
        }
        return "no_next_found"
    }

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

// MARK: - WKNavigationDelegate & WKUIDelegate (Có thêm tự phục hồi khi WebContent bị iOS thu hồi RAM!)

extension BrowserViewModel: WKNavigationDelegate, WKUIDelegate {

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Nếu iOS giải phóng tiến trình ngầm của WebView vì thiếu RAM -> Tự khôi phục lại đúng trang & vị trí đang đọc!
        pendingRestoreScrollY = lastKnownScrollY > 15 ? lastKnownScrollY : nil
        if let url = URL(string: currentURLString), currentURLString.hasPrefix("http") {
            allowNextCrossDomainLoadUntil = Date().addingTimeInterval(6.0)
            webView.load(URLRequest(url: url))
        } else {
            webView.reload()
        }
    }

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
        translatedBubblesCount = 0
        pendingCount = 0
        isTranslatingWebText = false
        translatedWebTextNodesCount = 0
        zapAdMode = false
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let u = webView.url?.absoluteString, u.hasPrefix("http") {
            currentURLString = u
            addressText = u
            notifyPersist(immediate: true)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        syncJSConfig()

        if let u = webView.url?.absoluteString, u.hasPrefix("http") {
            currentURLString = u
            addressText = u
            if let t = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                pageTitle = t
            }
            notifyPersist(immediate: true)
        }

        // Khôi phục đúng vị trí cuộn đang đọc dở sau khi mở lại App / cập nhật App
        if let restoreY = pendingRestoreScrollY {
            pendingRestoreScrollY = nil
            webView.evaluateJavaScript(
                "window.__ComicTrans && window.__ComicTrans.restoreScrollY(\(Int(restoreY)));",
                completionHandler: nil
            )
        }

        if isAutoPilotRunning {
            let gen = autoPilotGeneration
            let resumeY = pendingResumeScrollYAfterLoad ?? 0
            pendingResumeScrollYAfterLoad = nil
            if resumeY <= 15 {
                maxReachedAutoPilotScrollY = 0
                maxReachedAutoPilotPercent = 0
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 750_000_000)
                guard let self = self, self.isAutoPilotRunning, self.autoPilotGeneration == gen else { return }
                if resumeY > 15 {
                    self.autoPilotStatusText = "Đang tiếp tục quét từ mốc \(self.pausedCheckpointPercent)%..."
                } else {
                    self.autoPilotStatusText = "Đã lưu \(self.sessionTotalSavedPages) trang • Đang dịch trang mới..."
                }
                self.webView?.evaluateJavaScript(
                    "window.__ComicTrans && window.__ComicTrans.startAutoPilot(\(Int(resumeY)));",
                    completionHandler: nil
                )
            }
        } else if settingsStore?.autoTranslateOnScroll ?? true {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 280_000_000)
                self?.webView?.evaluateJavaScript(
                    "window.__ComicTrans && window.__ComicTrans.onTabActivated();",
                    completionHandler: nil
                )
                try? await Task.sleep(nanoseconds: 700_000_000)
                self?.webView?.evaluateJavaScript(
                    "window.__ComicTrans && window.__ComicTrans.onTabActivated();",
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
            // Khi tắt chặn quảng cáo, cho phép mở link sang một Tab mới trong trình duyệt của App!
            onRequestOpenNewTab?(targetURL.absoluteString, true)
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

    func webView(
        _ webView: WKWebView,
        contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
        completionHandler: @escaping (UIContextMenuConfiguration?) -> Void
    ) {
        guard let linkURL = elementInfo.linkURL,
              let scheme = linkURL.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else {
            completionHandler(nil)
            return
        }

        let urlStr = linkURL.absoluteString
        let config = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] suggestedActions in
            let openNewTab = UIAction(
                title: "Mở trong Tab mới",
                image: UIImage(systemName: "plus.square.on.square")
            ) { _ in
                self?.onRequestOpenNewTab?(urlStr, true)
            }

            let openBgTab = UIAction(
                title: "Mở ngầm trong Tab mới",
                image: UIImage(systemName: "plus.square.dashed")
            ) { _ in
                self?.onRequestOpenNewTab?(urlStr, false)
                self?.showToast("📑 Đã mở ngầm trang vào Tab mới!")
            }

            let openHere = UIAction(
                title: "Mở ngay tại Tab này",
                image: UIImage(systemName: "safari")
            ) { _ in
                self?.loadInput(urlStr)
            }

            let copyLink = UIAction(
                title: "Sao chép liên kết",
                image: UIImage(systemName: "doc.on.doc")
            ) { _ in
                UIPasteboard.general.string = urlStr
            }

            return UIMenu(
                title: linkURL.host ?? "",
                children: [openNewTab, openBgTab, openHere, copyLink] + suggestedActions
            )
        }
        completionHandler(config)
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
        case "pageState":
            if let u = body["url"] as? String, u.hasPrefix("http") {
                currentURLString = u
                addressText = u
            }
            if let t = body["title"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pageTitle = t.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if self.pendingRestoreScrollY == nil {
                if let sy = body["scrollY"] as? Double {
                    lastKnownScrollY = sy
                } else if let syInt = body["scrollY"] as? Int {
                    lastKnownScrollY = Double(syInt)
                }
            }
            notifyPersist(immediate: false)
            return

        case "stats":
            translatedCount = (body["doneCount"] as? Int) ?? 0
            translatedBubblesCount = (body["bubbleCount"] as? Int) ?? 0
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
            let total = max(done, (body["totalCount"] as? Int) ?? done)
            let pend = (body["pendingCount"] as? Int) ?? 0
            let phase = (body["phase"] as? String) ?? "scrolling"
            let modeBadge = (settingsStore?.autoPilotMode ?? .scrollSinglePage).shortBadge

            maxReachedAutoPilotPercent = max(maxReachedAutoPilotPercent, pct)
            if let sy = body["scrollY"] as? Double {
                maxReachedAutoPilotScrollY = max(maxReachedAutoPilotScrollY, sy)
            } else if let syInt = body["scrollY"] as? Int {
                maxReachedAutoPilotScrollY = max(maxReachedAutoPilotScrollY, Double(syInt))
            }
            pausedDoneCount = max(pausedDoneCount, done)

            switch phase {
            case "waiting_viewport":
                autoPilotStatusText = "\(modeBadge) • Chờ dịch xong khung này (\(done)/\(total) ảnh, đợi \(pend)) rồi mới kéo tiếp..."
            case "waiting_final":
                autoPilotStatusText = "\(modeBadge) • Đang dịch nốt \(pend) ảnh cuối (\(done)/\(total)) trước khi lưu..."
            case "verifying_done":
                autoPilotStatusText = "\(modeBadge) • Đã dịch đủ \(done)/\(total) ảnh! Chuẩn bị lưu..."
            default:
                if sessionTotalSavedPages > 0 {
                    autoPilotStatusText = "\(modeBadge) • Đã lưu \(sessionTotalSavedPages) trang • Kéo \(pct)% (dịch \(done)/\(total))..."
                } else {
                    autoPilotStatusText = "\(modeBadge) • Đang kéo \(pct)% • Đã dịch \(done)/\(total) ảnh..."
                }
            }
            onAutoPilotStateChanged?()
            return

        case "autoPilotFinished":
            Task { @MainActor [weak self] in
                await self?.handleAutoPilotStepFinished()
            }
            return

        case "manualChapterFinished":
            if settingsStore?.autoSaveTranslatedChapter == true && !isAutoPilotRunning {
                Task { @MainActor [weak self] in
                    await self?.saveCurrentChapterToOfflineLibrary(isAutoTriggered: true)
                }
            }
            return

        case "webTextStats":
            isTranslatingWebText = (body["translating"] as? Bool) ?? false
            translatedWebTextNodesCount = (body["count"] as? Int) ?? 0
            return

        case "translateWebTexts":
            guard let batchId = body["batchId"] as? String,
                  let texts = body["texts"] as? [String],
                  !texts.isEmpty,
                  let coordinator = translationCoordinator else {
                return
            }
            let targetFrame = message.frameInfo
            let engineMode = settingsStore?.engineMode ?? .appleOfflineFirst
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let translatedList = await coordinator.translateMixedWebTexts(
                    texts,
                    engineMode: engineMode
                )
                self.sendWebTextPayloadToWeb(
                    batchId: batchId,
                    translations: translatedList,
                    frameInfo: targetFrame
                )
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

        let sourceFrame = message.frameInfo
        let imageUrl = body["imageUrl"] as? String
        let pageUrl = body["pageUrl"] as? String
        let dataUrl = body["dataUrl"] as? String
        let naturalW = (body["naturalWidth"] as? Int) ?? Int((body["naturalWidth"] as? Double) ?? 0)
        let naturalH = (body["naturalHeight"] as? Int) ?? Int((body["naturalHeight"] as? Double) ?? 0)
        let forceSnapshot = (body["forceSnapshot"] as? Bool) ?? false
        let appendBubbles = (body["appendBubbles"] as? Bool) ?? false
        let isMainFrame = (body["isMainFrame"] as? Bool) ?? sourceFrame.isMainFrame

        let rectX = Self.readDouble(body["rectX"]) ?? 0
        let rectY = Self.readDouble(body["rectY"]) ?? 0
        let rectW = Self.readDouble(body["rectW"]) ?? 0
        let rectH = Self.readDouble(body["rectH"]) ?? 0
        let viewportW = Self.readDouble(body["viewportW"]) ?? 390
        let viewportH = Self.readDouble(body["viewportH"]) ?? 780

        guard let coordinator = translationCoordinator else { return }
        let sourceLang = settingsStore?.sourceLanguage ?? .auto
        let engineMode = settingsStore?.engineMode ?? .appleOfflineFirst

        Task { @MainActor [weak self] in
            guard let self = self else { return }

            // Nhánh 1: Nếu không bị ép chụp màn hình, thử trích xuất trực tiếp / tải chuẩn Safari trước
            if !forceSnapshot {
                do {
                    let uiImage = try await ImageFetcher.shared.fetchImage(
                        dataURLOrNil: dataUrl,
                        imageURLString: imageUrl,
                        pageURLString: pageUrl,
                        expectedNaturalWidth: naturalW,
                        expectedNaturalHeight: naturalH
                    )
                    let outcome = await coordinator.processComicImage(
                        uiImage,
                        imageKey: imageKey,
                        sourceLanguage: sourceLang,
                        engineMode: engineMode
                    )
                    self.lastEngineLabel = outcome.engineName

                    // Nếu phải tải qua URLSession (dataUrl == nil) mà ra 0 chữ trên ảnh có chi tiết vẽ (KHÔNG phải khoảng trắng chuyển cảnh!) ->
                    // tự động chụp kiểm chứng trực tiếp từ màn hình WKWebView (phòng trường hợp server trả ảnh giả Anti-Hotlink hoặc mảnh ghép)!
                    if dataUrl == nil
                        && outcome.bubbles.isEmpty
                        && outcome.error == nil
                        && isMainFrame
                        && !ImageSlicerAndOCR.isNearlyBlankSolidImage(uiImage) {
                        if let snapPayload = await self.tryTranslateViaWebViewSnapshot(
                            requestId: requestId,
                            imageKey: imageKey,
                            rectX: rectX,
                            rectY: rectY,
                            rectW: rectW,
                            rectH: rectH,
                            viewportW: viewportW,
                            viewportH: viewportH,
                            appendBubbles: appendBubbles,
                            sourceLang: sourceLang,
                            engineMode: engineMode,
                            frameInfo: sourceFrame
                        ), !snapPayload.bubbles.isEmpty {
                            self.sendPayloadToWeb(snapPayload, frameInfo: sourceFrame)
                            return
                        }
                    }

                    let payload = WebImageTranslationPayload(
                        requestId: requestId,
                        imageKey: imageKey,
                        bubbles: outcome.bubbles,
                        engineUsed: outcome.engineName,
                        errorMessage: outcome.error
                    )
                    self.sendPayloadToWeb(payload, frameInfo: sourceFrame)
                    return
                } catch {
                    // Nếu bị chặn Anti-Hotlink / CORS Canvas / 403 -> tự động chuyển xuống Nhánh 2 chụp trực tiếp khung hình thật từ WKWebView!
                }
            }

            // Nhánh 2: Chụp trực tiếp điểm ảnh thật từ khung hiển thị của WKWebView (Bất chấp mọi loại CORS, Anti-Hotlink hay Canvas ghép mảnh!)
            if isMainFrame,
               let snapPayload = await self.tryTranslateViaWebViewSnapshot(
                   requestId: requestId,
                   imageKey: imageKey,
                   rectX: rectX,
                   rectY: rectY,
                   rectW: rectW,
                   rectH: rectH,
                   viewportW: viewportW,
                   viewportH: viewportH,
                   appendBubbles: appendBubbles,
                   sourceLang: sourceLang,
                   engineMode: engineMode,
                   frameInfo: sourceFrame
               ) {
                self.sendPayloadToWeb(snapPayload, frameInfo: sourceFrame)
                return
            }

            // Nếu tấm ảnh nằm ngoài khung nhìn chưa cuộn tới mà server chặn tải trước ->
            // kích hoạt chế độ theo dõi 20 dải (coveredStartY = 0, coveredEndY = 0) để vừa cuộn tới là chụp màn hình dịch tức thì!
            if isMainFrame && (rectY >= viewportH - 30 || rectY + rectH <= 30) {
                let deferredPayload = WebImageTranslationPayload(
                    requestId: requestId,
                    imageKey: imageKey,
                    bubbles: [],
                    engineUsed: "Chờ cuộn tới",
                    errorMessage: nil,
                    coveredStartY: 0.0,
                    coveredEndY: 0.0,
                    appendBubbles: appendBubbles
                )
                self.sendPayloadToWeb(deferredPayload, frameInfo: sourceFrame)
                return
            }

            let errPayload = WebImageTranslationPayload(
                requestId: requestId,
                imageKey: imageKey,
                bubbles: [],
                engineUsed: "Lỗi tải ảnh",
                errorMessage: "Không đọc được khung ảnh trên trang."
            )
            self.sendPayloadToWeb(errPayload, frameInfo: sourceFrame)
        }
    }

    private static func readDouble(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        return nil
    }

    private func evaluateJSAsync(_ script: String, in wv: WKWebView, frameInfo: WKFrameInfo?) async -> Any? {
        await withCheckedContinuation { continuation in
            wv.evaluateJavaScript(script, in: frameInfo, in: .page) { result in
                switch result {
                case .success(let val):
                    continuation.resume(returning: val)
                case .failure:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// Chụp trực tiếp phần khung tranh đang hiện trên WKWebView với tọa độ đo tươi tại đúng mili-giây chụp và ánh xạ 20 dải chống sót chữ 100%
    private func tryTranslateViaWebViewSnapshot(
        requestId: String,
        imageKey: String,
        rectX: Double,
        rectY: Double,
        rectW: Double,
        rectH: Double,
        viewportW: Double,
        viewportH: Double,
        appendBubbles: Bool,
        sourceLang: ComicSourceLanguage,
        engineMode: TranslationEngineMode,
        frameInfo: WKFrameInfo?
    ) async -> WebImageTranslationPayload? {
        guard let wv = webView,
              let coordinator = translationCoordinator,
              wv.bounds.width >= 100,
              wv.bounds.height >= 100 else {
            return nil
        }

        // 1. Ẩn riêng lớp phủ của tấm ảnh này và đợi 24ms cho bộ dựng hình WebKit xóa sạch nhãn/ô cũ khỏi khung chụp
        var layerHidden = false
        let hideJS = "window.__ComicTrans && window.__ComicTrans.setLayerHiddenForSnapshot(\"\(requestId)\", true);"
        let showJS = "window.__ComicTrans && window.__ComicTrans.setLayerHiddenForSnapshot(\"\(requestId)\", false);"
        let restoreLayerVisibility: () -> Void = {
            guard layerHidden else { return }
            layerHidden = false
            wv.evaluateJavaScript(showJS, in: frameInfo, in: .page, completionHandler: nil)
        }
        defer { restoreLayerVisibility() }

        layerHidden = true
        _ = await evaluateJSAsync(hideJS, in: wv, frameInfo: frameInfo)
        try? await Task.sleep(nanoseconds: 24_000_000)

        // 2. Đo lại tọa độ thực tế ngay đúng khoảnh khắc chụp (khắc phục triệt để lỗi lệch/sót chữ khi người dùng vừa vuốt cuộn!)
        let rectJS = "window.__ComicTrans ? window.__ComicTrans.getLiveElementRect(\"\(requestId)\") : null;"
        guard let liveDict = await evaluateJSAsync(rectJS, in: wv, frameInfo: frameInfo) as? [String: Any] else {
            return nil
        }

        let liveRX = Self.readDouble(liveDict["rx"]) ?? rectX
        let liveRY = Self.readDouble(liveDict["ry"]) ?? rectY
        let liveRW = Self.readDouble(liveDict["rw"]) ?? rectW
        let liveRH = Self.readDouble(liveDict["rh"]) ?? rectH
        let liveVW = max(100.0, Self.readDouble(liveDict["vw"]) ?? viewportW)
        let liveVH = max(100.0, Self.readDouble(liveDict["vh"]) ?? viewportH)

        guard liveRW >= 110, liveRH >= 36 else {
            return nil
        }

        let visLeft = max(0.0, liveRX)
        let visTop = max(0.0, liveRY)
        let visRight = min(liveVW, liveRX + liveRW)
        let visBottom = min(liveVH, liveRY + liveRH)
        let visW = visRight - visLeft
        let visH = visBottom - visTop

        // Nếu ngay lúc chụp ảnh đã trôi ra ngoài màn hình -> hoãn mượt sang chế độ chờ cuộn tới (không báo lỗi giả!)
        guard visW >= 100, visH >= 34 else {
            restoreLayerVisibility()
            return WebImageTranslationPayload(
                requestId: requestId,
                imageKey: imageKey,
                bubbles: [],
                engineUsed: "Chờ cuộn tới",
                errorMessage: nil,
                coveredStartY: 0.0,
                coveredEndY: 0.0,
                appendBubbles: appendBubbles
            )
        }

        let subOffsetX = max(0.0, min(1.0, (visLeft - liveRX) / liveRW))
        let subOffsetY = max(0.0, min(1.0, (visTop - liveRY) / liveRH))
        let subScaleX = max(0.01, min(1.0 - subOffsetX, visW / liveRW))
        let subScaleY = max(0.01, min(1.0 - subOffsetY, visH / liveRH))

        let scaleX = Double(wv.bounds.width) / liveVW
        let scaleY = Double(wv.bounds.height) / liveVH
        let captureRect = CGRect(
            x: visLeft * scaleX,
            y: visTop * scaleY,
            width: visW * scaleX,
            height: visH * scaleY
        ).intersection(wv.bounds)

        guard !captureRect.isNull, captureRect.width >= 80, captureRect.height >= 30 else {
            return nil
        }

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = captureRect
        snapConfig.afterScreenUpdates = false
        let retinaWidth = min(1260.0, max(720.0, Double(captureRect.width) * Double(UIScreen.main.scale)))
        snapConfig.snapshotWidth = NSNumber(value: retinaWidth)

        let capturedImage: UIImage? = await withCheckedContinuation { continuation in
            wv.takeSnapshot(with: snapConfig) { img, _ in
                continuation.resume(returning: img)
            }
        }

        // Bật hiện lại ngay các ô thoại đã dịch trước đó trong lúc chờ OCR xử lý lát mới (không nháy chữ!)
        restoreLayerVisibility()

        guard let snapshotUIImage = capturedImage else {
            return nil
        }

        let sliceTag = "\(Int(subOffsetY * 1000))_\(Int((subOffsetY + subScaleY) * 1000))"
        let snapOutcome = await coordinator.processComicImage(
            snapshotUIImage,
            imageKey: "wvsnap|\(imageKey)|\(sliceTag)",
            sourceLanguage: sourceLang,
            engineMode: engineMode
        )
        self.lastEngineLabel = snapOutcome.engineName

        let remappedBubbles: [TranslatedBubble] = snapOutcome.bubbles.map { b in
            TranslatedBubble(
                id: "\(b.id)_\(sliceTag)",
                normX: subOffsetX + b.normX * subScaleX,
                normY: subOffsetY + b.normY * subScaleY,
                normW: b.normW * subScaleX,
                normH: b.normH * subScaleY,
                originalText: b.originalText,
                translatedText: b.translatedText,
                backgroundHex: b.backgroundHex,
                textHex: b.textHex,
                isVerticalOrigin: b.isVerticalOrigin
            )
        }

        // Chừa biên chồng lấp 20pt tại mép bị màn hình cắt ngang để các ô thoại nằm vắt ngang mép màn hình sẽ được quét lại trọn vẹn 100% ở nhịp cuộn tiếp theo!
        let edgeMarginRatio = min(0.045, 20.0 / max(1.0, liveRH))
        let covStart: Double = (liveRY >= -1.0) ? 0.0 : min(1.0, subOffsetY + edgeMarginRatio)
        let rawEnd = min(1.0, subOffsetY + subScaleY)
        let covEnd: Double = (liveRY + liveRH <= liveVH + 1.0) ? 1.0 : max(covStart, rawEnd - edgeMarginRatio)
        let fullyCoveredInOneShot = (covStart <= 0.005 && covEnd >= 0.995)

        return WebImageTranslationPayload(
            requestId: requestId,
            imageKey: imageKey,
            bubbles: remappedBubbles,
            engineUsed: "\(snapOutcome.engineName) (Quét khung thật)",
            errorMessage: snapOutcome.error,
            coveredStartY: fullyCoveredInOneShot ? nil : covStart,
            coveredEndY: fullyCoveredInOneShot ? nil : covEnd,
            appendBubbles: appendBubbles
        )
    }

    private func sendPayloadToWeb(_ payload: WebImageTranslationPayload, frameInfo: WKFrameInfo? = nil) {
        guard let wv = webView,
              let jsonData = try? JSONEncoder().encode(payload),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return
        }
        let js = "window.__ComicTrans && window.__ComicTrans.applyTranslation(\(jsonString));"
        if let frame = frameInfo {
            wv.evaluateJavaScript(js, in: frame, in: .page, completionHandler: nil)
        } else {
            wv.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    private func sendWebTextPayloadToWeb(batchId: String, translations: [String], frameInfo: WKFrameInfo?) {
        guard let wv = webView else { return }
        let payloadObj: [String: Any] = [
            "batchId": batchId,
            "translations": translations
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payloadObj),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return
        }
        let js = "window.__ComicTrans && window.__ComicTrans.applyWebTextTranslation(\(jsonString));"
        if let frame = frameInfo {
            wv.evaluateJavaScript(js, in: frame, in: .page, completionHandler: nil)
        } else {
            wv.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}

// MARK: - Khung hiển thị chuyển đổi mượt giữa nhiều Tab WebView mà không làm mất trạng thái DOM

struct MultiTabWebViewContainer: UIViewRepresentable {
    let activeWebView: WKWebView
    let activeTabID: UUID
    let isBrowserVisible: Bool

    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: UIScreen.main.bounds)
        container.backgroundColor = .systemBackground
        if isBrowserVisible {
            embed(activeWebView, in: container)
        }
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        guard isBrowserVisible else { return }
        if activeWebView.superview !== container {
            container.subviews.forEach { $0.removeFromSuperview() }
            embed(activeWebView, in: container)
        }
    }

    private func embed(_ wv: WKWebView, in container: UIView) {
        wv.removeFromSuperview()
        wv.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            wv.topAnchor.constraint(equalTo: container.topAnchor),
            wv.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        container.setNeedsLayout()
        container.layoutIfNeeded()
    }
}

// MARK: - Khung Neo Ngầm (Giữ WKWebView vẫn sống 100% tốc độ trong UIWindow khi người dùng chuyển qua tab Kho Offline đọc truyện!)

struct BackgroundAutoPilotKeepAliveHostView: UIViewRepresentable {
    let backgroundWebViews: [WKWebView]

    func makeUIView(context: Context) -> UIView {
        let host = UIView(frame: UIScreen.main.bounds)
        host.backgroundColor = .clear
        host.isUserInteractionEnabled = false
        host.clipsToBounds = true
        // Giữ alpha > 0 (0.015) nằm dưới lớp nền đục của TabView để iOS WebKit không đóng băng tiến trình cuộn & tải ảnh lazy-load!
        host.alpha = 0.015
        syncWebViews(in: host)
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        syncWebViews(in: host)
    }

    private func syncWebViews(in host: UIView) {
        for sub in host.subviews {
            if !backgroundWebViews.contains(where: { $0 === sub }) {
                sub.removeFromSuperview()
            }
        }

        for wv in backgroundWebViews {
            if wv.superview !== host {
                wv.removeFromSuperview()
                wv.translatesAutoresizingMaskIntoConstraints = false
                host.addSubview(wv)
                NSLayoutConstraint.activate([
                    wv.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                    wv.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                    wv.topAnchor.constraint(equalTo: host.topAnchor),
                    wv.bottomAnchor.constraint(equalTo: host.bottomAnchor)
                ])
            }
        }

        if !backgroundWebViews.isEmpty {
            host.setNeedsLayout()
            host.layoutIfNeeded()
        }
    }
}
