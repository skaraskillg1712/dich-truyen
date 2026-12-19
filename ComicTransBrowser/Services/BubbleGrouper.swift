import Foundation
import CoreGraphics

enum BubbleGrouper {

    struct PreTranslationBubble: Sendable {
        let id: String
        let normX: Double
        let normY: Double
        let normW: Double
        let normH: Double
        let combinedText: String
        let backgroundHex: String
        let textHex: String
        let isVertical: Bool
    }

    /// Gom các dòng OCR lẻ tẻ trong cùng 1 ô thoại thành 1 câu hoàn chỉnh và lấy màu nền ô thoại
    static func groupIntoBubbles(
        lines: [OCRTextLine],
        cgImage: CGImage,
        sourceLanguage: ComicSourceLanguage
    ) -> [PreTranslationBubble] {
        guard !lines.isEmpty else { return [] }

        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        guard imgW > 0, imgH > 0 else { return [] }

        let n = lines.count
        var parent = Array(0..<n)

        func find(_ x: Int) -> Int {
            var r = x
            while parent[r] != r { r = parent[r] }
            var c = x
            while c != r {
                let nxt = parent[c]
                parent[c] = r
                c = nxt
            }
            return r
        }

        func unite(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb { parent[ra] = rb }
        }

        for i in 0..<n {
            for j in (i + 1)..<n {
                if shouldMergeLines(lines[i], lines[j], prefersVertical: sourceLanguage.prefersVerticalLayout) {
                    unite(i, j)
                }
            }
        }

        var clusters: [Int: [OCRTextLine]] = [:]
        for i in 0..<n {
            clusters[find(i), default: []].append(lines[i])
        }

        let sampler = ThumbnailColorSampler(cgImage: cgImage)
        var results: [PreTranslationBubble] = []
        results.reserveCapacity(clusters.count)

        // Sắp xếp các bong bóng theo thứ tự đọc từ trên xuống dưới
        let orderedClusters = clusters.values.sorted { groupA, groupB in
            let minYA = groupA.map(\.pixelRect.minY).min() ?? 0
            let minYB = groupB.map(\.pixelRect.minY).min() ?? 0
            return minYA < minYB
        }

        for (idx, cluster) in orderedClusters.enumerated() {
            let verticalVotes = cluster.filter { line in
                if sourceLanguage.prefersVerticalLayout {
                    return line.pixelRect.height > line.pixelRect.width * 1.15
                }
                return line.isLikelyVertical
            }.count
            let isVerticalCluster = verticalVotes * 2 > cluster.count ||
                (sourceLanguage == .japanese && verticalVotes > 0 && cluster.count == 1)

            let sortedLines: [OCRTextLine]
            if isVerticalCluster {
                // Manga chữ dọc: đọc từ PHẢI sang TRÁI
                sortedLines = cluster.sorted { $0.pixelRect.midX > $1.pixelRect.midX }
            } else {
                // Manhwa / Manhua / Comic chữ ngang: đọc từ TRÊN xuống DƯỚI
                sortedLines = cluster.sorted { a, b in
                    if abs(a.pixelRect.midY - b.pixelRect.midY) < min(a.pixelRect.height, b.pixelRect.height) * 0.45 {
                        return a.pixelRect.minX < b.pixelRect.minX
                    }
                    return a.pixelRect.midY < b.pixelRect.midY
                }
            }

            let joinedText = joinClusterLines(sortedLines.map(\.text))
            guard !joinedText.isEmpty else { continue }

            var unionRect = sortedLines[0].pixelRect
            for line in sortedLines.dropFirst() {
                unionRect = unionRect.union(line.pixelRect)
            }

            // Mở rộng nhẹ viền (~12% cỡ dòng) để che kín nét chữ gốc trong ô thoại
            let unitThickness: CGFloat
            if isVerticalCluster {
                unitThickness = sortedLines.map(\.pixelRect.width).reduce(0, +) / CGFloat(sortedLines.count)
            } else {
                unitThickness = sortedLines.map(\.pixelRect.height).reduce(0, +) / CGFloat(sortedLines.count)
            }
            let padX = min(max(unitThickness * 0.16, 3.0), 18.0)
            let padY = min(max(unitThickness * 0.14, 3.0), 16.0)

            let paddedRect = CGRect(
                x: max(0, unionRect.minX - padX),
                y: max(0, unionRect.minY - padY),
                width: min(imgW - max(0, unionRect.minX - padX), unionRect.width + padX * 2),
                height: min(imgH - max(0, unionRect.minY - padY), unionRect.height + padY * 2)
            )

            let palette = sampler.sampleBubbleColors(pixelRect: paddedRect, imageWidth: imgW, imageHeight: imgH)

            results.append(
                PreTranslationBubble(
                    id: "b_\(idx)",
                    normX: Double(paddedRect.minX / imgW),
                    normY: Double(paddedRect.minY / imgH),
                    normW: Double(paddedRect.width / imgW),
                    normH: Double(paddedRect.height / imgH),
                    combinedText: joinedText,
                    backgroundHex: palette.bgHex,
                    textHex: palette.fgHex,
                    isVertical: isVerticalCluster
                )
            )
        }

        return results
    }

    private static func shouldMergeLines(
        _ a: OCRTextLine,
        _ b: OCRTextLine,
        prefersVertical: Bool
    ) -> Bool {
        let ra = a.pixelRect
        let rb = b.pixelRect

        let aVert = prefersVertical ? (ra.height > ra.width * 1.15) : a.isLikelyVertical
        let bVert = prefersVertical ? (rb.height > rb.width * 1.15) : b.isLikelyVertical

        // Nếu cả 2 đều là cột dọc (Manga Nhật)
        if aVert && bVert {
            let widthRatio = min(ra.width, rb.width) / max(ra.width, rb.width)
            guard widthRatio > 0.42 else { return false }

            let horizGap = max(0, max(ra.minX, rb.minX) - min(ra.maxX, rb.maxX))
            let maxColW = max(ra.width, rb.width)
            guard horizGap <= maxColW * 1.15 else { return false }

            let overlapY = min(ra.maxY, rb.maxY) - max(ra.minY, rb.minY)
            let minH = min(ra.height, rb.height)
            let centerDistY = abs(ra.midY - rb.midY)
            return overlapY > minH * 0.25 || centerDistY < max(ra.height, rb.height) * 0.55
        }

        // Nếu 1 dòng dọc 1 dòng ngang khác biệt rõ thì không gom chung
        if aVert != bVert && (ra.height > ra.width * 1.8 || rb.height > rb.width * 1.8) {
            return false
        }

        // Chữ ngang (Manhwa Hàn / Manhua Trung / Comic Anh)
        let heightRatio = min(ra.height, rb.height) / max(ra.height, rb.height)
        guard heightRatio > 0.45 else { return false }

        let vertGap = max(0, max(ra.minY, rb.minY) - min(ra.maxY, rb.maxY))
        let maxLineH = max(ra.height, rb.height)
        guard vertGap <= maxLineH * 0.95 else { return false }

        let overlapX = min(ra.maxX, rb.maxX) - max(ra.minX, rb.minX)
        let minW = min(ra.width, rb.width)
        let centerDistX = abs(ra.midX - rb.midX)

        return overlapX > minW * 0.22 || centerDistX < max(ra.width, rb.width) * 0.55
    }

    /// Nối các dòng trong cùng ô thoại: chữ Hán/Nhật nối liền, chữ Hàn/Anh nối bằng dấu cách
    private static func joinClusterLines(_ parts: [String]) -> String {
        guard var result = parts.first else { return "" }
        for next in parts.dropFirst() {
            if next.isEmpty { continue }
            if result.hasSuffix("-") {
                result.removeLast()
                result += next
            } else if endsWithDenseCJK(result) && startsWithDenseCJK(next) {
                result += next
            } else {
                result += " " + next
            }
        }
        return result
    }

    private static func endsWithDenseCJK(_ s: String) -> Bool {
        guard let scalar = s.unicodeScalars.last else { return false }
        return isChineseOrJapaneseScalar(scalar.value)
    }

    private static func startsWithDenseCJK(_ s: String) -> Bool {
        guard let scalar = s.unicodeScalars.first else { return false }
        return isChineseOrJapaneseScalar(scalar.value)
    }

    private static func isChineseOrJapaneseScalar(_ v: UInt32) -> Bool {
        // Không gồm Hangul (tiếng Hàn vẫn dùng khoảng trắng giữa các từ)
        return (0x3040...0x30FF).contains(v) || (0x3400...0x9FFF).contains(v)
    }
}

// MARK: - Lấy mẫu màu nền an toàn qua Thumbnail RGBA8888 chuẩn hóa

private struct ThumbnailColorSampler {
    private let width: Int
    private let height: Int
    private let pixels: [UInt8]

    init(cgImage: CGImage) {
        let srcW = max(cgImage.width, 1)
        let srcH = max(cgImage.height, 1)
        let targetW = min(240, srcW)
        let scale = Double(targetW) / Double(srcW)
        let targetH = min(max(Int(Double(srcH) * scale), 1), 2400)

        var buf = [UInt8](repeating: 255, count: targetW * targetH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: &buf,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
            self.width = targetW
            self.height = targetH
            self.pixels = buf
        } else {
            self.width = 0
            self.height = 0
            self.pixels = []
        }
    }

    func sampleBubbleColors(
        pixelRect: CGRect,
        imageWidth: CGFloat,
        imageHeight: CGFloat
    ) -> (bgHex: String, fgHex: String) {
        guard width > 0, height > 0, imageWidth > 0, imageHeight > 0 else {
            return ("#FFFFFF", "#111111")
        }

        let minX = max(0, min(width - 1, Int((pixelRect.minX / imageWidth) * CGFloat(width))))
        let maxX = max(0, min(width - 1, Int((pixelRect.maxX / imageWidth) * CGFloat(width))))
        let minY = max(0, min(height - 1, Int((pixelRect.minY / imageHeight) * CGFloat(height))))
        let maxY = max(0, min(height - 1, Int((pixelRect.maxY / imageHeight) * CGFloat(height))))

        var samples: [(r: Int, g: Int, b: Int, lum: Double)] = []
        let steps = 6
        for s in 0...steps {
            let tx = minX + ((maxX - minX) * s) / steps
            let ty = minY + ((maxY - minY) * s) / steps
            samples.append(readPixel(x: tx, y: minY))
            samples.append(readPixel(x: tx, y: maxY))
            samples.append(readPixel(x: minX, y: ty))
            samples.append(readPixel(x: maxX, y: ty))
        }

        guard !samples.isEmpty else { return ("#FFFFFF", "#111111") }
        samples.sort { $0.lum < $1.lum }

        // Lấy phân vị 70% để ưu tiên màu nền bong bóng hơn là nét viền đen chạm mép
        let pickIdx = min(samples.count - 1, Int(Double(samples.count) * 0.68))
        let picked = samples[pickIdx]

        if picked.lum >= 0.72 {
            return ("#FFFFFF", "#111111")
        } else if picked.lum <= 0.34 {
            // Khung hệ thống tối màu (System Window trong Manhwa Hàn) hoặc hộp dẫn truyện nền đen
            let r = max(14, min(70, picked.r))
            let g = max(14, min(75, picked.g))
            let b = max(18, min(90, picked.b))
            return (String(format: "#%02X%02X%02X", r, g, b), "#FFFFFF")
        } else {
            // Nền màu trung tính / giấy ngả vàng
            let fg = picked.lum > 0.52 ? "#111111" : "#FFFFFF"
            return (String(format: "#%02X%02X%02X", picked.r, picked.g, picked.b), fg)
        }
    }

    private func readPixel(x: Int, y: Int) -> (r: Int, g: Int, b: Int, lum: Double) {
        let idx = (y * width + x) * 4
        guard idx + 2 < pixels.count else { return (255, 255, 255, 1.0) }
        let r = Int(pixels[idx])
        let g = Int(pixels[idx + 1])
        let b = Int(pixels[idx + 2])
        let lum = (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) / 255.0
        return (r, g, b, lum)
    }
}
