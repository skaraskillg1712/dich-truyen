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

// MARK: - Bộ điều phối OCR + Dịch Offline (Apple Translation) + Dự phòng (Google GTX)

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
    private var isConsumingAppleSession: Bool = false
    private var isWaitingForAppleSessionWake: Bool = false
    private var textCache: [String: String] = [:]
    private var imageBubblesCache: [String: [TranslatedBubble]] = [:]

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

    // MARK: - Dịch danh sách câu thoại (Ưu tiên cache -> Apple Offline -> Google GTX)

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
            let key = "\(resolvedAppleSource)|\(t)"
            if let hit = textCache[key] {
                results[i] = hit
            } else {
                uncachedIndices.append(i)
                uncachedTexts.append(t)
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
            fetchedTranslations = try await enqueueAppleBatch(
                texts: uncachedTexts,
                sourceCode: resolvedAppleSource
            )
            engineLabel = "Apple Offline"

        case .appleOfflineFirst:
            if isAppleTranslationSupportedOnDevice {
                do {
                    fetchedTranslations = try await enqueueAppleBatch(
                        texts: uncachedTexts,
                        sourceCode: resolvedAppleSource
                    )
                    engineLabel = "Apple Offline"
                } catch {
                    // Dự phòng mượt qua Google Dịch nếu người dùng chưa tải gói ngôn ngữ Offline
                    lastStatusBanner = "Chưa sẵn sàng gói Offline (\(resolvedAppleSource)→vi), đang tự dùng Google Dịch. Vào Cài đặt để tải gói Offline."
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

    // MARK: - Nhận diện ngôn ngữ Offline bằng Unicode + NaturalLanguage

    private func resolveAppleSourceCode(for texts: [String], preference: ComicSourceLanguage) -> String {
        if let explicit = preference.appleLocaleIdentifier {
            return explicit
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
            case .korean: return "ko"
            case .japanese: return "ja"
            case .traditionalChinese: return "zh-Hant"
            case .simplifiedChinese: return "zh-Hans"
            case .english: return "en"
            default: break
            }
        }

        if hanCount > latinCount && hanCount > 0 {
            return "zh-Hans"
        }
        return "en"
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
            kickNextAppleJobIfNeeded()
        }
        await refreshOfflinePackStatuses()
    }

    private func enqueueAppleBatch(texts: [String], sourceCode: String) async throws -> [String] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String], Error>) in
            let promise = BatchTranslationPromise(cont)
            appleQueue.append(QueuedAppleJob(sourceCode: sourceCode, payload: .batch(texts: texts, promise: promise)))
            kickNextAppleJobIfNeeded()
        }
    }

    private func kickNextAppleJobIfNeeded() {
        guard !isConsumingAppleSession, !isWaitingForAppleSessionWake, let next = appleQueue.first else { return }
        isWaitingForAppleSessionWake = true
        appleWakeSignal.send(next.sourceCode)

        // Bảo hiểm chống kẹt nếu SwiftUI chưa kịp gắn .translationTask trong 1.8 giây
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard let self = self else { return }
            if self.isWaitingForAppleSessionWake && !self.isConsumingAppleSession {
                self.isWaitingForAppleSessionWake = false
                if !self.appleQueue.isEmpty {
                    self.kickNextAppleJobIfNeeded()
                }
            }
        }
    }

    #if canImport(Translation)
    @available(iOS 18.0, *)
    func consumeAppleQueue(session: TranslationSession, configuredSource: String) async {
        isWaitingForAppleSessionWake = false
        guard !isConsumingAppleSession else { return }
        isConsumingAppleSession = true
        defer {
            isConsumingAppleSession = false
            if !appleQueue.isEmpty {
                Task { @MainActor [weak self] in
                    self?.kickNextAppleJobIfNeeded()
                }
            }
        }

        while let idx = appleQueue.firstIndex(where: { $0.sourceCode == configuredSource }) {
            let job = appleQueue.remove(at: idx)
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
                    promise.succeed(responses.map(\.targetText))
                } catch {
                    promise.fail(error)
                }
            }
        }
    }
    #endif

    // MARK: - Google Dịch GTX (Không cần API key, hỗ trợ iOS 16/17 và dự phòng nhanh)

    private func translateViaGoogleGTX(texts: [String], sourceCode: String) async throws -> [String] {
        try await withThrowingTaskGroup(of: (Int, String).self) { group in
            var results = Array(repeating: "", count: texts.count)
            var nextIndex = 0
            let maxConcurrent = 5

            func addNextTask() {
                guard nextIndex < texts.count else { return }
                let idx = nextIndex
                let sourceText = texts[idx]
                nextIndex += 1
                group.addTask {
                    let translated = try await Self.fetchSingleGoogleGTX(text: sourceText, sl: sourceCode)
                    return (idx, translated)
                }
            }

            for _ in 0..<min(maxConcurrent, texts.count) {
                addNextTask()
            }

            for try await (idx, translated) in group {
                results[idx] = translated
                addNextTask()
            }

            return results
        }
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

// MARK: - View ẩn kích hoạt .translationTask của iOS 18+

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
                } else {
                    configuration?.invalidate()
                }
            }
            .translationTask(configuration) { session in
                guard !activeSource.isEmpty else { return }
                await coordinator.consumeAppleQueue(session: session, configuredSource: activeSource)
            }
    }
}
#endif
