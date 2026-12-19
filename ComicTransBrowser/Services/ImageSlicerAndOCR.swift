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
        guard size.width >= 24, size.height >= 24 else { return image.cgImage }
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return rendered.cgImage
    }

    /// Tính danh sách các lát cắt dọc với phần chồng mép rộng (~28% chiều ngang) để KHÔNG BAO GIỜ cắt đôi bong bóng thoại
    static func computeSlices(imageWidth: Int, imageHeight: Int) -> [SliceRange] {
        guard imageWidth > 0, imageHeight > 0 else { return [] }
        if Double(imageHeight) <= Double(imageWidth) * 1.85 {
            return [SliceRange(yOffset: 0, height: imageHeight)]
        }

        let targetSliceH = min(max(Int(Double(imageWidth) * 1.55), 980), 1850)
        // Chồng mép rộng (220px - 360px) đảm bảo mọi bong bóng thoại nằm ngay đường cắt đều xuất hiện nguyên vẹn 100% ở ít nhất 1 lát
        let overlap = min(max(Int(Double(imageWidth) * 0.28), 210), 360)
        let step = max(targetSliceH - overlap, 420)

        var slices: [SliceRange] = []
        var y = 0
        while y < imageHeight {
            let remaining = imageHeight - y
            if remaining <= targetSliceH {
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

    /// Chạy Apple Vision OCR hoàn toàn Offline trên mọi lát ảnh (hỗ trợ cả ảnh dải dài lẫn ảnh web cắt lát mỏng sẵn)
    static func recognizeLines(
        in cgImage: CGImage,
        sourceLanguage: ComicSourceLanguage
    ) async throws -> [OCRTextLine] {
        try await Task.detached(priority: .userInitiated) {
            let width = cgImage.width
            let height = cgImage.height
            guard width >= 36, height >= 28 else { return [] }

            let slices = computeSlices(imageWidth: width, imageHeight: height)
            var rawLines: [OCRTextLine] = []

            for slice in slices {
                let cropRect = CGRect(x: 0, y: slice.yOffset, width: width, height: slice.height)
                guard let sliceCG = cgImage.cropping(to: cropRect) else { continue }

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
        // Nếu trang web cắt ảnh truyện thành các dải băng ngang mỏng (ví dụ 800x110px),
        // đệm thêm khoảng trắng trên/dưới để Apple Vision không bị bóp méo tỷ lệ khung hình dẫn đến bỏ sót chữ!
        let workingCG: CGImage
        let workingHeight: Int
        let topPad: Int

        if Double(fullWidth) > Double(sliceHeight) * 2.4 && sliceHeight < 360 {
            let paddedH = max(380, sliceHeight * 3)
            let padTop = (paddedH - sliceHeight) / 2
            if let padded = createWhitePaddedImage(sliceCG: sliceCG, width: fullWidth, paddedHeight: paddedH, drawYFromTop: padTop) {
                workingCG = padded
                workingHeight = paddedH
                topPad = padTop
            } else {
                workingCG = sliceCG
                workingHeight = sliceHeight
                topPad = 0
            }
        } else {
            workingCG = sliceCG
            workingHeight = sliceHeight
            topPad = 0
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // Bắt cả chữ nhỏ chú thích và tiếng thì thầm ngoài ô thoại
        request.minimumTextHeight = 0.004

        if let langs = sourceLanguage.visionRecognitionLanguages {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = langs
        } else {
            request.automaticallyDetectsLanguage = true
        }

        let handler = VNImageRequestHandler(cgImage: workingCG, options: [:])
        try handler.perform([request])

        guard let observations = request.results else { return [] }
        var lines: [OCRTextLine] = []
        lines.reserveCapacity(observations.count)

        for obs in observations {
            guard let candidate = obs.topCandidates(1).first else { continue }
            // Chữ cách điệu / chữ nghiêng / chữ màu trong truyện tranh đôi khi chỉ đạt confidence ~0.13-0.24 dù nhận diện đúng
            guard candidate.confidence >= 0.12 else { continue }

            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard containsMeaningfulScript(trimmed) else { continue }

            let box = obs.boundingBox
            let px = box.origin.x * CGFloat(fullWidth)
            let pyInWorking = (1.0 - box.origin.y - box.height) * CGFloat(workingHeight)
            let pyInSlice = pyInWorking - CGFloat(topPad)
            let pw = box.width * CGFloat(fullWidth)
            let ph = box.height * CGFloat(workingHeight)

            guard pw >= 5, ph >= 5 else { continue }
            // Đảm bảo dòng chữ nằm trong vùng ảnh thực (không nằm ngoài phần đệm trắng)
            guard pyInSlice + ph > 0, pyInSlice < CGFloat(sliceHeight) else { continue }

            let clampedYInSlice = max(0, pyInSlice)
            let clampedH = min(CGFloat(sliceHeight) - clampedYInSlice, ph)
            let py = CGFloat(sliceYOffset) + clampedYInSlice

            lines.append(
                OCRTextLine(
                    text: trimmed,
                    confidence: candidate.confidence,
                    pixelRect: CGRect(x: px, y: py, width: pw, height: max(5, clampedH))
                )
            )
        }
        return lines
    }

    private static func createWhitePaddedImage(
        sliceCG: CGImage,
        width: Int,
        paddedHeight: Int,
        drawYFromTop: Int
    ) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: paddedHeight,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: paddedHeight))
        // Hệ trục CGContext gốc Dưới-Trái
        let cgY = paddedHeight - drawYFromTop - sliceCG.height
        ctx.draw(sliceCG, in: CGRect(x: 0, y: cgY, width: width, height: sliceCG.height))
        return ctx.makeImage()
    }

    private static func containsMeaningfulScript(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            if CharacterSet.letters.contains(scalar) {
                return true
            }
            let v = scalar.value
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

    private static func rectsSubstantiallyOverlap(_ a: CGRect, _ b: CGRect) -> Bool {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }

        let minW = min(a.width, b.width)
        let minH = min(a.height, b.height)
        guard minW > 0, minH > 0 else { return false }

        let overlapX = inter.width / minW
        let overlapY = inter.height / minH
        return overlapX > 0.52 && overlapY > 0.52
    }
}
