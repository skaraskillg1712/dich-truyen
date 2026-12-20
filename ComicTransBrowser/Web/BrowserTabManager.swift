import Foundation
import SwiftUI
import UIKit
import WebKit
import UserNotifications
import AudioToolbox

struct CompletedCrawlNotice: Identifiable, Equatable {
    let id = UUID()
    let tabID: UUID
    let chapterID: UUID?
    let chapterTitle: String
    let pageCount: Int
}

private final class ForegroundNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

struct PersistedBrowserTab: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var scrollY: Double
    var createdAt: Date

    init(
        id: UUID = UUID(),
        title: String = "Tab mới",
        urlString: String,
        scrollY: Double = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.scrollY = scrollY
        self.createdAt = createdAt
    }

    var shortHost: String {
        if let host = URL(string: urlString)?.host?.lowercased() {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return urlString
    }
}

private struct PersistedTabSessionFile: Codable {
    var activeTabID: UUID
    var tabs: [PersistedBrowserTab]
}

@MainActor
final class BrowserTabManager: ObservableObject {
    @Published private(set) var tabs: [PersistedBrowserTab] = []
    @Published var activeTabID: UUID
    @Published var isBrowserTabOnScreen: Bool = true
    @Published var backgroundCrawlRunningTabID: UUID? = nil
    @Published var backgroundCrawlStatusText: String? = nil
    @Published var completedCrawlNotice: CompletedCrawlNotice? = nil

    private let sessionFileURL: URL
    private var liveViewModels: [UUID: BrowserViewModel] = [:]
    private var lruTabOrder: [UUID] = []
    private let maxLiveWebViews = 3
    private var pendingDiskWriteTask: Task<Void, Never>? = nil
    private var iosBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var hasRequestedNotificationAuth = false
    private let notificationDelegate = ForegroundNotificationDelegate()

    private weak var coordinator: TranslationCoordinator?
    private weak var settings: AppSettingsStore?
    private weak var library: OfflineLibraryStore?

    private var lifecycleObservers: [NSObjectProtocol] = []

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.sessionFileURL = docs.appendingPathComponent("browser_tabs_v1.json")

        // Nạp đồng bộ ngay từ ổ cứng trong init() -> KHÔNG BAO GIỜ bị mất trang khi mở lại, văng App hay cài đè file .IPA!
        if let data = try? Data(contentsOf: sessionFileURL),
           let decoded = try? JSONDecoder().decode(PersistedTabSessionFile.self, from: data),
           !decoded.tabs.isEmpty {
            self.tabs = decoded.tabs
            if decoded.tabs.contains(where: { $0.id == decoded.activeTabID }) {
                self.activeTabID = decoded.activeTabID
            } else {
                self.activeTabID = decoded.tabs[0].id
            }
        } else {
            // Kế thừa URL cũ nếu người dùng vừa cập nhật từ bản v1.4.0 lên
            let legacyLastURL = UserDefaults.standard.string(forKey: "ct_last_visited_url") ?? ""
            let defaultHome = UserDefaults.standard.string(forKey: "ct_home_url") ?? "https://m.baozimh.com"
            let startURL = !legacyLastURL.isEmpty ? legacyLastURL : defaultHome
            let firstTab = PersistedBrowserTab(title: "Đọc Truyện", urlString: startURL, scrollY: 0)
            self.tabs = [firstTab]
            self.activeTabID = firstTab.id
            writeSessionImmediately()
        }

        UNUserNotificationCenter.current().delegate = notificationDelegate
        setupSystemLifecycleObservers()
    }

    private func setupSystemLifecycleObservers() {
        let nc = NotificationCenter.default

        // Lưu tức thì xuống ổ cứng mỗi khi vuốt thoát ra màn hình chính hoặc khóa máy
        lifecycleObservers.append(
            nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.writeSessionImmediately()
                }
            }
        )
        lifecycleObservers.append(
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.writeSessionImmediately()
                }
            }
        )

        // Khi iOS cảnh báo thiếu RAM: tự động ngủ đông các Tab nằm khuất phía sau để giữ App sống 100%, không bao giờ văng!
        lifecycleObservers.append(
            nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.hibernateBackgroundTabsOnLowMemory()
                }
            }
        )
    }

    func attachDependencies(
        coordinator: TranslationCoordinator,
        settings: AppSettingsStore,
        library: OfflineLibraryStore
    ) {
        self.coordinator = coordinator
        self.settings = settings
        self.library = library

        for vm in liveViewModels.values {
            vm.attach(coordinator: coordinator, settings: settings, library: library)
        }
        syncTabForegroundStates()
    }

    func setBrowserTabOnScreen(_ onScreen: Bool) {
        guard isBrowserTabOnScreen != onScreen else { return }
        isBrowserTabOnScreen = onScreen
        syncTabForegroundStates()
        refreshGlobalAutoPilotState()
    }

    func syncTabForegroundStates() {
        let activeVM = viewModel(for: activeTabID)
        if let coord = coordinator, let set = settings, let lib = library {
            activeVM.attach(coordinator: coord, settings: set, library: lib)
        }
        for (id, vm) in liveViewModels {
            vm.setTabForegroundActive(isBrowserTabOnScreen && id == activeTabID)
        }
    }

    /// Danh sách các WKWebView đang chạy Cày & Lưu ngầm (khi người dùng đang ở tab Kho Offline hoặc đang xem Tab web khác)
    var backgroundAutoPilotWebViews: [WKWebView] {
        var result: [WKWebView] = []
        for (id, vm) in liveViewModels where vm.isAutoPilotRunning {
            if !isBrowserTabOnScreen || id != activeTabID {
                if let wv = vm.webView {
                    result.append(wv)
                }
            }
        }
        return result
    }

    var activeViewModel: BrowserViewModel {
        viewModel(for: activeTabID)
    }

    func viewModel(for tabID: UUID) -> BrowserViewModel {
        let resolvedID = tabs.contains(where: { $0.id == tabID }) ? tabID : tabs[0].id
        touchLRU(resolvedID)

        if let existing = liveViewModels[resolvedID] {
            return existing
        }

        let meta = tabs.first(where: { $0.id == resolvedID }) ?? tabs[0]
        let vm = BrowserViewModel(
            tabID: meta.id,
            initialURL: meta.urlString,
            initialTitle: meta.title,
            initialScrollY: meta.scrollY
        )

        if let coord = coordinator, let set = settings, let lib = library {
            vm.attach(coordinator: coord, settings: set, library: lib)
        }

        vm.onPersistTabState = { [weak self] id, url, title, scrollY, immediate in
            self?.updatePersistedTab(id: id, url: url, title: title, scrollY: scrollY, immediate: immediate)
        }

        vm.onRequestOpenNewTab = { [weak self] newURL, switchToNew in
            self?.openNewTab(urlString: newURL, switchToNew: switchToNew)
        }

        vm.onAutoPilotStateChanged = { [weak self] in
            self?.refreshGlobalAutoPilotState()
        }

        vm.onAutoPilotCompleted = { [weak self] id, chapID, title, count in
            self?.handleAutoPilotCompleted(tabID: id, chapterID: chapID, title: title, pageCount: count)
        }

        liveViewModels[resolvedID] = vm
        evictExcessLiveWebViewsIfNeeded()
        return vm
    }

    // MARK: - Thao tác Mở Tab mới, Chuyển Tab, Nhân đôi Tab & Đóng Tab (chỉ xóa khi người dùng tự tay bấm Đóng!)

    func openNewTab(urlString: String? = nil, switchToNew: Bool = true) {
        let defaultURL = settings?.homeURL ?? "https://www.google.com"
        let cleanURL = (urlString?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? defaultURL
        let newTab = PersistedBrowserTab(title: "Tab mới", urlString: cleanURL, scrollY: 0)
        tabs.append(newTab)
        if switchToNew {
            activeTabID = newTab.id
            _ = viewModel(for: newTab.id)
            syncTabForegroundStates()
        }
        writeSessionImmediately()
    }

    func duplicateTab(_ tabID: UUID) {
        guard let source = tabs.first(where: { $0.id == tabID }) else { return }
        let copy = PersistedBrowserTab(
            title: source.title,
            urlString: source.urlString,
            scrollY: source.scrollY
        )
        if let idx = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs.insert(copy, at: idx + 1)
        } else {
            tabs.append(copy)
        }
        activeTabID = copy.id
        _ = viewModel(for: copy.id)
        syncTabForegroundStates()
        writeSessionImmediately()
    }

    func selectTab(_ tabID: UUID) {
        guard tabs.contains(where: { $0.id == tabID }) else { return }
        activeTabID = tabID
        touchLRU(tabID)
        _ = viewModel(for: tabID)
        syncTabForegroundStates()
        writeSessionImmediately()
    }

    func closeTab(_ tabID: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == tabID }) else { return }

        if let vm = liveViewModels.removeValue(forKey: tabID) {
            vm.hibernateWebView()
        }
        lruTabOrder.removeAll { $0 == tabID }
        tabs.remove(at: idx)

        if tabs.isEmpty {
            let home = settings?.homeURL ?? "https://www.google.com"
            let fresh = PersistedBrowserTab(title: "Tab mới", urlString: home, scrollY: 0)
            tabs = [fresh]
            activeTabID = fresh.id
        } else if activeTabID == tabID {
            let nextIdx = min(idx, tabs.count - 1)
            activeTabID = tabs[nextIdx].id
        }

        syncTabForegroundStates()
        writeSessionImmediately()
    }

    func closeAllOtherTabs(keeping keepID: UUID) {
        guard let kept = tabs.first(where: { $0.id == keepID }) else { return }
        for (id, vm) in liveViewModels where id != keepID {
            vm.hibernateWebView()
        }
        liveViewModels = liveViewModels.filter { $0.key == keepID }
        lruTabOrder = [keepID]
        tabs = [kept]
        activeTabID = keepID
        syncTabForegroundStates()
        writeSessionImmediately()
    }

    func refreshAllAdBlockers(enabled: Bool) {
        for vm in liveViewModels.values {
            vm.refreshAdBlocker(enabled: enabled)
        }
    }

    func syncAllJSConfigs() {
        for vm in liveViewModels.values {
            vm.syncJSConfig()
        }
    }

    // MARK: - Điều phối Cày & Dịch Lưu Ngầm + Thông báo Rung / Âm báo / Push khi xong Tập

    func refreshGlobalAutoPilotState() {
        let runningVMs = liveViewModels.values.filter { $0.isAutoPilotRunning }
        UIApplication.shared.isIdleTimerDisabled = !runningVMs.isEmpty

        if let bgCandidate = runningVMs.first(where: { !isBrowserTabOnScreen || $0.id != activeTabID }) ?? runningVMs.first {
            requestNotificationPermissionIfNeeded()
            beginIOSBackgroundTaskIfNeeded()
            backgroundCrawlRunningTabID = bgCandidate.id
            backgroundCrawlStatusText = bgCandidate.autoPilotStatusText ?? "Đang cày & dịch lưu ngầm..."
        } else {
            backgroundCrawlRunningTabID = nil
            backgroundCrawlStatusText = nil
            endIOSBackgroundTaskIfNeeded()
        }
    }

    private func handleAutoPilotCompleted(tabID: UUID, chapterID: UUID?, title: String, pageCount: Int) {
        refreshGlobalAutoPilotState()

        // Rung phản hồi thành công + Tiếng chuông báo nhẹ để người dùng biết ngay dù đang chăm chú đọc Tập 1!
        let feedback = UINotificationFeedbackGenerator()
        feedback.notificationOccurred(.success)
        AudioServicesPlaySystemSound(1007)

        let isRunningInBackgroundFromUserView = !isBrowserTabOnScreen || (tabID != activeTabID)
        if isRunningInBackgroundFromUserView {
            completedCrawlNotice = CompletedCrawlNotice(
                tabID: tabID,
                chapterID: chapterID,
                chapterTitle: title,
                pageCount: pageCount
            )
        }

        if UIApplication.shared.applicationState != .active {
            sendLocalCompletionNotification(title: title, pageCount: pageCount)
        }
    }

    private func requestNotificationPermissionIfNeeded() {
        guard !hasRequestedNotificationAuth else { return }
        hasRequestedNotificationAuth = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func sendLocalCompletionNotification(title: String, pageCount: Int) {
        let content = UNMutableNotificationContent()
        content.title = "🎉 Đã dịch & lưu ngầm xong!"
        content.body = "\"\(title)\" (\(pageCount) trang Tiếng Việt) đã vào Kho Offline. Bạn có thể qua chạy tập tiếp theo!"
        content.sound = .default

        let req = UNNotificationRequest(
            identifier: "ct_crawl_done_\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    private func beginIOSBackgroundTaskIfNeeded() {
        guard iosBackgroundTaskID == .invalid else { return }
        iosBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "ComicTransAutoPilot") { [weak self] in
            Task { @MainActor in
                self?.endIOSBackgroundTaskIfNeeded()
            }
        }
    }

    private func endIOSBackgroundTaskIfNeeded() {
        guard iosBackgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(iosBackgroundTaskID)
        iosBackgroundTaskID = .invalid
    }

    // MARK: - Quản lý bộ nhớ LRU & Ghi ổ cứng chống mất trang

    private func touchLRU(_ id: UUID) {
        lruTabOrder.removeAll { $0 == id }
        lruTabOrder.append(id)
    }

    private func evictExcessLiveWebViewsIfNeeded() {
        guard liveViewModels.count > maxLiveWebViews else { return }
        for candidateID in lruTabOrder {
            if liveViewModels.count <= maxLiveWebViews { break }
            if candidateID == activeTabID { continue }
            if let vm = liveViewModels[candidateID], !vm.isAutoPilotRunning && !vm.isAutoPilotPaused {
                vm.hibernateWebView()
                liveViewModels.removeValue(forKey: candidateID)
            }
        }
    }

    private func hibernateBackgroundTabsOnLowMemory() {
        writeSessionImmediately()
        Task { await ImageFetcher.shared.clearCache() }
        for (id, vm) in liveViewModels where id != activeTabID && !vm.isAutoPilotRunning && !vm.isAutoPilotPaused {
            vm.hibernateWebView()
            liveViewModels.removeValue(forKey: id)
        }
    }

    private func updatePersistedTab(
        id: UUID,
        url: String,
        title: String,
        scrollY: Double,
        immediate: Bool
    ) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        var changed = false
        if !url.isEmpty && tabs[idx].urlString != url {
            tabs[idx].urlString = url
            changed = true
        }
        if !title.isEmpty && tabs[idx].title != title {
            tabs[idx].title = title
            changed = true
        }
        if abs(tabs[idx].scrollY - scrollY) >= 8 {
            tabs[idx].scrollY = scrollY
            changed = true
        }

        guard changed || immediate else { return }
        if immediate {
            writeSessionImmediately()
        } else {
            scheduleDebouncedDiskWrite()
        }
    }

    private func scheduleDebouncedDiskWrite() {
        pendingDiskWriteTask?.cancel()
        pendingDiskWriteTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.writeSessionImmediately()
        }
    }

    func writeSessionImmediately() {
        pendingDiskWriteTask?.cancel()
        pendingDiskWriteTask = nil
        let payload = PersistedTabSessionFile(activeTabID: activeTabID, tabs: tabs)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: sessionFileURL, options: .atomic)
        }
    }
}
