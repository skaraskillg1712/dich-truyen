import Foundation
import SwiftUI

enum ComicFontStyle: String, CaseIterable, Codable, Identifiable {
    case comicChalk = "chalkboard"
    case condensed = "condensed"
    case systemSF = "sf_pro"
    case serifAncient = "georgia"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .comicChalk: return "Truyện tranh (Chalkboard)"
        case .condensed: return "Chữ hẹp (Nhét câu dài)"
        case .systemSF: return "Mặc định iPhone (SF Pro)"
        case .serifAncient: return "Cổ trang (Georgia)"
        }
    }

    var cssFontFamily: String {
        switch self {
        case .comicChalk:
            return "'Chalkboard SE', 'Arial Rounded MT Bold', -apple-system, sans-serif"
        case .condensed:
            return "'Avenir Next Condensed', -apple-system, sans-serif"
        case .systemSF:
            return "-apple-system, BlinkMacSystemFont, 'SF Pro Text', sans-serif"
        case .serifAncient:
            return "Georgia, 'Times New Roman', serif"
        }
    }
}

@MainActor
final class AppSettingsStore: ObservableObject {
    @AppStorage("ct_source_language") var sourceLanguageRaw: String = ComicSourceLanguage.auto.rawValue {
        didSet { objectWillChange.send() }
    }

    @AppStorage("ct_engine_mode") var engineModeRaw: String = TranslationEngineMode.appleOfflineFirst.rawValue {
        didSet { objectWillChange.send() }
    }

    @AppStorage("ct_font_style") var fontStyleRaw: String = ComicFontStyle.comicChalk.rawValue {
        didSet { objectWillChange.send() }
    }

    @AppStorage("ct_auto_translate_scroll") var autoTranslateOnScroll: Bool = true {
        didSet { objectWillChange.send() }
    }

    /// Nút Bật / Tắt Tự động lưu chương ngay khi dịch xong
    @AppStorage("ct_auto_save_chapter") var autoSaveTranslatedChapter: Bool = false {
        didSet { objectWillChange.send() }
    }

    /// Khi chạy "Tự Cày & Lưu", tự động bấm sang trang ảnh mới / chương tiếp theo (Mặc định BẬT theo nhu cầu rảnh tay)
    @AppStorage("ct_autopilot_next_chapter") var autoPilotNextChapter: Bool = true {
        didSet { objectWillChange.send() }
    }

    /// Giới hạn số trang ảnh tối đa gom trong 1 lần bấm Tự Cày & Lưu để tránh tràn bộ nhớ nếu treo máy quên tắt
    @AppStorage("ct_autopilot_max_pages") var autoPilotMaxPages: Int = 150 {
        didSet { objectWillChange.send() }
    }

    @AppStorage("ct_adblock_enabled") var adBlockEnabled: Bool = true {
        didSet { objectWillChange.send() }
    }

    @AppStorage("ct_font_scale") var fontScale: Double = 0.95 {
        didSet { objectWillChange.send() }
    }

    @AppStorage("ct_max_font_px") var maxFontPx: Double = 15.0 {
        didSet { objectWillChange.send() }
    }

    @AppStorage("ct_home_url") var homeURL: String = "https://m.baozimh.com" {
        didSet { objectWillChange.send() }
    }

    @AppStorage("ct_remember_last_url") var rememberLastURL: Bool = true {
        didSet { objectWillChange.send() }
    }

    @AppStorage("ct_last_visited_url") var lastVisitedURL: String = ""

    var sourceLanguage: ComicSourceLanguage {
        get { ComicSourceLanguage(rawValue: sourceLanguageRaw) ?? .auto }
        set { sourceLanguageRaw = newValue.rawValue }
    }

    var engineMode: TranslationEngineMode {
        get { TranslationEngineMode(rawValue: engineModeRaw) ?? .appleOfflineFirst }
        set { engineModeRaw = newValue.rawValue }
    }

    var fontStyle: ComicFontStyle {
        get { ComicFontStyle(rawValue: fontStyleRaw) ?? .comicChalk }
        set { fontStyleRaw = newValue.rawValue }
    }
}
