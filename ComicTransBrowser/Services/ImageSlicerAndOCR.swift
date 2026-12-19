import Foundation
import UIKit
import Vision
import CoreGraphics

enum ImageSlicerAndOCR {

    struct SliceRange {
        let yOffset: Int
        let height: Int
    }

    /// Chuẩn hóa hướng xoay EXIF (nếu có) về CGImage góc trên-trái chuẩn
    static func normalizedCGImage(from image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage {
            return cg
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let size = CGSize(
            width: image.size.width * image.scale,
            height: image.size.height * image.scale
        )
        guard size.width >= 32, size.height >= 32 else { return image.cgImage }
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return rendered.cgImage
    }

    /// Tính danh sách các lát cắt dọc chồng mép (~14% chiều rộng) cho các ảnh truyện dải dài (800x10000px...)
    static func computeSlices(imageWidth: Int, imageHeight: Int) -> [SliceRange] {
        guard imageWidth > 0, imageHeight > 0 else { return [] }
        if Double(imageHeight) <= Double(imageWidth) * 1.85 {
            return [SliceRange(yOffset: 0, height: imageHeight)]
        }

        let targetSliceH = min(max(Int(Double(imageWidth) * 1.5), 960), 1850)
        let overlap = min(max(Int(Double(imageWidth) * 0.14), 95), 220)
        let step = max(targetSliceH - overlap, 450)

        var slices: [SliceRange] = []
        var y = 0
        while y < imageHeight {
            let remaining = imageHeight - y
            if remaining <= targetSliceH {
                // Nếu lát cuối quá ngắn, lùi điểm bắt đầu lên một chút để giữ tỷ lệ khung hình chuẩn cho OCR
                let adjustedY = max(0, imageHeight - targetSliceH)
                if let last = slices.last, last.yOffset == adjustedY {
                    break
                }
                slices.append(SliceRange(yOffset: adjustedY, height: imageHeight - adjustedY))
                break
            } else {
                slices.append(SliceRange(yOffset: y, height: targetSliceH))
                y += step
            }
        }
        return slices
    }

    /// Chạy Apple Vision OCR hoàn toàn Offline trên ảnh (tự cắt lát nếu là ảnh cuộn dài)
    static func recognizeLines(
        in cgImage: CGImage,
        sourceLanguage: ComicSourceLanguage
    ) async throws -> [OCRTextLine] {
        try await Task.detached(priority: .userInitiated) {
            let width = cgImage.width
            let height = cgImage.height
            guard width >= 48, height >= 48 else { return [] }

            let slices = computeSlices(imageWidth: width, imageHeight: height)
            var rawLines: [OCRTextLine] = []

            for slice in slices {
                let cropRect = CGRect(x: 0, y: slice.yOffset, width: width, height: slice.height)
                guard let sliceCG = cgImage.cropping(to: cropRect) else { continue }
                guard sliceContainsContrastEdges(sliceCG) else { continue }

                let sliceLines = try recognizeSingleSlice(
                    sliceCG: sliceCG,
                    fullWidth: width,
                    sliceYOffset: slice.yOffset,
                    sliceHeight: slice.height,
                    sourceLanguage: sourceLanguage
                )
                rawLines.append(contentsOf: sliceLines)
            }

            return deduplicateSeamLines(rawLines)
        }.value
    }

    private static func recognizeSingleSlice(
        sliceCG: CGImage,
        fullWidth: Int,
        sliceYOffset: Int,
        sliceHeight: Int,
        sourceLanguage: ComicSourceLanguage
    ) throws -> [OCRTextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.008

        if let langs = sourceLanguage.visionRecognitionLanguages {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = langs
        } else {
            request.automaticallyDetectsLanguage = true
        }

        let handler = VNImageRequestHandler(cgImage: sliceCG, options: [:])
        try handler.perform([request])

        guard let observations = request.results else { return [] }
        var lines: [OCRTextLine] = []
        lines.reserveCapacity(observations.count)

        for obs in observations {
            guard let candidate = obs.topCandidates(1).first else { continue }
            guard candidate.confidence >= 0.25 else { continue }

            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard containsMeaningfulScript(trimmed) else { continue }

            let box = obs.boundingBox
            let px = box.origin.x * CGFloat(fullWidth)
            // Vision dùng hệ tọa độ gốc Dưới-Trái -> chuyển sang Trên-Trái của toàn bộ ảnh
            let pyInSlice = (1.0 - box.origin.y - box.height) * CGFloat(sliceHeight)
            let py = CGFloat(sliceYOffset) + pyInSlice
            let pw = box.width * CGFloat(fullWidth)
            let ph = box.height * CGFloat(sliceHeight)

            guard pw >= 8, ph >= 8 else { continue }

            lines.append(
                OCRTextLine(
                    text: trimmed,
                    confidence: candidate.confidence,
                    pixelRect: CGRect(x: px, y: py, width: pw, height: ph)
                )
            )
        }
        return lines
    }

    /// Bỏ qua nhiễu chỉ toàn dấu câu / ký tự rác, giữ lại mọi câu có chữ cái Latin, Hán, Hàn, Nhật
    private static func containsMeaningfulScript(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            if CharacterSet.letters.contains(scalar) {
                return true
            }
            let v = scalar.value
            // CJK Unified Ideographs, Hiragana, Katakana, Hangul Syllables
            if (0x3040...0x30FF).contains(v) ||
               (0x3400...0x9FFF).contains(v) ||
               (0xAC00...0xD7AF).contains(v) {
                return true
            }
        }
        return false
    }

    /// Khử trùng lặp các dòng chữ nằm ở phần chồng mép (overlap) giữa 2 lát cắt liền kề
    private static func deduplicateSeamLines(_ lines: [OCRTextLine]) -> [OCRTextLine] {
        guard lines.count > 1 else { return lines }

        // Ưu tiên giữ dòng dài hơn và độ tin cậy cao hơn (không bị cắt cụt ở mép lát cắt)
        let sorted = lines.sorted { a, b in
            let scoreA = Float(a.text.count) * (0.5 + a.confidence)
            let scoreB = Float(b.text.count) * (0.5 + b.confidence)
            return scoreA > scoreB
        }

        var kept: [OCRTextLine] = []
        kept.reserveCapacity(sorted.count)

        for candidate in sorted {
            let isDuplicate = kept.contains { existing in
                rectsSubstantiallyOverlap(candidate.pixelRect, existing.pixelRect)
            }
            if !isDuplicate {
                kept.append(candidate)
            }
        }

        return kept.sorted { $0.pixelRect.minY < $1.pixelRect.minY }
    }

    /// Quét siêu nhanh (~0.3ms) trên thumbnail 48x64 để bỏ qua ngay các đoạn trắng/đen trống chuyển cảnh của Webtoon
    private static func sliceContainsContrastEdges(_ sliceCG: CGImage) -> Bool {
        let tw = 48
        let th = 64
        var gray = [UInt8](repeating: 0, count: tw * th)
        guard let ctx = CGContext(
            data: &gray,
            width: tw,
            height: th,
            bitsPerComponent: 8,
            bytesPerRow: tw,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return true
        }
        ctx.interpolationQuality = .low
        ctx.draw(sliceCG, in: CGRect(x: 0, y: 0, width: tw, height: th))

        var transitions = 0
        for y in 2..<(th - 2) {
            let rowOffset = y * tw
            var prev = Int(gray[rowOffset + 2])
            for x in 3..<(tw - 2) {
                let cur = Int(gray[rowOffset + x])
                if abs(cur - prev) > 48 {
                    transitions += 1
                    if transitions >= 12 { return true }
                }
                prev = cur
            }
        }
        return false
    }

    private static func rectsSubstantiallyOverlap(_ a: CGRect, _ b: CGRect) -> Bool {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }

        let minW = min(a.width, b.width)
        let minH = min(a.height, b.height)
        guard minW > 0, minH > 0 else { return false }

        let overlapX = inter.width / minW
        let overlapY = inter.height / minH
        return overlapX > 0.55 && overlapY > 0.55
    }
}
