import SwiftUI

@main
struct ComicTransBrowserApp: App {
    @StateObject private var settings = AppSettingsStore()
    @StateObject private var translationCoordinator = TranslationCoordinator()
    @StateObject private var libraryStore = OfflineLibraryStore()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(settings)
                .environmentObject(translationCoordinator)
                .environmentObject(libraryStore)
        }
    }
}
