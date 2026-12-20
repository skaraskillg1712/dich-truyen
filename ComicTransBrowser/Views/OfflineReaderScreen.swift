import SwiftUI
import UIKit

// MARK: - Khung hiển thị 1 tấm ảnh truyện + lớp bong bóng Tiếng Việt đè chuẩn tọa độ

struct ComicTranslatedImageView: View {
    let image: UIImage
    let bubbles: [TranslatedBubble]
    let overlaysVisible: Bool
    let fontScale: Double
    let isTranslating: Bool

    @State private var peekedBubbleIDs: Set<String> = []

    var body: some View {
        let imgW = max(image.size.width, 1)
        let imgH = max(image.size.height, 1)
        let aspect = imgW / imgH

        Image(uiImage: image)
            .resizable()
            .aspectRatio(aspect, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height

                    if overlaysVisible {
                        ForEach(bubbles) { bubble in
                            let bw = max(16, bubble.normW * w)
                            let bh = max(14, bubble.normH * h)
                            let cx = (bubble.normX + bubble.normW * 0.5) * w
                            let cy = (bubble.normY + bubble.normH * 0.5) * h
                            let isPeeked = peekedBubbleIDs.contains(bubble.id)

                            Text(bubble.translatedText)
                                .font(.system(size: estimatedFontSize(boxW: bw, boxH: bh, text: bubble.translatedText), weight: .bold))
                                .foregroundColor(Color(hex: bubble.textHex))
                                .multilineTextAlignment(.center)
                                .lineSpacing(0)
                                .minimumScaleFactor(0.25)
                                .padding(.horizontal, 2)
                                .padding(.vertical, 1)
                                .frame(width: bw, height: bh)
                                .clipped()
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color(hex: bubble.backgroundHex))
                                        .shadow(color: .black.opacity(0.16), radius: 1.5, x: 0, y: 1)
                                )
                                .opacity(isPeeked ? 0.06 : 1.0)
                                .position(x: cx, y: cy)
                                .onTapGesture {
                                    if isPeeked {
                                        peekedBubbleIDs.remove(bubble.id)
                                    } else {
                                        peekedBubbleIDs.insert(bubble.id)
                                    }
                                }
                        }
                    }

                    if isTranslating {
                        HStack(spacing: 6) {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.75)
                            Text("Đang dịch Offline...")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
            }
    }

    private func estimatedFontSize(boxW: CGFloat, boxH: CGFloat, text: String) -> CGFloat {
        let count = CGFloat(max(text.count, 1))
        let area = boxW * boxH
        let raw = sqrt(area / max(count * 0.72, 1.0)) * CGFloat(fontScale)
        let cap = min(22.0 * CGFloat(fontScale), max(10.0, min(boxW * 0.35, boxH * 0.55)))
        return max(9.0, min(cap, raw))
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        if cleaned.count == 6 {
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        } else {
            (r, g, b) = (255, 255, 255)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: 0.96
        )
    }
}

// MARK: - Danh sách & Trình đọc các chương đã lưu Offline

struct OfflineLibraryScreen: View {
    @EnvironmentObject private var libraryStore: OfflineLibraryStore

    var body: some View {
        NavigationStack {
            Group {
                if libraryStore.chapters.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 48))
                            .foregroundColor(.secondary)
                        Text("Chưa có chương Offline nào")
                            .font(.headline)
                        Text("Khi đang đọc chương truyện ở tab Đọc Web, bấm nút mũi tên tải xuống ở góc dưới bên phải để lưu nguyên chương về đọc & dịch Offline 100% không cần mạng.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(libraryStore.chapters) { chapter in
                            NavigationLink(value: chapter.id) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(chapter.title)
                                        .font(.body.weight(.semibold))
                                        .lineLimit(2)
                                    Text("\(chapter.pages.count) trang • \(chapter.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        .onDelete(perform: libraryStore.deleteChapters)
                    }
                }
            }
            .navigationTitle("Kho Truyện Offline")
            .navigationDestination(for: UUID.self) { chapID in
                OfflineChapterReaderView(chapterID: chapID)
            }
        }
    }
}

struct OfflineChapterReaderView: View {
    let chapterID: UUID

    @EnvironmentObject private var libraryStore: OfflineLibraryStore
    @EnvironmentObject private var translationCoordinator: TranslationCoordinator
    @EnvironmentObject private var settings: AppSettingsStore

    @State private var overlaysVisible: Bool = true
    @State private var translatingPageIDs: Set<String> = []
    @State private var isBatchTranslatingAll: Bool = false
    @State private var exportAlertMessage: String? = nil

    private var chapter: OfflineChapter? {
        libraryStore.chapters.first(where: { $0.id == chapterID })
    }

    var body: some View {
        Group {
            if let currentChapter = chapter {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(currentChapter.pages) { page in
                            if let uiImage = libraryStore.loadPageImage(chapter: currentChapter, page: page) {
                                ComicTranslatedImageView(
                                    image: uiImage,
                                    bubbles: page.cachedBubbles ?? [],
                                    overlaysVisible: overlaysVisible,
                                    fontScale: settings.fontScale,
                                    isTranslating: translatingPageIDs.contains(page.id)
                                )
                                .onAppear {
                                    if page.cachedBubbles == nil {
                                        translateSinglePage(chapter: currentChapter, page: page, image: uiImage)
                                    }
                                }
                            }
                        }
                    }
                }
                .navigationTitle(currentChapter.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button {
                            overlaysVisible.toggle()
                        } label: {
                            Image(systemName: overlaysVisible ? "eye.fill" : "eye.slash")
                        }

                        Menu {
                            Button {
                                exportTranslatedPagesToPhotos(currentChapter)
                            } label: {
                                Label("Xuất ảnh Tiếng Việt vào Album Ảnh iPhone", systemImage: "photo.on.rectangle")
                            }

                            Button {
                                batchTranslateEntireChapter(currentChapter)
                            } label: {
                                Label("Dịch trước toàn bộ chương", systemImage: "sparkles")
                            }

                            Button(role: .destructive) {
                                libraryStore.clearCachedBubbles(for: currentChapter.id)
                            } label: {
                                Label("Xóa bản dịch cũ & dịch lại", systemImage: "arrow.clockwise")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                .alert("Thông báo", isPresented: Binding(
                    get: { exportAlertMessage != nil },
                    set: { if !$0 { exportAlertMessage = nil } }
                )) {
                    Button("Đóng", role: .cancel) { exportAlertMessage = nil }
                } message: {
                    Text(exportAlertMessage ?? "")
                }
            } else {
                Text("Không tìm thấy chương truyện.")
                    .foregroundColor(.secondary)
            }
        }
    }

    private func translateSinglePage(chapter: OfflineChapter, page: OfflineChapterPage, image: UIImage) {
        guard !translatingPageIDs.contains(page.id) else { return }
        translatingPageIDs.insert(page.id)

        Task {
            defer { translatingPageIDs.remove(page.id) }
            let outcome = await translationCoordinator.processComicImage(
                image,
                imageKey: "offline_\(chapter.id.uuidString)_\(page.id)",
                sourceLanguage: settings.sourceLanguage,
                engineMode: settings.engineMode
            )
            if outcome.error == nil {
                libraryStore.updateCachedBubbles(
                    chapterID: chapter.id,
                    pageID: page.id,
                    bubbles: outcome.bubbles
                )
            }
        }
    }

    private func exportTranslatedPagesToPhotos(_ currentChapter: OfflineChapter) {
        Task {
            var exportedCount = 0
            for page in currentChapter.pages {
                guard let baseImg = libraryStore.loadPageImage(chapter: currentChapter, page: page) else { continue }
                let flattened = OfflineLibraryStore.renderFlattenedImage(
                    baseImage: baseImg,
                    bubbles: page.cachedBubbles ?? [],
                    fontScale: settings.fontScale
                )
                UIImageWriteToSavedPhotosAlbum(flattened, nil, nil, nil)
                exportedCount += 1
            }
            exportAlertMessage = "Đã xuất \(exportedCount) trang truyện đã ghép cứng chữ Tiếng Việt vào ứng dụng Ảnh (Photos) trên iPhone!"
        }
    }

    private func batchTranslateEntireChapter(_ currentChapter: OfflineChapter) {
        guard !isBatchTranslatingAll else { return }
        isBatchTranslatingAll = true
        Task {
            defer { isBatchTranslatingAll = false }
            for page in currentChapter.pages {
                if page.cachedBubbles != nil { continue }
                guard let img = libraryStore.loadPageImage(chapter: currentChapter, page: page) else { continue }
                translatingPageIDs.insert(page.id)
                let outcome = await translationCoordinator.processComicImage(
                    img,
                    imageKey: "offline_\(currentChapter.id.uuidString)_\(page.id)",
                    sourceLanguage: settings.sourceLanguage,
                    engineMode: settings.engineMode
                )
                translatingPageIDs.remove(page.id)
                if outcome.error == nil {
                    libraryStore.updateCachedBubbles(
                        chapterID: currentChapter.id,
                        pageID: page.id,
                        bubbles: outcome.bubbles
                    )
                }
            }
        }
    }
}
