import Foundation

enum ComicSourceLanguage: String, CaseIterable, Codable, Identifiable {
    case auto = "auto"
    case chineseSimplified = "zh-Hans"
    case chineseTraditional = "zh-Hant"
    case korean = "ko"
    case japanese = "ja"
    case english = "en"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Tự động"
        case .chineseSimplified: return "Trung (Giản thể)"
        case .chineseTraditional: return "Trung (Phồn thể)"
        case .korean: return "Hàn (Manhwa)"
        case .japanese: return "Nhật (Manga)"
        case .english: return "Anh (Comic)"
        }
    }

    var shortBadge: String {
        switch self {
        case .auto: return "AUTO"
        case .chineseSimplified: return "TRUNG"
        case .chineseTraditional: return "PHỒN"
        case .korean: return "HÀN"
        case .japanese: return "NHẬT"
        case .english: return "ANH"
        }
    }

    /// Ngôn ngữ truyền cho Apple Vision VNRecognizeTextRequest (nil = bật automaticallyDetectsLanguage)
    var visionRecognitionLanguages: [String]? {
        switch self {
        case .auto:
            return nil
        case .chineseSimplified:
            return ["zh-Hans", "en-US"]
        case .chineseTraditional:
            return ["zh-Hant", "en-US"]
        case .korean:
            return ["ko-KR", "en-US"]
        case .japanese:
            return ["ja-JP", "en-US"]
        case .english:
            return ["en-US"]
        }
    }

    /// Mã ngôn ngữ BCP-47 dùng cho Apple Translation framework (iOS 18+)
    var appleLocaleIdentifier: String? {
        switch self {
        case .auto: return nil
        case .chineseSimplified: return "zh-Hans"
        case .chineseTraditional: return "zh-Hant"
        case .korean: return "ko"
        case .japanese: return "ja"
        case .english: return "en"
        }
    }

    /// Mã ngôn ngữ dùng cho Google Translate GTX fallback
    var googleLanguageCode: String {
        switch self {
        case .auto: return "auto"
        case .chineseSimplified: return "zh-CN"
        case .chineseTraditional: return "zh-TW"
        case .korean: return "ko"
        case .japanese: return "ja"
        case .english: return "en"
        }
    }

    /// Có ưu tiên gom cột dọc từ phải sang trái (Manga) hay không
    var prefersVerticalLayout: Bool {
        self == .japanese || self == .chineseTraditional
    }
}

enum TranslationEngineMode: String, CaseIterable, Codable, Identifiable {
    case appleOfflineFirst = "apple_offline_first"
    case appleOfflineStrict = "apple_offline_strict"
    case googleOnline = "google_online"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleOfflineFirst:
            return "Offline Apple (Tự dự phòng Google khi thiếu gói)"
        case .appleOfflineStrict:
            return "Chỉ Offline 100% (Không dùng mạng)"
        case .googleOnline:
            return "Google Dịch Nhanh (Online)"
        }
    }

    var shortLabel: String {
        switch self {
        case .appleOfflineFirst: return "Offline+"
        case .appleOfflineStrict: return "Offline 100%"
        case .googleOnline: return "Google"
        }
    }
}
