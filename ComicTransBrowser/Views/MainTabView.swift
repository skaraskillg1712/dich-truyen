import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var translationCoordinator: TranslationCoordinator
    @EnvironmentObject private var libraryStore: OfflineLibraryStore

    @StateObject private var tabManager = BrowserTabManager()
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            BrowserScreen(tabManager: tabManager)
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
            #if canImport(Translation)
            if #available(iOS 18.0, *) {
                AppleTranslationHostView(coordinator: translationCoordinator)
            }
            #endif
        }
        .onAppear {
            tabManager.attachDependencies(
                coordinator: translationCoordinator,
                settings: settings,
                library: libraryStore
            )
        }
    }
}
