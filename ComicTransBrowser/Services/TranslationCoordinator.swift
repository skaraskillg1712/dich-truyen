import Foundation
import SwiftUI
import Combine
import UIKit
import NaturalLanguage

#if canImport(Translation)
import Translation
#endif

// MARK: - Promise an toàn tránh rò rỉ hoặc resume 2 lần

@MainActor
final class BatchTranslationPromise {
    private var continuation: CheckedContinuation<[String], Error>?

    init(_ continuation: CheckedContinuation<[String], Error>) {
        self.continuation = continuation
    }

    func succeed(_ values: [String]) {
        continuation?.resume(returning: values)
        continuation = nil
    }

    func fail(_ error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    deinit {
        continuation?.resume(throwing: CancellationError())
    }
}

@MainActor
final class PreparePackPromise {
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func succeed() {
        continuation?.resume(returning: ())
        continuation = nil
    }

    func fail(_ error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    deinit {
        continuation?.resume(throwing: CancellationError())
    }
}

enum OfflinePackStatus: Equatable {
    case unknown
    case installed
    case needsDownload
    case unsupportedOnOS

    var label: String {
        switch self {
        case .unknown: return "Đang kiểm tra..."
        case .installed: return "Đã tải Offline"
        case .needsDownload: return "Chưa tải (Bấm tải)"
        case .unsupportedOnOS: return "Cần iOS 18+"
        }
    }
}

// MARK: - Bộ điều phối OCR + Dịch Offline bền vững (Apple Translation) + Dự phòng gộp lô (Google GTX)

@MainActor
final class TranslationCoordinator: ObservableObject {

    struct QueuedAppleJob {
        enum Payload {
            case batch(texts: [String], promise: BatchTranslationPromise)
            case prepare(promise: PreparePackPromise)
        }
        let sourceCode: String
        let payload: Payload
    }

    @Published var activeJobsCount: Int = 0
    @Published var lastStatusBanner: String? = nil
    @Published var packStatuses: [ComicSourceLanguage: OfflinePackStatus] = [:]

    let appleWakeSignal = PassthroughSubject<String, Never>()

    private var appleQueue: [QueuedAppleJob] = []
    private(set) var hasLiveAppleSession: Bool = false
    private var liveAppleSessionSource: String = ""
    private var isWaitingForAppleSessionWake: Bool = false
    private var sessionJobWaiter: CheckedContinuation<Void, Never>? = nil

    private var textCache: [String: String] = [:]
    private var imageBubblesCache: [String: [TranslatedBubble]] = [:]

    init() {
        Task { [weak self] in
            await self?.refreshOfflinePackStatuses()
        }
    }

    var isAppleTranslationSupportedOnDevice: Bool {
        if #available(iOS 18.0, *) {
            #if canImport(Translation)
            return true
            #else
            return false
            #endif
        }
        return false
    }

    func clearCaches() {
        textCache.removeAll()
        imageBubblesCache.removeAll()
        Task { await ImageFetcher.shared.clearCache() }
    }

    // MARK: - Xử lý trọn gói 1 ảnh truyện (Cắt lát -> OCR Offline -> Gom ô thoại -> Dịch)

    func processComicImage(
        _ image: UIImage,
        imageKey: String,
        sourceLanguage: ComicSourceLanguage,
        engineMode: TranslationEngineMode
    ) async -> (bubbles: [TranslatedBubble], engineName: String, error: String?) {
        let fullCacheKey = "\(imageKey)|\(sourceLanguage.rawValue)|\(engineMode.rawValue)"
        if let cached = imageBubblesCache[fullCacheKey] {
            return (cached, "Bộ nhớ đệm", nil)
        }

        activeJobsCount += 1
        defer { activeJobsCount = max(0, activeJobsCount - 1) }

        guard let cgImage = ImageSlicerAndOCR.normalizedCGImage(from: image) else {
            return ([], "Lỗi ảnh", "Không đọc được dữ liệu điểm ảnh.")
        }

        do {
            let ocrLines = try await ImageSlicerAndOCR.recognizeLines(
                in: cgImage,
                sourceLanguage: sourceLanguage
            )
            guard !ocrLines.isEmpty else {
                imageBubblesCache[fullCacheKey] = []
                return ([], "OCR Offline", nil)
            }

            let preBubbles = BubbleGrouper.groupIntoBubbles(
                lines: ocrLines,
                cgImage: cgImage,
                sourceLanguage: sourceLanguage
            )
            guard !preBubbles.isEmpty else {
                imageBubblesCache[fullCacheKey] = []
                return ([], "OCR Offline", nil)
            }

            let sourceTexts = preBubbles.map(\.combinedText)
            let (translatedTexts, usedEngine) = try await translateBatch(
                texts: sourceTexts,
                sourceLanguage: sourceLanguage,
                engineMode: engineMode
            )

            var finalBubbles: [TranslatedBubble] = []
            finalBubbles.reserveCapacity(preBubbles.count)

            for (idx, pre) in preBubbles.enumerated() {
                let viText = idx < translatedTexts.count ? translatedTexts[idx] : pre.combinedText
                finalBubbles.append(
                    TranslatedBubble(
                        id: pre.id,
                        normX: pre.normX,
                        normY: pre.normY,
                        normW: pre.normW,
                        normH: pre.normH,
                        originalText: pre.combinedText,
                        translatedText: viText,
                        backgroundHex: pre.backgroundHex,
                        textHex: pre.textHex,
                        isVerticalOrigin: pre.isVertical
                    )
                )
            }

            if imageBubblesCache.count > 120 {
                imageBubblesCache.removeAll()
            }
            imageBubblesCache[fullCacheKey] = finalBubbles
            return (finalBubbles, usedEngine, nil)
        } catch {
            let msg = error.localizedDescription
            lastStatusBanner = msg
            return ([], "Lỗi dịch", msg)
        }
    }

    // MARK: - Dịch danh sách câu thoại (Ưu tiên cache -> Phiên Apple Offline giữ nóng -> Google GTX gộp lô)

    func translateBatch(
        texts: [String],
        sourceLanguage: ComicSourceLanguage,
        engineMode: TranslationEngineMode
    ) async throws -> (translations: [String], engineName: String) {
        guard !texts.isEmpty else { return ([], "Offline") }

        let resolvedAppleSource = resolveAppleSourceCode(for: texts, preference: sourceLanguage)

        var results = Array(repeating: "", count: texts.count)
        var uncachedIndices: [Int] = []
        var uncachedTexts: [String] = []

        for (i, t) in texts.enumerated() {
            let clean = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !Self.needsActualTranslation(clean) {
                // Nếu ô thoại chỉ là ký hiệu, số hoặc âm thanh ngắn ("!?", "12", "...") thì giữ nguyên luôn, khỏi tốn lượt dịch hay văng lỗi!
                results[i] = t
                continue
            }
            let key = "\(resolvedAppleSource)|\(clean)"
            if let hit = textCache[key] {
                results[i] = hit
            } else {
                uncachedIndices.append(i)
                uncachedTexts.append(clean)
            }
        }

        if uncachedTexts.isEmpty {
            return (results, "Cache Offline")
        }

        var fetchedTranslations: [String] = []
        var engineLabel = "Apple Offline"

        switch engineMode {
        case .googleOnline:
            fetchedTranslations = try await translateViaGoogleGTX(
                texts: uncachedTexts,
                sourceCode: sourceLanguage == .auto ? "auto" : sourceLanguage.googleLanguageCode
            )
            engineLabel = "Google Dịch"

        case .appleOfflineStrict:
            guard isAppleTranslationSupportedOnDevice else {
                throw NSError(
                    domain: "ComicTrans",
                    code: 18,
                    userInfo: [NSLocalizedDescriptionKey: "Chế độ Offline 100% của Apple yêu cầu iOS 18 trở lên. Hãy đổi sang chế độ Google Dịch trong Cài đặt."]
                )
            }
            fetchedTranslations = try await enqueueAppleBatchWithRetry(
                texts: uncachedTexts,
                sourceCode: resolvedAppleSource
            )
            engineLabel = "Apple Offline"

        case .appleOfflineFirst:
            if isAppleTranslationSupportedOnDevice {
                do {
                    fetchedTranslations = try await enqueueAppleBatchWithRetry(
                        texts: uncachedTexts,
                        sourceCode: resolvedAppleSource
                    )
                    engineLabel = "Apple Offline"
                } catch {
                    // Dự phòng mượt qua Google Dịch gộp lô nếu máy chưa tải gói ngôn ngữ Offline đó
                    lastStatusBanner = "Gói Offline (\(resolvedAppleSource)→vi) chưa tải trong Cài đặt, đang tự dùng Google Dịch dự phòng."
                    fetchedTranslations = try await translateViaGoogleGTX(
                        texts: uncachedTexts,
                        sourceCode: sourceLanguage == .auto ? "auto" : sourceLanguage.googleLanguageCode
                    )
                    engineLabel = "Google Dự phòng"
                }
            } else {
                fetchedTranslations = try await translateViaGoogleGTX(
                    texts: uncachedTexts,
                    sourceCode: sourceLanguage == .auto ? "auto" : sourceLanguage.googleLanguageCode
                )
                engineLabel = "Google Dịch (iOS <18)"
            }
        }

        if textCache.count > 2500 {
            textCache.removeAll()
        }

        for (offset, originalIndex) in uncachedIndices.enumerated() {
            let translated = offset < fetchedTranslations.count
                ? fetchedTranslations[offset]
                : uncachedTexts[offset]
            results[originalIndex] = translated
            textCache["\(resolvedAppleSource)|\(uncachedTexts[offset])"] = translated
        }

        return (results, engineLabel)
    }

    private static func needsActualTranslation(_ text: String) -> Bool {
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

    // MARK: - Nhận diện ngôn ngữ thông minh (Ưu tiên khớp gói Offline đã tải sẵn trong máy!)

    private func resolveAppleSourceCode(for texts: [String], preference: ComicSourceLanguage) -> String {
        if let explicit = preference.appleLocaleIdentifier {
            return preferInstalledChineseVariant(explicit)
        }

        let joined = texts.joined(separator: " ")
        var hangulCount = 0
        var kanaCount = 0
        var hanCount = 0
        var latinCount = 0

        for scalar in joined.unicodeScalars {
            let v = scalar.value
            if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                hangulCount += 1
            } else if (0x3040...0x30FF).contains(v) {
                kanaCount += 1
            } else if (0x3400...0x9FFF).contains(v) {
                hanCount += 1
            } else if (0x0041...0x007A).contains(v) || (0x00C0...0x024F).contains(v) {
                latinCount += 1
            }
        }

        if hangulCount >= 1 && hangulCount >= kanaCount {
            return "ko"
        }
        if kanaCount >= 1 {
            return "ja"
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(joined)
        if let dominant = recognizer.dominantLanguage {
            switch dominant {
            case .korean:
                return "ko"
            case .japanese:
                return "ja"
            case .traditionalChinese:
                return preferInstalledChineseVariant("zh-Hant")
            case .simplifiedChinese:
                return preferInstalledChineseVariant("zh-Hans")
            case .english:
                return "en"
            default:
                break
            }
        }

        if hanCount > latinCount && hanCount > 0 {
            return preferInstalledChineseVariant("zh-Hans")
        }
        return "en"
    }

    /// Nếu máy người dùng chỉ tải gói Trung Giản Thể mà câu thoại ngắn bị đoán nhầm là Phồn Thể (hoặc ngược lại) -> tự khớp sang gói ĐÃ TẢI OFFLINE!
    private func preferInstalledChineseVariant(_ candidate: String) -> String {
        if candidate == "zh-Hant" {
            if packStatuses[.chineseTraditional] != .installed && packStatuses[.chineseSimplified] == .installed {
                return "zh-Hans"
            }
        } else if candidate == "zh-Hans" {
            if packStatuses[.chineseSimplified] != .installed && packStatuses[.chineseTraditional] == .installed {
                return "zh-Hant"
            }
        }
        return candidate
    }

    // MARK: - Quản lý gói ngôn ngữ Offline iOS 18+

    func refreshOfflinePackStatuses() async {
        let targets: [ComicSourceLanguage] = [
            .chineseSimplified, .chineseTraditional, .korean, .japanese, .english
        ]

        guard #available(iOS 18.0, *) else {
            for lang in targets { packStatuses[lang] = .unsupportedOnOS }
            return
        }

        #if canImport(Translation)
        let availability = LanguageAvailability()
        let viLang = Locale.Language(identifier: "vi")

        for lang in targets {
            guard let code = lang.appleLocaleIdentifier else { continue }
            let srcLang = Locale.Language(identifier: code)
            let status = await availability.status(from: srcLang, to: viLang)
            switch status {
            case .installed:
                packStatuses[lang] = .installed
            case .supported:
                packStatuses[lang] = .needsDownload
            case .unsupported:
                packStatuses[lang] = .unsupportedOnOS
            @unknown default:
                packStatuses[lang] = .needsDownload
            }
        }
        #else
        for lang in targets { packStatuses[lang] = .unsupportedOnOS }
        #endif
    }

    func promptDownloadOfflinePack(for language: ComicSourceLanguage) async throws {
        guard let code = language.appleLocaleIdentifier else { return }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let promise = PreparePackPromise(cont)
            appleQueue.append(QueuedAppleJob(sourceCode: code, payload: .prepare(promise: promise)))
            notifyOrWakeAppleWorker()
        }
        await refreshOfflinePackStatuses()
    }

    private func enqueueAppleBatchWithRetry(texts: [String], sourceCode: String) async throws -> [String] {
        do {
            return try await enqueueAppleBatchOnce(texts: texts, sourceCode: sourceCode)
        } catch {
            // Nếu gói ngôn ngữ đã cài sẵn trên máy mà bị hụt nhịp chuyển phiên iOS -> tự thử lại ngay sau 0.2s!
            let matchingLang = ComicSourceLanguage.allCases.first { $0.appleLocaleIdentifier == sourceCode }
            if let lang = matchingLang, packStatuses[lang] == .installed {
                try? await Task.sleep(nanoseconds: 220_000_000)
                return try await enqueueAppleBatchOnce(texts: texts, sourceCode: sourceCode)
            }
            throw error
        }
    }

    private func enqueueAppleBatchOnce(texts: [String], sourceCode: String) async throws -> [String] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String], Error>) in
            let promise = BatchTranslationPromise(cont)
            appleQueue.append(QueuedAppleJob(sourceCode: sourceCode, payload: .batch(texts: texts, promise: promise)))
            notifyOrWakeAppleWorker()
        }
    }

    private func notifyOrWakeAppleWorker() {
        guard let next = appleQueue.first else { return }

        if hasLiveAppleSession {
            if liveAppleSessionSource == next.sourceCode {
                // Đã có sẵn phiên Neural Engine đang mở đúng ngôn ngữ -> đánh thức xử lý ngay lập tức (không đóng/mở lại phiên!)
                sessionJobWaiter?.resume()
                sessionJobWaiter = nil
                return
            } else {
                // Nếu không còn việc nào thuộc ngôn ngữ hiện tại thì đánh thức vòng lặp cũ thoát ra để đổi sang ngôn ngữ mới
                if !appleQueue.contains(where: { $0.sourceCode == liveAppleSessionSource }) {
                    sessionJobWaiter?.resume()
                    sessionJobWaiter = nil
                }
                return
            }
        }

        guard !isWaitingForAppleSessionWake else { return }
        isWaitingForAppleSessionWake = true
        appleWakeSignal.send(next.sourceCode)

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard let self = self else { return }
            if self.isWaitingForAppleSessionWake && !self.hasLiveAppleSession {
                self.isWaitingForAppleSessionWake = false
                if !self.appleQueue.isEmpty {
                    self.notifyOrWakeAppleWorker()
                }
            }
        }
    }

    #if canImport(Translation)
    @available(iOS 18.0, *)
    func runPersistentAppleSessionLoop(session: TranslationSession, configuredSource: String) async {
        isWaitingForAppleSessionWake = false
        sessionJobWaiter?.resume()
        sessionJobWaiter = nil

        hasLiveAppleSession = true
        liveAppleSessionSource = configuredSource

        defer {
            sessionJobWaiter?.resume()
            sessionJobWaiter = nil
            if liveAppleSessionSource == configuredSource {
                hasLiveAppleSession = false
                liveAppleSessionSource = ""
            }
            if !appleQueue.isEmpty {
                Task { @MainActor [weak self] in
                    self?.notifyOrWakeAppleWorker()
                }
            }
        }

        while !Task.isCancelled {
            while let idx = appleQueue.firstIndex(where: { $0.sourceCode == configuredSource }) {
                let job = appleQueue.remove(at: idx)
                await executeSingleAppleJob(job, on: session)
            }

            if let other = appleQueue.first, other.sourceCode != configuredSource {
                break
            }

            await withTaskCancellationHandler {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    self.sessionJobWaiter?.resume()
                    self.sessionJobWaiter = cont
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.sessionJobWaiter?.resume()
                    self?.sessionJobWaiter = nil
                }
            }

            if Task.isCancelled { break }
            if appleQueue.firstIndex(where: { $0.sourceCode == configuredSource }) == nil,
               !appleQueue.isEmpty {
                break
            }
        }
    }

    @available(iOS 18.0, *)
    private func executeSingleAppleJob(_ job: QueuedAppleJob, on session: TranslationSession) async {
        switch job.payload {
        case .prepare(let promise):
            do {
                try await session.prepareTranslation()
                promise.succeed()
            } catch {
                promise.fail(error)
            }

        case .batch(let texts, let promise):
            do {
                let requests = texts.enumerated().map { offset, str in
                    TranslationSession.Request(sourceText: str, clientIdentifier: "\(offset)")
                }
                let responses = try await session.translations(from: requests)
                var ordered = texts
                for (pos, resp) in responses.enumerated() {
                    if let idStr = resp.clientIdentifier, let idx = Int(idStr), idx >= 0 && idx < ordered.count {
                        ordered[idx] = resp.targetText
                    } else if pos < ordered.count {
                        ordered[pos] = resp.targetText
                    }
                }
                promise.succeed(ordered)
            } catch {
                // Cô lập lỗi từng ô thoại: Nếu cả trang bị văng lỗi chỉ vì 1 ô chứa ký tự lạ/ngoại ngữ khác, dịch lẻ từng ô để cứu toàn bộ trang!
                if texts.count > 1 {
                    var perBubble = texts
                    var anySucceeded = false
                    for (i, single) in texts.enumerated() {
                        if let resp = try? await session.translate(single) {
                            perBubble[i] = resp.targetText
                            anySucceeded = true
                        }
                    }
                    if anySucceeded {
                        promise.succeed(perBubble)
                        return
                    }
                }
                promise.fail(error)
            }
        }
    }
    #endif

    // MARK: - Google Dịch GTX gộp lô + Tự thử lại + Cô lập lỗi từng câu (Không bao giờ chết cả trang vì 1 câu!)

    private func translateViaGoogleGTX(texts: [String], sourceCode: String) async throws -> [String] {
        guard !texts.isEmpty else { return [] }

        // Làm phẳng ký tự xuống dòng bên trong từng ô để ghép nhiều ô thành 1 request duy nhất (tránh bị Google chặn 429 khi cuộn nhanh!)
        let sanitized = texts.map {
            $0.replacingOccurrences(of: "\r", with: " ")
              .replacingOccurrences(of: "\n", with: " ")
              .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var chunks: [[Int]] = []
        var currentChunk: [Int] = []
        var currentLen = 0

        for (idx, line) in sanitized.enumerated() {
            if !currentChunk.isEmpty && (currentLen + line.count > 850 || currentChunk.count >= 14) {
                chunks.append(currentChunk)
                currentChunk = [idx]
                currentLen = line.count
            } else {
                currentChunk.append(idx)
                currentLen += line.count + 1
            }
        }
        if !currentChunk.isEmpty {
            chunks.append(currentChunk)
        }

        var finalOutputs = texts
        var totalSucceeded = 0
        var lastError: Error? = nil

        for chunkIndices in chunks {
            let joinedQuery = chunkIndices.map { sanitized[$0] }.joined(separator: "\n")
            do {
                let translatedBlock = try await Self.fetchGoogleGTXWithRetry(text: joinedQuery, sl: sourceCode)
                let splitLines = translatedBlock.components(separatedBy: "\n")
                if splitLines.count == chunkIndices.count {
                    for (offset, origIdx) in chunkIndices.enumerated() {
                        let piece = splitLines[offset].trimmingCharacters(in: .whitespacesAndNewlines)
                        finalOutputs[origIdx] = piece.isEmpty ? texts[origIdx] : piece
                    }
                    totalSucceeded += chunkIndices.count
                    continue
                }
            } catch {
                lastError = error
            }

            // Dự phòng dịch từng ô nếu Google gộp dòng hoặc nghẽn cục bộ
            for origIdx in chunkIndices {
                do {
                    let singleOut = try await Self.fetchGoogleGTXWithRetry(text: sanitized[origIdx], sl: sourceCode)
                    finalOutputs[origIdx] = singleOut
                    totalSucceeded += 1
                } catch {
                    lastError = error
                    finalOutputs[origIdx] = texts[origIdx]
                }
            }
        }

        if totalSucceeded == 0, let err = lastError {
            throw err
        }
        return finalOutputs
    }

    nonisolated private static func fetchGoogleGTXWithRetry(text: String, sl: String) async throws -> String {
        var lastErr: Error = URLError(.cannotConnectToHost)
        let delays: [UInt64] = [0, 380_000_000, 900_000_000]

        for (attempt, delayNs) in delays.enumerated() {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            do {
                return try await fetchSingleGoogleGTX(text: text, sl: sl)
            } catch {
                lastErr = error
            }
        }
        throw lastErr
    }

    nonisolated private static func fetchSingleGoogleGTX(text: String, sl: String) async throws -> String {
        var comps = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        comps.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: sl),
            URLQueryItem(name: "tl", value: "vi"),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        guard let url = comps.url else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }

        guard let root = try JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = root.first as? [Any] else {
            throw URLError(.cannotParseResponse)
        }

        var output = ""
        for item in sentences {
            if let seg = item as? [Any], let piece = seg.first as? String {
                output += piece
            }
        }
        return output.isEmpty ? text : output
    }
}

// MARK: - View ẩn giữ phiên .translationTask luôn mở và sẵn sàng trên iOS 18+

#if canImport(Translation)
@available(iOS 18.0, *)
struct AppleTranslationHostView: View {
    @ObservedObject var coordinator: TranslationCoordinator
    @State private var configuration: TranslationSession.Configuration? = nil
    @State private var activeSource: String = ""

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onReceive(coordinator.appleWakeSignal) { requestedSource in
                if configuration == nil || activeSource != requestedSource {
                    activeSource = requestedSource
                    configuration = TranslationSession.Configuration(
                        source: Locale.Language(identifier: requestedSource),
                        target: Locale.Language(identifier: "vi")
                    )
                } else if !coordinator.hasLiveAppleSession {
                    configuration?.invalidate()
                }
            }
            .translationTask(configuration) { session in
                guard !activeSource.isEmpty else { return }
                await coordinator.runPersistentAppleSessionLoop(session: session, configuredSource: activeSource)
            }
    }
}
#endif
