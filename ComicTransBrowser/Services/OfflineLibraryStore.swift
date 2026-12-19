import Foundation
import UIKit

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
        // Gợi ý mặc định dễ tìm truyện Raw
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

    // MARK: - Chương truyện đã tải Offline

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

    /// Tải toàn bộ ảnh của chương truyện đang mở trên Web về máy để đọc & dịch Offline 100%
    func downloadChapter(title: String, pageURL: String, imageURLs: [String]) async throws -> OfflineChapter {
        let chapterID = UUID()
        let folderName = chapterID.uuidString
        let folderURL = chaptersRootDir.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

        var savedPages: [OfflineChapterPage] = []
        let total = imageURLs.count

        for (index, imgURLStr) in imageURLs.enumerated() {
            downloadStatusText = "Đang lưu \(index + 1)/\(total) ảnh..."
            do {
                let data = try await ImageFetcher.shared.fetchRawImageData(
                    imageURLString: imgURLStr,
                    pageURLString: pageURL
                )
                let fileName = String(format: "page_%03d.jpg", index + 1)
                let dest = folderURL.appendingPathComponent(fileName)
                try data.write(to: dest, options: .atomic)
                savedPages.append(
                    OfflineChapterPage(
                        id: "p_\(index + 1)",
                        index: index,
                        fileName: fileName,
                        cachedBubbles: nil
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
                userInfo: [NSLocalizedDescriptionKey: "Không tải được ảnh truyện nào trên trang này. Hãy cuộn xuống để trang tải ảnh trước rồi bấm Lưu lại."]
            )
        }

        let chapter = OfflineChapter(
            id: chapterID,
            title: title.isEmpty ? "Chương đã lưu" : title,
            sourceURL: pageURL,
            folderName: folderName,
            pages: savedPages
        )
        chapters.insert(chapter, at: 0)
        saveChaptersIndex()
        return chapter
    }
}
