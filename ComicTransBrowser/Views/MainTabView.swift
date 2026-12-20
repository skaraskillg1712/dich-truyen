import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var translationCoordinator: TranslationCoordinator
    @EnvironmentObject private var libraryStore: OfflineLibraryStore

    @StateObject private var tabManager = BrowserTabManager()
    @State private var selectedTab: Int = 0
    @State private var isBgCrawlPillMinimized: Bool = false

    var body: some View {
        TabView(selection: $selectedTab) {
            BrowserScreen(
                tabManager: tabManager,
                onJumpToOfflineLibrary: {
                    selectedTab = 1
                }
            )
            .tabItem {
                Label("Đọc Web", systemImage: "globe")
            }
            .tag(0)

            OfflineLibraryScreen()
                .tabItem {
                    Label("Kho Offline", systemImage: "arrow.down.doc.fill")
                }
                .badge(libraryStore.chapters.count)
                .tag(1)

            LocalPhotoTranslatorView()
                .tabItem {
                    Label("Dịch Ảnh Máy", systemImage: "photo.on.rectangle.angled")
                }
                .tag(2)

            SettingsScreen(tabManager: tabManager)
                .tabItem {
                    Label("Cài Đặt", systemImage: "gearshape.fill")
                }
                .tag(3)
        }
        .background {
            ZStack {
                // Giữ WKWebView đang Cày & Lưu ngầm luôn sống 100% tốc độ trong UIWindow ngay cả khi người dùng đang đọc ở Kho Offline!
                BackgroundAutoPilotKeepAliveHostView(
                    backgroundWebViews: tabManager.backgroundAutoPilotWebViews
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)

                #if canImport(Translation)
                if #available(iOS 18.0, *) {
                    AppleTranslationHostView(coordinator: translationCoordinator)
                }
                #endif
            }
        }
        .overlay(alignment: .top) {
            backgroundCrawlOverlay
        }
        .onAppear {
            tabManager.setBrowserTabOnScreen(selectedTab == 0)
            tabManager.attachDependencies(
                coordinator: translationCoordinator,
                settings: settings,
                library: libraryStore
            )
        }
        .onChange(of: selectedTab) { newTab in
            tabManager.setBrowserTabOnScreen(newTab == 0)
        }
    }

    // MARK: - Thẻ Thông báo Nổi Toàn Ứng Dụng (Hiện ngay trên màn hình đọc Offline khi Tập chạy ngầm vừa xong!)

    @ViewBuilder
    private var backgroundCrawlOverlay: some View {
        if let notice = tabManager.completedCrawlNotice {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title3)
                        .foregroundColor(.white)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("🎉 Đã dịch & lưu ngầm xong!")
                            .font(.subheadline.weight(.heavy))
                            .foregroundColor(.white)

                        Text("\"\(notice.chapterTitle)\" (\(notice.pageCount) trang Tiếng Việt) đã sẵn sàng trong Kho Offline.")
                            .font(.caption.weight(.medium))
                            .foregroundColor(.white.opacity(0.95))
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    Button {
                        tabManager.completedCrawlNotice = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundColor(.white.opacity(0.88))
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        let targetTabID = notice.tabID
                        tabManager.completedCrawlNotice = nil
                        tabManager.selectTab(targetTabID)
                        selectedTab = 0
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "globe")
                                .font(.caption.weight(.bold))
                            Text("Qua Web bấm chạy Tập tiếp theo")
                                .font(.caption.weight(.bold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white)
                        .foregroundColor(Color(red: 0.05, green: 0.52, blue: 0.32))
                        .clipShape(Capsule())
                    }

                    Button {
                        tabManager.completedCrawlNotice = nil
                    } label: {
                        Text("Đọc tiếp tại đây")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.2))
                            .foregroundColor(.white)
                            .clipShape(Capsule())
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(red: 0.06, green: 0.62, blue: 0.38))
                    .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 4)
            )
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .transition(.move(edge: .top).combined(with: .opacity))
        } else if let runningTabID = tabManager.backgroundCrawlRunningTabID,
                  (selectedTab != 0 || runningTabID != tabManager.activeTabID) {
            if isBgCrawlPillMinimized {
                HStack {
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isBgCrawlPillMinimized = false
                        }
                    } label: {
                        HStack(spacing: 5) {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.68)
                            Text("Đang lưu ngầm")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.indigo.opacity(0.92))
                        .clipShape(Capsule())
                        .shadow(color: .black.opacity(0.2), radius: 4, x: 0, y: 2)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
            } else {
                HStack(spacing: 7) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.72)

                    Text("Ngầm: \(tabManager.backgroundCrawlStatusText ?? "Đang cày & dịch...")")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button {
                        tabManager.selectTab(runningTabID)
                        selectedTab = 0
                    } label: {
                        Text("Xem")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.white)
                            .foregroundColor(.indigo)
                            .clipShape(Capsule())
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isBgCrawlPillMinimized = true
                        }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(Color.indigo.opacity(0.94))
                        .shadow(color: .black.opacity(0.22), radius: 5, x: 0, y: 2)
                )
                .padding(.horizontal, 10)
                .padding(.top, 6)
            }
        }
    }
}
