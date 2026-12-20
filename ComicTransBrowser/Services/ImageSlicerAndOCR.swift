import Foundation
import UIKit
import Vision
import CoreGraphics

enum ImageSlicerAndOCR {

    struct SliceRange {
        let yOffset: Int
        let height: Int
    }

    /// Chuẩn hóa hướng xoay EXIF & thu gọn chiều ngang tối đa 1180px để chống tràn RAM văng App trên các trang ảnh PNG/WebP siêu nặng
    static func normalizedCGImage(from image: UIImage) -> CGImage? {
        let rawW = image.size.width * image.scale
        let rawH = image.size.height * image.scale
        guard rawW >= 24, rawH >= 24 else { return image.cgImage }

        let maxAllowedWidth: CGFloat = 1180.0
        if image.imageOrientation == .up, rawW <= maxAllowedWidth, let cg = image.cgImage {
            return cg
        }

        let downscale = rawW > maxAllowedWidth ? (maxAllowedWidth / rawW) : 1.0
        let targetSize = CGSize(
            width: max(24, floor(rawW * downscale)),
            height: max(24, floor(rawH * downscale))
        )

        // Không dựng một bitmap khổng lồ cao quá 22.000px trong 1 lần vẽ duy nhất tránh đỉnh RAM
        if targetSize.height > 22000, image.imageOrientation == .up, let cg = image.cgImage {
            return cg
        }

        return autoreleasepool {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = true
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            let rendered = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
            return rendered.cgImage
        }
    }

    /// Tính danh sách các lát cắt dọc gần vuông (~1:1.12) với phần chồng mép rộng 30% để Apple Vision đọc rõ cả chữ nhỏ & không cắt đôi ô thoại
    static func computeSlices(imageWidth: Int, imageHeight: Int) -> [SliceRange] {
        guard imageWidth > 0, imageHeight > 0 else { return [] }
        if Double(imageHeight) <= Double(imageWidth) * 1.24 {
            return [SliceRange(yOffset: 0, height: imageHeight)]
        }

        let targetSliceH = min(max(Int(Double(imageWidth) * 1.12), 760), 1240)
        let overlap = min(max(Int(Double(imageWidth) * 0.30), 220), 380)
        let step = max(targetSliceH - overlap, 380)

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

    /// Nhận diện siêu tốc (~0.15ms) các khúc tranh trống (trắng tinh / đen tuyền / nền trơn không có nét chữ) để bỏ qua ngay, không tốn thời gian quét OCR vô ích!
    static func isNearlyBlankSolidImage(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        return isNearlyBlankSolidCGImage(cg)
    }

    static func isNearlyBlankSolidCGImage(_ cgImage: CGImage) -> Bool {
        let sampleSide = 24
        var pixels = [UInt8](repeating: 0, count: sampleSide * sampleSide)
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: sampleSide,
            height: sampleSide,
            bitsPerComponent: 8,
            bytesPerRow: sampleSide,
            space: graySpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSide, height: sampleSide))

        var minVal: UInt8 = 255
        var maxVal: UInt8 = 0
        for row in 1..<(sampleSide - 1) {
            let rowBase = row * sampleSide
            for col in 1..<(sampleSide - 1) {
                let v = pixels[rowBase + col]
                if v < minVal { minVal = v }
                if v > maxVal { maxVal = v }
                if Int(maxVal) - Int(minVal) > 12 {
                    return false
                }
            }
        }
        return (Int(maxVal) - Int(minVal)) <= 12
    }

    /// Chạy Apple Vision OCR hoàn toàn Offline kèm autoreleasepool giải phóng RAM ngay sau từng lát cắt
    static func recognizeLines(
        in cgImage: CGImage,
        sourceLanguage: ComicSourceLanguage
    ) async throws -> [OCRTextLine] {
        try await Task.detached(priority: .userInitiated) {
            let width = cgImage.width
            let height = cgImage.height
            guard width >= 36, height >= 28 else { return [] }

            // Khúc ảnh trắng trơn / đen trơn không có chữ -> lướt qua tức thì trong 0.15ms!
            if isNearlyBlankSolidCGImage(cgImage) {
                return []
            }

            let slices = computeSlices(imageWidth: width, imageHeight: height)
            var rawLines: [OCRTextLine] = []

            for slice in slices {
                let sliceLines: [OCRTextLine] = try autoreleasepool {
                    let cropRect = CGRect(x: 0, y: slice.yOffset, width: width, height: slice.height)
                    guard let sliceCG = cgImage.cropping(to: cropRect) else { return [] }

                    // Lát cắt trung gian là khoảng trắng chuyển cảnh -> bỏ qua luôn không quét OCR
                    if isNearlyBlankSolidCGImage(sliceCG) {
                        return []
                    }

                    return try recognizeSingleSlice(
                        sliceCG: sliceCG,
                        fullWidth: width,
                        sliceYOffset: slice.yOffset,
                        sliceHeight: slice.height,
                        sourceLanguage: sourceLanguage
                    )
                }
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
        request.minimumTextHeight = 0.003

        if let langs = sourceLanguage.visionRecognitionLanguages {
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = langs
        } else {
            // Khi để Tự động (AUTO), truyền đủ danh sách Trung - Hàn - Nhật - Anh kèm automaticallyDetectsLanguage = true
            // để Apple Vision không bị mặc định thiên vị mỗi chữ Latin trên máy cài giao diện Tiếng Việt!
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "ko-KR", "ja-JP", "en-US"]
            request.automaticallyDetectsLanguage = true
        }

        let handler = VNImageRequestHandler(cgImage: workingCG, options: [:])
        try handler.perform([request])

        guard let observations = request.results else { return [] }
        var lines: [OCRTextLine] = []
        lines.reserveCapacity(observations.count)

        for obs in observations {
            guard let candidate = obs.topCandidates(1).first else { continue }
            guard candidate.confidence >= 0.08 else { continue }

            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard containsMeaningfulScript(trimmed) else { continue }

            let box = obs.boundingBox
            let px = box.origin.x * CGFloat(fullWidth)
            let pyInWorking = (1.0 - box.origin.y - box.height) * CGFloat(workingHeight)
            let pyInSlice = pyInWorking - CGFloat(topPad)
            let pw = box.width * CGFloat(fullWidth)
            let ph = box.height * CGFloat(workingHeight)

            guard pw >= 5, ph >= 5 else { continue }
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
