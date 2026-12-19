import SwiftUI
import PhotosUI
import UIKit

struct LocalPhotoItem: Identifiable {
    let id: String
    let image: UIImage
    var bubbles: [TranslatedBubble] = []
    var isTranslating: Bool = false
}

struct LocalPhotoTranslatorView: View {
    @EnvironmentObject private var translationCoordinator: TranslationCoordinator
    @EnvironmentObject private var settings: AppSettingsStore

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var pages: [LocalPhotoItem] = []
    @State private var overlaysVisible: Bool = true

    var body: some View {
        NavigationStack {
            Group {
                if pages.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "photo.stack")
                            .font(.system(size: 50))
                            .foregroundColor(.accentColor)

                        Text("Dịch Ảnh Truyện Trong Máy")
                            .font(.headline)

                        Text("Chọn một hoặc nhiều trang truyện tranh từ Thư viện Ảnh trên iPhone để quét chữ và dịch đè Tiếng Việt hoàn toàn Offline.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)

                        PhotosPicker(
                            selection: $pickerItems,
                            maxSelectionCount: 50,
                            matching: .images
                        ) {
                            Label("Chọn ảnh truyện từ máy", systemImage: "plus.circle.fill")
                                .font(.body.weight(.semibold))
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .background(Color.accentColor)
                                .foregroundColor(.white)
                                .clipShape(Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(pages) { page in
                                ComicTranslatedImageView(
                                    image: page.image,
                                    bubbles: page.bubbles,
                                    overlaysVisible: overlaysVisible,
                                    fontScale: settings.fontScale,
                                    isTranslating: page.isTranslating
                                )
                            }
                        }
                    }
                }
            }
            .navigationTitle("Dịch Ảnh Máy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    if !pages.isEmpty {
                        Button("Xóa") {
                            pages.removeAll()
                            pickerItems.removeAll()
                        }
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !pages.isEmpty {
                        Button {
                            overlaysVisible.toggle()
                        } label: {
                            Image(systemName: overlaysVisible ? "eye.fill" : "eye.slash")
                        }
                    }

                    PhotosPicker(
                        selection: $pickerItems,
                        maxSelectionCount: 50,
                        matching: .images
                    ) {
                        Image(systemName: "photo.badge.plus")
                    }
                }
            }
            .onChange(of: pickerItems) { newItems in
                loadAndTranslateSelectedPhotos(newItems)
            }
        }
    }

    private func loadAndTranslateSelectedPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            var loaded: [LocalPhotoItem] = []
            for (idx, item) in items.enumerated() {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    loaded.append(LocalPhotoItem(id: "local_\(UUID().uuidString)_\(idx)", image: img, isTranslating: true))
                }
            }
            pages = loaded

            for idx in pages.indices {
                let pageID = pages[idx].id
                let img = pages[idx].image
                let outcome = await translationCoordinator.processComicImage(
                    img,
                    imageKey: pageID,
                    sourceLanguage: settings.sourceLanguage,
                    engineMode: settings.engineMode
                )
                if let currentIdx = pages.firstIndex(where: { $0.id == pageID }) {
                    pages[currentIdx].bubbles = outcome.bubbles
                    pages[currentIdx].isTranslating = false
                }
            }
        }
    }
}
