import Foundation

struct BookmarkItem: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var createdAt: Date

    init(id: UUID = UUID(), title: String, urlString: String, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.createdAt = createdAt
    }
}

struct OfflineChapterPage: Codable, Identifiable, Equatable {
    let id: String
    let index: Int
    let fileName: String
    var cachedBubbles: [TranslatedBubble]?
}

struct OfflineChapter: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var sourceURL: String
    var folderName: String
    var pages: [OfflineChapterPage]
    var createdAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        sourceURL: String,
        folderName: String,
        pages: [OfflineChapterPage],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.sourceURL = sourceURL
        self.folderName = folderName
        self.pages = pages
        self.createdAt = createdAt
    }
}
