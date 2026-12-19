import Foundation
import CoreGraphics

enum BubbleGrouper {

    struct PreTranslationBubble: Sendable {
        var id: String
        var normX: Double
        var normY: Double
        var normW: Double
        var normH: Double
        var combinedText: String
        var backgroundHex: String
        var textHex: String
        var isVertical: Bool
    }

    private struct WorkingBox {
        var rect: CGRect
        var text: String
        var bgHex: String
        var fgHex: String
        var isVertical: Bool
    }

    /// Gom các dòng OCR lẻ trong cùng 1 ô thoại thành 1 câu hoàn chỉnh, mở rộng vừa lòng ô thoại và tách biên chống chồng lấp 100%
    static func groupIntoBubbles(
        lines: [OCRTextLine],
        cgImage: CGImage,
        sourceLanguage: ComicSourceLanguage
    ) -> [PreTranslationBubble] {
        guard !lines.isEmpty else { return [] }

        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        guard imgW > 0, imgH > 0 else { return [] }

        let sampler = ThumbnailColorSampler(cgImage: cgImage)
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
                if shouldMergeLines(
                    lines[i],
                    lines[j],
                    prefersVertical: sourceLanguage.prefersVerticalLayout,
                    sampler: sampler,
                    imageWidth: imgW,
                    imageHeight: imgH
                ) {
                    unite(i, j)
                }
            }
        }

        var clusters: [Int: [OCRTextLine]] = [:]
        for i in 0..<n {
            clusters[find(i), default: []].append(lines[i])
        }

        let orderedClusters = clusters.values.sorted { groupA, groupB in
            let minYA = groupA.map(\.pixelRect.minY).min() ?? 0
            let minYB = groupB.map(\.pixelRect.minY).min() ?? 0
            return minYA < minYB
        }

        var workingBoxes: [WorkingBox] = []
        workingBoxes.reserveCapacity(orderedClusters.count)

        for cluster in orderedClusters {
            let multiCharLines = cluster.filter { $0.text.count >= 2 }
            let verticalVotes = multiCharLines.filter { line in
                if sourceLanguage.prefersVerticalLayout {
                    return line.pixelRect.height > line.pixelRect.width * 1.2
                }
                return line.pixelRect.height > line.pixelRect.width * 1.5
            }.count

            let isVerticalCluster = !multiCharLines.isEmpty && (
                verticalVotes * 2 > multiCharLines.count ||
                (sourceLanguage == .japanese && verticalVotes > 0 && multiCharLines.count == 1)
            )

            let sortedLines: [OCRTextLine]
            if isVerticalCluster {
                // Manga chữ dọc: đọc từ PHẢI sang TRÁI
                sortedLines = cluster.sorted { $0.pixelRect.midX > $1.pixelRect.midX }
            } else {
                // Chữ ngang: đọc từ TRÊN xuống DƯỚI
                sortedLines = cluster.sorted { a, b in
                    if abs(a.pixelRect.midY - b.pixelRect.midY) < min(a.pixelRect.height, b.pixelRect.height) * 0.48 {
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

            let expanded = sampler.expandAndSampleBubble(
                rawRect: unionRect,
                imageWidth: imgW,
                imageHeight: imgH
            )

            workingBoxes.append(
                WorkingBox(
                    rect: expanded.rect,
                    text: joinedText,
                    bgHex: expanded.bgHex,
                    fgHex: expanded.fgHex,
                    isVertical: isVerticalCluster
                )
            )
        }

        // Bước hậu kiểm QUAN TRỌNG:
        // 1. Gộp các khung bị đè lên nhau nhiều trong cùng 1 bong bóng thoại
        // 2. Cắt biên tách rời 100% các khung kề nhau để KHÔNG BAO GIỜ có 2 khung chồng lên nhau làm mất chữ!
        let cleanBoxes = resolveOverlapsAndClamp(
            boxes: workingBoxes,
            sampler: sampler,
            imageWidth: imgW,
            imageHeight: imgH
        )

        return cleanBoxes.enumerated().map { idx, box in
            PreTranslationBubble(
                id: "b_\(idx)",
                normX: Double(max(0, min(1, box.rect.minX / imgW))),
                normY: Double(max(0, min(1, box.rect.minY / imgH))),
                normW: Double(max(0.015, min(1, box.rect.width / imgW))),
                normH: Double(max(0.012, min(1, box.rect.height / imgH))),
                combinedText: box.text,
                backgroundHex: box.bgHex,
                textHex: box.fgHex,
                isVertical: box.isVertical
            )
        }
    }

    private static func shouldMergeLines(
        _ a: OCRTextLine,
        _ b: OCRTextLine,
        prefersVertical: Bool,
        sampler: ThumbnailColorSampler,
        imageWidth: CGFloat,
        imageHeight: CGFloat
    ) -> Bool {
        let ra = a.pixelRect
        let rb = b.pixelRect

        // Dòng ngắn 1-2 ký tự (như "!", "?", "啊", "뭐?") không bị coi là xung đột hướng dọc/ngang
        let aClearlyVert = a.text.count >= 3 && (prefersVertical ? ra.height > ra.width * 1.25 : ra.height > ra.width * 1.6)
        let bClearlyVert = b.text.count >= 3 && (prefersVertical ? rb.height > rb.width * 1.25 : rb.height > rb.width * 1.6)

        // Nếu cả 2 cột dọc (Manga Nhật)
        if aClearlyVert && bClearlyVert {
            let widthRatio = min(ra.width, rb.width) / max(ra.width, rb.width)
            guard widthRatio > 0.38 else { return false }

            let horizGap = max(0, max(ra.minX, rb.minX) - min(ra.maxX, rb.maxX))
            let maxColW = max(ra.width, rb.width)
            guard horizGap <= maxColW * 1.55 else { return false }

            let overlapY = min(ra.maxY, rb.maxY) - max(ra.minY, rb.minY)
            let minH = min(ra.height, rb.height)
            let centerDistY = abs(ra.midY - rb.midY)
            guard overlapY > minH * 0.20 || centerDistY < max(ra.height, rb.height) * 0.58 else { return false }

            return !sampler.hasDarkBorderBetween(ra, rb, imageWidth: imageWidth, imageHeight: imageHeight)
        }

        if aClearlyVert != bClearlyVert {
            return false
        }

        // Chữ ngang (Manhwa Hàn / Manhua Trung / Comic Anh)
        let heightRatio = min(ra.height, rb.height) / max(ra.height, rb.height)
        guard heightRatio > 0.38 else { return false }

        let vertGap = max(0, max(ra.minY, rb.minY) - min(ra.maxY, rb.maxY))
        let maxLineH = max(ra.height, rb.height)

        // Kiểm tra có vách viền đen của bong bóng thoại ngăn giữa 2 dòng hay không
        let separatedByBorder = sampler.hasDarkBorderBetween(ra, rb, imageWidth: imageWidth, imageHeight: imageHeight)
        if separatedByBorder && vertGap > maxLineH * 0.25 {
            return false
        }

        // Trong cùng lòng trắng ô thoại, Manhwa/Webtoon thường giãn dòng tới 1.7 lần chiều cao chữ
        let allowedGap = separatedByBorder ? (maxLineH * 0.25) : (maxLineH * 1.75)
        guard vertGap <= allowedGap else { return false }

        let overlapX = min(ra.maxX, rb.maxX) - max(ra.minX, rb.minX)
        let minW = min(ra.width, rb.width)
        let centerDistX = abs(ra.midX - rb.midX)

        return overlapX > minW * 0.18 || centerDistX < max(ra.width, rb.width) * 0.60
    }

    /// Gộp các khung trùng nhau trong cùng 1 ô thoại và cắt biên tách rời 100% các ô kề nhau
    private static func resolveOverlapsAndClamp(
        boxes: [WorkingBox],
        sampler: ThumbnailColorSampler,
        imageWidth: CGFloat,
        imageHeight: CGFloat
    ) -> [WorkingBox] {
        guard boxes.count > 1 else { return boxes }
        var list = boxes

        // Pha 1: Nếu 2 khung đè lên nhau >= 18% diện tích khung nhỏ hơn và không có viền đen chia cắt -> Gộp làm 1 khung duy nhất!
        var mergedAny = true
        var pass = 0
        while mergedAny && pass < 6 {
            mergedAny = false
            pass += 1
            outer: for i in 0..<list.count {
                for j in (i + 1)..<list.count {
                    let inter = list[i].rect.intersection(list[j].rect)
                    guard !inter.isNull, inter.width > 0, inter.height > 0 else { continue }
                    let interArea = inter.width * inter.height
                    let minArea = max(1, min(list[i].rect.width * list[i].rect.height, list[j].rect.width * list[j].rect.height))

                    let noBorder = !sampler.hasDarkBorderBetween(
                        list[i].rect,
                        list[j].rect,
                        imageWidth: imageWidth,
                        imageHeight: imageHeight
                    )

                    if (interArea / minArea >= 0.18 && noBorder) || (interArea / minArea >= 0.48) {
                        let firstIsUpperOrRight: Bool
                        if list[i].isVertical && list[j].isVertical {
                            firstIsUpperOrRight = list[i].rect.midX >= list[j].rect.midX
                        } else {
                            firstIsUpperOrRight = list[i].rect.midY <= list[j].rect.midY
                        }
                        let parts = firstIsUpperOrRight
                            ? [list[i].text, list[j].text]
                            : [list[j].text, list[i].text]

                        list[i].rect = list[i].rect.union(list[j].rect)
                        list[i].text = joinClusterLines(parts)
                        list.remove(at: j)
                        mergedAny = true
                        break outer
                    }
                }
            }
        }

        // Pha 2: Tách biên tuyệt đối — nếu 2 ô thoại riêng biệt còn chạm/chồng mép nhau, chia đôi ranh giới cách nhau 3px
        let gap: CGFloat = 1.5
        for i in 0..<list.count {
            for j in (i + 1)..<list.count {
                let a = list[i].rect
                let b = list[j].rect
                let inter = a.intersection(b)
                guard !inter.isNull, inter.width > 0, inter.height > 0 else { continue }

                // Ưu tiên tách theo trục có khoảng cách tâm rõ hơn (thường là trên - dưới)
                let dy = abs(a.midY - b.midY)
                let dx = abs(a.midX - b.midX)

                if dy >= dx * 0.45 {
                    let midY = (max(a.minY, b.minY) + min(a.maxY, b.maxY)) * 0.5
                    if a.midY <= b.midY {
                        let newMaxA = max(a.minY + 12, midY - gap)
                        let newMinB = min(b.maxY - 12, midY + gap)
                        list[i].rect.size.height = max(12, newMaxA - a.minY)
                        let oldMaxB = b.maxY
                        list[j].rect.origin.y = newMinB
                        list[j].rect.size.height = max(12, oldMaxB - newMinB)
                    } else {
                        let newMaxB = max(b.minY + 12, midY - gap)
                        let newMinA = min(a.maxY - 12, midY + gap)
                        list[j].rect.size.height = max(12, newMaxB - b.minY)
                        let oldMaxA = a.maxY
                        list[i].rect.origin.y = newMinA
                        list[i].rect.size.height = max(12, oldMaxA - newMinA)
                    }
                } else {
                    let midX = (max(a.minX, b.minX) + min(a.maxX, b.maxX)) * 0.5
                    if a.midX <= b.midX {
                        let newMaxA = max(a.minX + 14, midX - gap)
                        let newMinB = min(b.maxX - 14, midX + gap)
                        list[i].rect.size.width = max(14, newMaxA - a.minX)
                        let oldMaxB = b.maxX
                        list[j].rect.origin.x = newMinB
                        list[j].rect.size.width = max(14, oldMaxB - newMinB)
                    } else {
                        let newMaxB = max(b.minX + 14, midX - gap)
                        let newMinA = min(a.maxX - 14, midX + gap)
                        list[j].rect.size.width = max(14, newMaxB - b.minX)
                        let oldMaxA = a.maxX
                        list[i].rect.origin.x = newMinA
                        list[i].rect.size.width = max(14, oldMaxA - newMinA)
                    }
                }
            }
        }

        return list.sorted { $0.rect.minY < $1.rect.minY }
    }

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
        (0x3040...0x30FF).contains(v) || (0x3400...0x9FFF).contains(v)
    }
}

// MARK: - Lấy mẫu màu nền, mở rộng lòng trắng ô thoại & phát hiện đường viền đen ngăn cách 2 bong bóng

private struct ThumbnailColorSampler {
    private let width: Int
    private let height: Int
    private let pixels: [UInt8]

    init(cgImage: CGImage) {
        let srcW = max(cgImage.width, 1)
        let srcH = max(cgImage.height, 1)
        let targetW = min(280, srcW)
        let scale = Double(targetW) / Double(srcW)
        let targetH = min(max(Int(Double(srcH) * scale), 1), 2800)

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

    /// Bắn tia kiểm tra khoảng hở giữa 2 dòng chữ xem có đường viền đen của bong bóng thoại chắn ngang không
    func hasDarkBorderBetween(
        _ a: CGRect,
        _ b: CGRect,
        imageWidth: CGFloat,
        imageHeight: CGFloat
    ) -> Bool {
        guard width > 0, height > 0, imageWidth > 0, imageHeight > 0 else { return false }

        // Chỉ kiểm tra khi có khoảng hở thực sự giữa 2 dòng
        let upper = a.midY <= b.midY ? a : b
        let lower = a.midY <= b.midY ? b : a
        let gapTop = upper.maxY
        let gapBot = lower.minY

        if gapBot > gapTop + 2 {
            let xLeft = max(upper.minX, lower.minX)
            let xRight = min(upper.maxX, lower.maxX)
            let sampleMidX = xRight > xLeft ? (xLeft + xRight) * 0.5 : (upper.midX + lower.midX) * 0.5

            let tx1 = clampX((sampleMidX - 8) / imageWidth)
            let tx2 = clampX(sampleMidX / imageWidth)
            let tx3 = clampX((sampleMidX + 8) / imageWidth)
            let tyStart = clampY((gapTop + 1) / imageHeight)
            let tyEnd = clampY((gapBot - 1) / imageHeight)

            if tyEnd >= tyStart {
                for ty in tyStart...tyEnd {
                    let l1 = readPixel(x: tx1, y: ty).lum
                    let l2 = readPixel(x: tx2, y: ty).lum
                    let l3 = readPixel(x: tx3, y: ty).lum
                    // Nếu cả 3 tia song song cùng chạm vạch mực tối (< 0.42) nằm ngang qua khe hở -> có đường viền chia cắt 2 ô thoại!
                    if l1 < 0.42 && l2 < 0.42 && l3 < 0.42 {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Lấy màu nền và mở rộng vừa phải vào khoảng trắng có sẵn bên trong ô thoại (dừng trước viền đen)
    func expandAndSampleBubble(
        rawRect: CGRect,
        imageWidth: CGFloat,
        imageHeight: CGFloat
    ) -> (rect: CGRect, bgHex: String, fgHex: String) {
        let basePad: CGFloat = 3.0
        var padded = CGRect(
            x: max(0, rawRect.minX - basePad),
            y: max(0, rawRect.minY - basePad),
            width: min(imageWidth - max(0, rawRect.minX - basePad), rawRect.width + basePad * 2),
            height: min(imageHeight - max(0, rawRect.minY - basePad), rawRect.height + basePad * 2)
        )

        guard width > 0, height > 0, imageWidth > 0, imageHeight > 0 else {
            return (padded, "#FFFFFF", "#111111")
        }

        let minX = clampX(padded.minX / imageWidth)
        let maxX = clampX(padded.maxX / imageWidth)
        let minY = clampY(padded.minY / imageHeight)
        let maxY = clampY(padded.maxY / imageHeight)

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

        samples.sort { $0.lum < $1.lum }
        let pickIdx = min(samples.count - 1, Int(Double(samples.count) * 0.68))
        let picked = samples.isEmpty ? (r: 255, g: 255, b: 255, lum: 1.0) : samples[pickIdx]

        // Nếu là bong bóng nền sáng, thăm dò mở rộng cả 4 HƯỚNG (trái, phải, TRÊN, DƯỚI) vào khoảng trắng lòng bong bóng (dừng trước viền đen)
        // Giúp câu gốc 1 dòng ngắn khi dịch sang Tiếng Việt 2-3 dòng có trọn vẹn diện tích thật của ô thoại!
        if picked.lum >= 0.72 {
            let scaleX = imageWidth / CGFloat(width)
            let scaleY = imageHeight / CGFloat(height)
            let midTY = (minY + maxY) / 2
            let midTX = (minX + maxX) / 2

            let maxStepX = min(16, max(3, Int(Double(maxX - minX) * 0.36)))
            let maxStepY = min(18, max(3, Int(Double(maxY - minY) * 0.85)))

            var growLeftPx = 0
            for d in 1...maxStepX {
                if minX - d >= 0 && readPixel(x: minX - d, y: midTY).lum > 0.72 {
                    growLeftPx = d
                } else {
                    break
                }
            }

            var growRightPx = 0
            for d in 1...maxStepX {
                if maxX + d < width && readPixel(x: maxX + d, y: midTY).lum > 0.72 {
                    growRightPx = d
                } else {
                    break
                }
            }

            var growTopPx = 0
            for d in 1...maxStepY {
                if minY - d >= 0 && readPixel(x: midTX, y: minY - d).lum > 0.72 {
                    growTopPx = d
                } else {
                    break
                }
            }

            var growBotPx = 0
            for d in 1...maxStepY {
                if maxY + d < height && readPixel(x: midTX, y: maxY + d).lum > 0.72 {
                    growBotPx = d
                } else {
                    break
                }
            }

            let extraLeft = max(0, CGFloat(growLeftPx - 1) * scaleX)
            let extraRight = max(0, CGFloat(growRightPx - 1) * scaleX)
            let extraTop = max(0, CGFloat(growTopPx - 1) * scaleY)
            let extraBot = max(0, CGFloat(growBotPx - 1) * scaleY)

            let newX = max(0, padded.minX - extraLeft)
            let newMaxX = min(imageWidth, padded.maxX + extraRight)
            let newY = max(0, padded.minY - extraTop)
            let newMaxY = min(imageHeight, padded.maxY + extraBot)

            padded.origin.x = newX
            padded.size.width = max(18, newMaxX - newX)
            padded.origin.y = newY
            padded.size.height = max(16, newMaxY - newY)
        }

        if picked.lum >= 0.72 {
            return (padded, "#FFFFFF", "#111111")
        } else if picked.lum <= 0.34 {
            let r = max(14, min(70, picked.r))
            let g = max(14, min(75, picked.g))
            let b = max(18, min(90, picked.b))
            return (padded, String(format: "#%02X%02X%02X", r, g, b), "#FFFFFF")
        } else {
            let fg = picked.lum > 0.52 ? "#111111" : "#FFFFFF"
            return (padded, String(format: "#%02X%02X%02X", picked.r, picked.g, picked.b), fg)
        }
    }

    private func clampX(_ norm: CGFloat) -> Int {
        max(0, min(width - 1, Int(norm * CGFloat(width))))
    }

    private func clampY(_ norm: CGFloat) -> Int {
        max(0, min(height - 1, Int(norm * CGFloat(height))))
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
