import Foundation
import UIKit

struct CollectedWebPageItem: Sendable {
    let imageURL: String
    let dataURL: String?
    let preTranslatedBubbles: [TranslatedBubble]?
}

@MainActor
final class OfflineLibraryStore: ObservableObject {
    @Published var bookmarks: [BookmarkItem] = []
    @Published var chapters: [OfflineChapter] = []
    @Published var downloadStatusText: String? = nil

    private let bookmarksFileURL: URL
    private let chaptersIndexURL: URL
    private let chaptersRootDir: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.bookmarksFileURL = docs.appendingPathComponent("bookmarks.json")
        self.chaptersIndexURL = docs.appendingPathComponent("offline_chapters.json")
        self.chaptersRootDir = docs.appendingPathComponent("OfflineChapters", isDirectory: true)

        try? FileManager.default.createDirectory(at: chaptersRootDir, withIntermediateDirectories: true)
        loadBookmarks()
        loadChapters()
    }

    // MARK: - Dấu trang (Bookmarks)

    private func loadBookmarks() {
        if let data = try? Data(contentsOf: bookmarksFileURL),
           let decoded = try? JSONDecoder().decode([BookmarkItem].self, from: data) {
            self.bookmarks = decoded
            return
        }
        self.bookmarks = [
            BookmarkItem(title: "Google Tìm Truyện Raw", urlString: "https://www.google.com"),
            BookmarkItem(title: "Baozimh (Manhua Trung)", urlString: "https://m.baozimh.com"),
            BookmarkItem(title: "MangaDex (Đa ngôn ngữ)", urlString: "https://mangadex.org"),
            BookmarkItem(title: "Naver Webtoon (Hàn Raw)", urlString: "https://m.comic.naver.com")
        ]
        saveBookmarks()
    }

    private func saveBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            try? data.write(to: bookmarksFileURL, options: .atomic)
        }
    }

    func addBookmark(title: String, urlString: String) {
        let cleanURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else { return }
        if bookmarks.contains(where: { $0.urlString == cleanURL }) { return }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        bookmarks.insert(
            BookmarkItem(title: cleanTitle.isEmpty ? cleanURL : cleanTitle, urlString: cleanURL),
            at: 0
        )
        saveBookmarks()
    }

    func deleteBookmarks(at offsets: IndexSet) {
        bookmarks.remove(atOffsets: offsets)
        saveBookmarks()
    }

    // MARK: - Chương truyện đã tải & dịch sẵn Offline

    private func loadChapters() {
        if let data = try? Data(contentsOf: chaptersIndexURL),
           let decoded = try? JSONDecoder().decode([OfflineChapter].self, from: data) {
            self.chapters = decoded
        }
    }

    func saveChaptersIndex() {
        if let data = try? JSONEncoder().encode(chapters) {
            try? data.write(to: chaptersIndexURL, options: .atomic)
        }
    }

    func imageURL(for chapter: OfflineChapter, page: OfflineChapterPage) -> URL {
        chaptersRootDir
            .appendingPathComponent(chapter.folderName, isDirectory: true)
            .appendingPathComponent(page.fileName)
    }

    func loadPageImage(chapter: OfflineChapter, page: OfflineChapterPage) -> UIImage? {
        let url = imageURL(for: chapter, page: page)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    func updateCachedBubbles(chapterID: UUID, pageID: String, bubbles: [TranslatedBubble]) {
        guard let cIdx = chapters.firstIndex(where: { $0.id == chapterID }),
              let pIdx = chapters[cIdx].pages.firstIndex(where: { $0.id == pageID }) else {
            return
        }
        chapters[cIdx].pages[pIdx].cachedBubbles = bubbles
        saveChaptersIndex()
    }

    func clearCachedBubbles(for chapterID: UUID) {
        guard let cIdx = chapters.firstIndex(where: { $0.id == chapterID }) else { return }
        for i in chapters[cIdx].pages.indices {
            chapters[cIdx].pages[i].cachedBubbles = nil
        }
        saveChaptersIndex()
    }

    func deleteChapters(at offsets: IndexSet) {
        for idx in offsets {
            let folder = chaptersRootDir.appendingPathComponent(chapters[idx].folderName, isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
        }
        chapters.remove(atOffsets: offsets)
        saveChaptersIndex()
    }

    /// Tạo mới một bộ/chương rỗng khi bắt đầu phiên "Tự Cày & Lưu" để gom nối tiếp từng ảnh (kể cả truyện lật từng trang!)
    func createIncrementalChapterSession(title: String, sourceURL: String) throws -> OfflineChapter {
        let chapterID = UUID()
        let folderName = chapterID.uuidString
        let folderURL = chaptersRootDir.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let chapter = OfflineChapter(
            id: chapterID,
            title: cleanTitle.isEmpty ? "Truyện tự cày Offline" : cleanTitle,
            sourceURL: sourceURL.components(separatedBy: "#").first ?? sourceURL,
            folderName: folderName,
            pages: []
        )
        chapters.insert(chapter, at: 0)
        saveChaptersIndex()
        return chapter
    }

    /// Nối thêm các trang ảnh mới vừa dịch xong vào bộ đang cày dở (lưu xuống ổ cứng ngay lập tức từng trang, không mất nếu dừng giữa chừng)
    func appendPagesToSessionChapter(
        chapterID: UUID,
        pageURL: String,
        items: [CollectedWebPageItem],
        coordinator: TranslationCoordinator?,
        sourceLanguage: ComicSourceLanguage,
        engineMode: TranslationEngineMode
    ) async -> Int {
        guard let cIdx = chapters.firstIndex(where: { $0.id == chapterID }) else { return 0 }
        let folderName = chapters[cIdx].folderName
        let folderURL = chaptersRootDir.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        var addedCount = 0

        for item in items {
            guard let currentChapterIdx = chapters.firstIndex(where: { $0.id == chapterID }) else { break }
            let nextNumber = chapters[currentChapterIdx].pages.count + 1
            downloadStatusText = "Đang lưu trang thứ \(nextNumber) vào Kho Offline..."

            do {
                let uiImage = try await ImageFetcher.shared.fetchImage(
                    dataURLOrNil: item.dataURL,
                    imageURLString: item.imageURL,
                    pageURLString: pageURL
                )
                guard let jpgData = uiImage.jpegData(compressionQuality: 0.90) ?? uiImage.pngData() else {
                    continue
                }

                var finalBubbles = item.preTranslatedBubbles
                if finalBubbles == nil, let coord = coordinator {
                    downloadStatusText = "Đang dịch nốt trang \(nextNumber) trước khi lưu vào Kho Offline..."
                    var outcome = await coord.processComicImage(
                        uiImage,
                        imageKey: item.imageURL.isEmpty ? "crawl_\(chapterID)_\(nextNumber)" : item.imageURL,
                        sourceLanguage: sourceLanguage,
                        engineMode: engineMode
                    )
                    if outcome.error != nil {
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        outcome = await coord.processComicImage(
                            uiImage,
                            imageKey: "retry_crawl_\(chapterID)_\(nextNumber)",
                            sourceLanguage: sourceLanguage,
                            engineMode: engineMode
                        )
                    }
                    if outcome.error == nil {
                        finalBubbles = outcome.bubbles
                    }
                }

                let fileName = String(format: "page_%04d.jpg", nextNumber)
                let dest = folderURL.appendingPathComponent(fileName)
                try jpgData.write(to: dest, options: .atomic)

                if let latestIdx = chapters.firstIndex(where: { $0.id == chapterID }) {
                    let pageEntry = OfflineChapterPage(
                        id: "p_\(nextNumber)",
                        index: nextNumber - 1,
                        fileName: fileName,
                        cachedBubbles: finalBubbles
                    )
                    chapters[latestIdx].pages.append(pageEntry)
                    saveChaptersIndex()
                    addedCount += 1
                }
            } catch {
                continue
            }
        }

        downloadStatusText = nil
        // Nếu kết thúc mà chương rỗng 0 trang thì dọn bỏ
        if let checkIdx = chapters.firstIndex(where: { $0.id == chapterID }),
           chapters[checkIdx].pages.isEmpty && addedCount == 0 {
            // Giữ tạm cho tới khi phiên kết thúc hoàn toàn
        }
        return addedCount
    }

    func removeChapterIfEmpty(chapterID: UUID) {
        guard let idx = chapters.firstIndex(where: { $0.id == chapterID }),
              chapters[idx].pages.isEmpty else {
            return
        }
        let folder = chaptersRootDir.appendingPathComponent(chapters[idx].folderName, isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        chapters.remove(at: idx)
        saveChaptersIndex()
    }

    /// Lưu toàn bộ ảnh + BẢN DỊCH TIẾNG VIỆT của chương đang mở vào Kho Offline (tự dịch nốt trang nào chưa dịch!)
    func saveTranslatedChapter(
        title: String,
        pageURL: String,
        items: [CollectedWebPageItem],
        coordinator: TranslationCoordinator?,
        sourceLanguage: ComicSourceLanguage,
        engineMode: TranslationEngineMode
    ) async throws -> OfflineChapter {
        let normalizedPageURL = pageURL.components(separatedBy: "#").first ?? pageURL

        // Nếu chương này đã từng lưu trước đó thì xóa thư mục cũ để cập nhật bản mới nhất (tránh lưu trùng)
        if let existingIdx = chapters.firstIndex(where: {
            ($0.sourceURL.components(separatedBy: "#").first ?? $0.sourceURL) == normalizedPageURL && !normalizedPageURL.isEmpty
        }) {
            let oldFolder = chaptersRootDir.appendingPathComponent(chapters[existingIdx].folderName, isDirectory: true)
            try? FileManager.default.removeItem(at: oldFolder)
            chapters.remove(at: existingIdx)
        }

        let chapterID = UUID()
        let folderName = chapterID.uuidString
        let folderURL = chaptersRootDir.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        var savedPages: [OfflineChapterPage] = []
        let total = items.count

        for (index, item) in items.enumerated() {
            downloadStatusText = "Đang lưu & đóng gói bản dịch \(index + 1)/\(total)..."
            do {
                let uiImage = try await ImageFetcher.shared.fetchImage(
                    dataURLOrNil: item.dataURL,
                    imageURLString: item.imageURL,
                    pageURLString: pageURL
                )
                guard let jpgData = uiImage.jpegData(compressionQuality: 0.90) ?? uiImage.pngData() else {
                    continue
                }

                // Nếu trang ảnh đã dịch trên web rồi thì lấy luôn bản dịch đó; nếu chưa thì dịch bổ sung đầy đủ ngay lúc lưu!
                var finalBubbles = item.preTranslatedBubbles
                if finalBubbles == nil, let coord = coordinator {
                    downloadStatusText = "Đang dịch nốt trang \(index + 1)/\(total) trước khi lưu..."
                    var outcome = await coord.processComicImage(
                        uiImage,
                        imageKey: item.imageURL.isEmpty ? "save_\(chapterID)_\(index)" : item.imageURL,
                        sourceLanguage: sourceLanguage,
                        engineMode: engineMode
                    )
                    if outcome.error != nil {
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        outcome = await coord.processComicImage(
                            uiImage,
                            imageKey: "retry_save_\(chapterID)_\(index)",
                            sourceLanguage: sourceLanguage,
                            engineMode: engineMode
                        )
                    }
                    if outcome.error == nil {
                        finalBubbles = outcome.bubbles
                    }
                }

                let fileName = String(format: "page_%03d.jpg", index + 1)
                let dest = folderURL.appendingPathComponent(fileName)
                try jpgData.write(to: dest, options: .atomic)
                savedPages.append(
                    OfflineChapterPage(
                        id: "p_\(index + 1)",
                        index: index,
                        fileName: fileName,
                        cachedBubbles: finalBubbles
                    )
                )
            } catch {
                continue
            }
        }

        downloadStatusText = nil

        guard !savedPages.isEmpty else {
            try? FileManager.default.removeItem(at: folderURL)
            throw NSError(
                domain: "ComicTrans",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Chưa lấy được ảnh truyện nào trên trang này. Hãy bấm 'Cuộn & Lưu' để trang tải hết ảnh rồi tự lưu."]
            )
        }

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let chapter = OfflineChapter(
            id: chapterID,
            title: cleanTitle.isEmpty ? "Chương đã dịch Offline" : cleanTitle,
            sourceURL: normalizedPageURL,
            folderName: folderName,
            pages: savedPages
        )
        chapters.insert(chapter, at: 0)
        saveChaptersIndex()
        return chapter
    }

    /// Vẽ cứng chữ Tiếng Việt đè thẳng vào file ảnh để xuất ra Thư viện Ảnh (Photos) của iPhone
    static func renderFlattenedImage(
        baseImage: UIImage,
        bubbles: [TranslatedBubble],
        fontScale: Double
    ) -> UIImage {
        guard !bubbles.isEmpty else { return baseImage }
        let size = CGSize(
            width: baseImage.size.width * baseImage.scale,
            height: baseImage.size.height * baseImage.scale
        )
        guard size.width >= 32, size.height >= 32 else { return baseImage }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { ctx in
            baseImage.draw(in: CGRect(origin: .zero, size: size))
            let cg = ctx.cgContext

            for b in bubbles where !b.translatedText.isEmpty {
                let rect = CGRect(
                    x: CGFloat(b.normX) * size.width,
                    y: CGFloat(b.normY) * size.height,
                    width: max(20, CGFloat(b.normW) * size.width),
                    height: max(16, CGFloat(b.normH) * size.height)
                )

                let bgColor = uiColorFromHex(b.backgroundHex, alpha: 0.96)
                let fgColor = uiColorFromHex(b.textHex, alpha: 1.0)

                let path = UIBezierPath(roundedRect: rect, cornerRadius: min(10, rect.height * 0.18))
                cg.setFillColor(bgColor.cgColor)
                path.fill()

                let insetRect = rect.insetBy(dx: 3, dy: 2)
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                paragraph.lineBreakMode = .byWordWrapping

                // Binary search cỡ chữ vừa khít khung ảnh gốc
                var lo: CGFloat = 8.0
                var hi: CGFloat = min(56.0, max(14.0, rect.height * 0.55)) * CGFloat(fontScale)
                var best: CGFloat = lo

                for _ in 0..<8 {
                    let mid = (lo + hi) * 0.5
                    let font = UIFont(name: "ChalkboardSE-Bold", size: mid) ?? UIFont.boldSystemFont(ofSize: mid)
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .paragraphStyle: paragraph
                    ]
                    let measured = (b.translatedText as NSString).boundingRect(
                        with: CGSize(width: max(8, insetRect.width), height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading],
                        attributes: attrs,
                        context: nil
                    )
                    if measured.height <= insetRect.height + 1 && measured.width <= insetRect.width + 1 {
                        best = mid
                        lo = mid
                    } else {
                        hi = mid
                    }
                }

                let finalFont = UIFont(name: "ChalkboardSE-Bold", size: best) ?? UIFont.boldSystemFont(ofSize: best)
                let drawAttrs: [NSAttributedString.Key: Any] = [
                    .font: finalFont,
                    .foregroundColor: fgColor,
                    .paragraphStyle: paragraph
                ]
                let finalMeasured = (b.translatedText as NSString).boundingRect(
                    with: CGSize(width: max(8, insetRect.width), height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: drawAttrs,
                    context: nil
                )
                let drawY = insetRect.minY + max(0, (insetRect.height - finalMeasured.height) * 0.5)
                let drawRect = CGRect(
                    x: insetRect.minX,
                    y: drawY,
                    width: insetRect.width,
                    height: min(insetRect.height, finalMeasured.height + 2)
                )
                (b.translatedText as NSString).draw(
                    with: drawRect,
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: drawAttrs,
                    context: nil
                )
            }
        }
    }

    private static func uiColorFromHex(_ hex: String, alpha: CGFloat) -> UIColor {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        if cleaned.count == 6 {
            let r = CGFloat((int >> 16) & 0xFF) / 255.0
            let g = CGFloat((int >> 8) & 0xFF) / 255.0
            let b = CGFloat(int & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: alpha)
        }
        return UIColor(white: 1.0, alpha: alpha)
    }
}
