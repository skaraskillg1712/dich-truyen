import Foundation
import CoreGraphics

/// Một dòng chữ đơn lẻ do Apple Vision quét được (tọa độ pixel trên ảnh gốc, gốc tọa độ trên-trái)
struct OCRTextLine: Equatable, Sendable {
    let text: String
    let confidence: Float
    let pixelRect: CGRect

    var isLikelyVertical: Bool {
        pixelRect.height > pixelRect.width * 1.35 && text.count >= 2
    }
}

/// Một ô bong bóng thoại sau khi gom các dòng gần nhau và dịch sang Tiếng Việt
struct TranslatedBubble: Codable, Identifiable, Equatable, Sendable {
    let id: String
    /// Tọa độ chuẩn hóa [0...1] theo góc trên-trái của tấm ảnh gốc
    let normX: Double
    let normY: Double
    let normW: Double
    let normH: Double
    let originalText: String
    var translatedText: String
    let backgroundHex: String
    let textHex: String
    let isVerticalOrigin: Bool
}

/// Gói kết quả trả về cho JavaScript vẽ đè lên thẻ <img> / <canvas> / khung ảnh trên trang web
struct WebImageTranslationPayload: Codable, Equatable, Sendable {
    let requestId: String
    let imageKey: String
    let bubbles: [TranslatedBubble]
    let engineUsed: String
    let errorMessage: String?
    var coveredStartY: Double? = nil
    var coveredEndY: Double? = nil
    var appendBubbles: Bool = false
}
