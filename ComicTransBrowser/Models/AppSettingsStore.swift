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

/// 2 Chế độ Tự Cày & Lưu rõ ràng cho 2 kiểu web truyện khác nhau
enum AutoPilotCrawlMode: String, CaseIterable, Codable, Identifiable {
    /// Chế độ 1: Web truyện tải sẵn trên 1 trang dài (kéo từ trên xuống dưới), dịch xong 100% rồi Lưu, KHÔNG sang trang khác
    case scrollSinglePage = "scroll_single"
    /// Chế độ 2: Web truyện chia từng trang / từng ảnh phải bấm mới sang trang kế tiếp
    case turnPages = "turn_pages"

    var id: String { rawValue }

    var shortBadge: String {
        switch self {
        case .scrollSinglePage: return "CĐ1: Kéo dọc"
        case .turnPages: return "CĐ2: Lật trang"
        }
    }

    var title: String {
        switch self {
        case .scrollSinglePage:
            return "Chế độ 1: Truyện tải sẵn (Kéo từ trên xuống)"
        case .turnPages:
            return "Chế độ 2: Truyện từng trang (Tự bấm sang trang)"
        }
    }

    var subtitle: String {
        switch self {
        case .scrollSinglePage:
            return "Tự kéo xuống dịch hết 100% ảnh của trang này rồi Lưu (Không nhảy sang trang khác)"
        case .turnPages:
            return "Dịch xong 100% trang hiện tại → Lưu → Tự bấm sang ảnh/trang mới để dịch tiếp"
        }
    }

    var iconName: String {
        switch self {
        case .scrollSinglePage: return "arrow.down.square.fill"
        case .turnPages: return "arrow.forward.square.fill"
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

    /// Bật / Tắt Dịch toàn bộ chữ HTML trên trang web (menu, tiêu đề, mô tả truyện, nút bấm...) sang Tiếng Việt
    @AppStorage("ct_translate_web_text") var translateWebTextEnabled: Bool = true {
        didSet { objectWillChange.send() }
    }

    /// Nút Bật / Tắt Tự động lưu chương ngay khi dịch xong
    @AppStorage("ct_auto_save_chapter") var autoSaveTranslatedChapter: Bool = false {
        didSet { objectWillChange.send() }
    }

    /// Chế độ Tự Cày & Lưu (Mặc định là Chế độ 1: Kéo dọc trên 1 trang, không tự nhảy trang!)
    @AppStorage("ct_autopilot_mode") var autoPilotModeRaw: String = AutoPilotCrawlMode.scrollSinglePage.rawValue {
        didSet { objectWillChange.send() }
    }

    /// Giới hạn số trang ảnh tối đa gom trong 1 lần bấm Tự Cày & Lưu (Chế độ 2)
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

    var autoPilotMode: AutoPilotCrawlMode {
        get { AutoPilotCrawlMode(rawValue: autoPilotModeRaw) ?? .scrollSinglePage }
        set { autoPilotModeRaw = newValue.rawValue }
    }
}
