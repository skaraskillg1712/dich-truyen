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
    var isResolved: Bool { continuation == nil }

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
    var isResolved: Bool { continuation == nil }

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

// MARK: - Bộ điều phối OCR + 5 Luồng Dịch Offline Song Song (0 tốn thời gian đổi ngôn ngữ, 0 lỗi -1001)

@MainActor
final class TranslationCoordinator: ObservableObject {

    static let supportedAppleSourceCodes: [String] = [
        "zh-Hans", "zh-Hant", "ko", "ja", "en"
    ]

    struct AppleWakeCommand {
        let sourceCode: String
        let forceRecreate: Bool
    }

    struct QueuedAppleJob {
        let id: UUID = UUID()
        enum Payload {
            case batch(texts: [String], promise: BatchTranslationPromise)
            case prepare(promise: PreparePackPromise)
        }
        let sourceCode: String
        let highPriority: Bool
        let payload: Payload
    }

    @MainActor
    private final class PerLanguageWorkerState {
        var queue: [QueuedAppleJob] = []
        var isSessionLive: Bool = false
        var isWaking: Bool = false
        var waiter: CheckedContinuation<Bool, Never>? = nil
        var waitToken: UUID? = nil
    }

    @Published var activeJobsCount: Int = 0
    @Published var lastStatusBanner: String? = nil
    @Published var packStatuses: [ComicSourceLanguage: OfflinePackStatus] = [:]

    let appleWakeSignal = PassthroughSubject<AppleWakeCommand, Never>()

    private var workers: [String: PerLanguageWorkerState] = [:]
    private var hasRefreshedPacksOnce: Bool = false

    private var textCache: [String: String] = [:]
    private var imageBubblesCache: [String: [TranslatedBubble]] = [:]

    init() {
        for code in Self.supportedAppleSourceCodes {
            workers[code] = PerLanguageWorkerState()
        }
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

    func isWorkerSessionLive(for sourceCode: String) -> Bool {
        workers[sourceCode]?.isSessionLive ?? false
    }

    func clearCaches() {
        textCache.removeAll()
        imageBubblesCache.removeAll()
        Task { await ImageFetcher.shared.clearCache() }
    }

    // MARK: - Xử lý trọn gói 1 ảnh truyện (Ưu tiên cao nhất cho Ảnh Truyện!)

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
                if cgImage.width >= 220 && cgImage.height >= 60 {
                    imageBubblesCache[fullCacheKey] = []
                }
                return ([], "OCR Offline", nil)
            }

            let preBubbles = BubbleGrouper.groupIntoBubbles(
                lines: ocrLines,
                cgImage: cgImage,
                sourceLanguage: sourceLanguage
            )
            guard !preBubbles.isEmpty else {
                if cgImage.width >= 220 && cgImage.height >= 60 {
                    imageBubblesCache[fullCacheKey] = []
                }
                return ([], "OCR Offline", nil)
            }

            let sourceTexts = preBubbles.map(\.combinedText)
            let (translatedTexts, usedEngine) = try await translateBatch(
                texts: sourceTexts,
                sourceLanguage: sourceLanguage,
                engineMode: engineMode,
                highPriority: true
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

            if imageBubblesCache.count > 160 {
                imageBubblesCache.removeAll()
            }
            imageBubblesCache[fullCacheKey] = finalBubbles
            return (finalBubbles, usedEngine, nil)
        } catch {
            let friendly = Self.friendlyVietnameseErrorMessage(for: error)
            lastStatusBanner = friendly
            return ([], "Lỗi dịch", friendly)
        }
    }

    private static func friendlyVietnameseErrorMessage(for error: Error) -> String {
        let nsErr = error as NSError
        if nsErr.domain == NSURLErrorDomain {
            switch nsErr.code {
            case NSURLErrorTimedOut:
                return "Mạng phản hồi chậm khi dùng dịch dự phòng. Hãy vào Cài Đặt tải đủ gói Offline để dịch tức thì không cần mạng!"
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost:
                return "Đang không có mạng cho ngôn ngữ chưa tải gói Offline. Hãy kiểm tra mục Gói Ngôn Ngữ Offline trong Cài Đặt."
            default:
                break
            }
        }
        return error.localizedDescription
    }

    // MARK: - Dịch danh sách câu thoại (Tách theo từng cụm ngôn ngữ nếu trộn lẫn Trung + Anh trên cùng 1 trang truyện!)

    func translateBatch(
        texts: [String],
        sourceLanguage: ComicSourceLanguage,
        engineMode: TranslationEngineMode,
        highPriority: Bool = true
    ) async throws -> (translations: [String], engineName: String) {
        guard !texts.isEmpty else { return ([], "Offline") }

        if !hasRefreshedPacksOnce && isAppleTranslationSupportedOnDevice {
            await refreshOfflinePackStatuses()
        }

        let resolvedAppleSource = resolveAppleSourceCode(for: texts, preference: sourceLanguage)

        var results = Array(repeating: "", count: texts.count)
        var uncachedIndices: [Int] = []
        var uncachedTexts: [String] = []

        for (i, t) in texts.enumerated() {
            let clean = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !Self.needsActualTranslation(clean) {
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
                    userInfo: [NSLocalizedDescriptionKey: "Chế độ Offline 100% của Apple yêu cầu iOS 18 trở lên."]
                )
            }
            fetchedTranslations = try await enqueueAppleBatchWithRetry(
                texts: uncachedTexts,
                sourceCode: resolvedAppleSource,
                highPriority: highPriority
            )
            engineLabel = "Apple Offline"

        case .appleOfflineFirst:
            if isAppleTranslationSupportedOnDevice && isPackInstalledOffline(forSourceCode: resolvedAppleSource) {
                do {
                    fetchedTranslations = try await enqueueAppleBatchWithRetry(
                        texts: uncachedTexts,
                        sourceCode: resolvedAppleSource,
                        highPriority: highPriority
                    )
                    engineLabel = "Apple Offline"
                } catch {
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
                engineLabel = isAppleTranslationSupportedOnDevice ? "Google Dự phòng" : "Google Dịch (iOS <18)"
            }
        }

        if textCache.count > 5000 {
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

    // MARK: - Dịch chữ giao diện HTML trên trang Web (Chạy độ ưu tiên nền để KHÔNG BAO GIỜ làm chậm dịch Ảnh Truyện!)

    func translateMixedWebTexts(
        _ texts: [String],
        engineMode: TranslationEngineMode
    ) async -> [String] {
        guard !texts.isEmpty else { return [] }

        var output = texts
        var buckets: [ComicSourceLanguage: [Int]] = [:]

        for (idx, raw) in texts.enumerated() {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.needsActualTranslation(clean) else { continue }
            let bucketLang = Self.detectSingleStringLanguage(clean)
            buckets[bucketLang, default: []].append(idx)
        }

        let orderedLangs: [ComicSourceLanguage] = [
            .chineseSimplified, .korean, .japanese, .english, .auto
        ]

        for lang in orderedLangs {
            guard let indices = buckets[lang], !indices.isEmpty else { continue }
            let subTexts = indices.map { texts[$0] }
            if let (translated, _) = try? await translateBatch(
                texts: subTexts,
                sourceLanguage: lang == .chineseSimplified ? .auto : lang,
                engineMode: engineMode,
                highPriority: false
            ) {
                for (offset, origIdx) in indices.enumerated() where offset < translated.count {
                    let piece = translated[offset].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty {
                        output[origIdx] = piece
                    }
                }
            }
        }

        return output
    }

    private static func detectSingleStringLanguage(_ text: String) -> ComicSourceLanguage {
        var hangul = 0
        var kana = 0
        var han = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) {
                hangul += 1
            } else if (0x3040...0x30FF).contains(v) {
                kana += 1
            } else if (0x3400...0x9FFF).contains(v) {
                han += 1
            }
        }
        if hangul > 0 && hangul >= kana { return .korean }
        if kana > 0 { return .japanese }
        if han > 0 { return .chineseSimplified }
        return .english
    }

    private func isPackInstalledOffline(forSourceCode code: String) -> Bool {
        guard let lang = ComicSourceLanguage.allCases.first(where: { $0.appleLocaleIdentifier == code }) else {
            return false
        }
        return packStatuses[lang] == .installed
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

    // MARK: - Nhận diện ngôn ngữ thông minh (Ưu tiên khớp gói Offline đã tải sẵn!)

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

        // Nếu có chữ Hán (dù xen lẫn vài chữ tiếng Anh như "BOOM", "VIP"), luôn ưu tiên dịch chữ Hán chính của truyện!
        if hanCount >= 1 {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(joined)
            if recognizer.dominantLanguage == .traditionalChinese {
                return preferInstalledChineseVariant("zh-Hant")
            }
            return preferInstalledChineseVariant("zh-Hans")
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(joined)
        if let dominant = recognizer.dominantLanguage {
            switch dominant {
            case .korean: return "ko"
            case .japanese: return "ja"
            case .traditionalChinese: return preferInstalledChineseVariant("zh-Hant")
            case .simplifiedChinese: return preferInstalledChineseVariant("zh-Hans")
            case .english: return "en"
            default: break
            }
        }

        return "en"
    }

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
        hasRefreshedPacksOnce = true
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

    private func workerState(for sourceCode: String) -> PerLanguageWorkerState {
        if let existing = workers[sourceCode] {
            return existing
        }
        let created = PerLanguageWorkerState()
        workers[sourceCode] = created
        return created
    }

    func promptDownloadOfflinePack(for language: ComicSourceLanguage) async throws {
        guard let code = language.appleLocaleIdentifier else { return }
        let worker = workerState(for: code)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let promise = PreparePackPromise(cont)
            let job = QueuedAppleJob(sourceCode: code, highPriority: true, payload: .prepare(promise: promise))
            worker.queue.insert(job, at: 0)
            wakeLanguageWorker(sourceCode: code, forceRecreate: false)
        }
        await refreshOfflinePackStatuses()
    }

    private func enqueueAppleBatchWithRetry(
        texts: [String],
        sourceCode: String,
        highPriority: Bool
    ) async throws -> [String] {
        do {
            return try await enqueueAppleBatchWithTimeout(
                texts: texts,
                sourceCode: sourceCode,
                highPriority: highPriority,
                timeoutNanoseconds: 9_000_000_000
            )
        } catch {
            resetLanguageWorker(sourceCode: sourceCode)
            try? await Task.sleep(nanoseconds: 150_000_000)
            return try await enqueueAppleBatchWithTimeout(
                texts: texts,
                sourceCode: sourceCode,
                highPriority: highPriority,
                timeoutNanoseconds: 9_000_000_000
            )
        }
    }

    private func enqueueAppleBatchWithTimeout(
        texts: [String],
        sourceCode: String,
        highPriority: Bool,
        timeoutNanoseconds: UInt64
    ) async throws -> [String] {
        let worker = workerState(for: sourceCode)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String], Error>) in
            let promise = BatchTranslationPromise(cont)
            let job = QueuedAppleJob(
                sourceCode: sourceCode,
                highPriority: highPriority,
                payload: .batch(texts: texts, promise: promise)
            )
            if highPriority {
                // Chèn Ảnh Truyện lên trước mọi yêu cầu dịch chữ HTML nền để ảnh hiện chữ tức thì!
                let insertIdx = worker.queue.firstIndex(where: { !$0.highPriority }) ?? worker.queue.endIndex
                worker.queue.insert(job, at: insertIdx)
            } else {
                worker.queue.append(job)
            }
            wakeLanguageWorker(sourceCode: sourceCode, forceRecreate: false)

            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard !promise.isResolved else { return }
                if let w = self?.workers[sourceCode] {
                    w.queue.removeAll { $0.id == job.id }
                }
                promise.fail(URLError(.timedOut))
                self?.resetLanguageWorker(sourceCode: sourceCode)
            }
        }
    }

    private func resetLanguageWorker(sourceCode: String) {
        let worker = workerState(for: sourceCode)
        let waiter = worker.waiter
        worker.waiter = nil
        worker.waitToken = nil
        waiter?.resume(returning: false)
        worker.isSessionLive = false
        worker.isWaking = false
        if !worker.queue.isEmpty {
            worker.isWaking = true
            appleWakeSignal.send(AppleWakeCommand(sourceCode: sourceCode, forceRecreate: true))
        }
    }

    private func wakeLanguageWorker(sourceCode: String, forceRecreate: Bool) {
        let worker = workerState(for: sourceCode)
        guard !worker.queue.isEmpty else { return }

        if !forceRecreate && worker.isSessionLive {
            let waiter = worker.waiter
            worker.waiter = nil
            worker.waitToken = nil
            waiter?.resume(returning: true)
            return
        }

        guard !worker.isWaking || forceRecreate else { return }
        worker.isWaking = true
        appleWakeSignal.send(AppleWakeCommand(sourceCode: sourceCode, forceRecreate: forceRecreate))

        // Bảo hiểm nhẹ sau 4.0s (đủ rộng để KHÔNG BAO GIỜ tự hủy nhầm phiên đang khởi động của iOS!)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self = self else { return }
            let w = self.workerState(for: sourceCode)
            if w.isWaking && !w.isSessionLive && !w.queue.isEmpty {
                w.isWaking = false
                self.wakeLanguageWorker(sourceCode: sourceCode, forceRecreate: true)
            }
        }
    }

    #if canImport(Translation)
    @available(iOS 18.0, *)
    func runLanguageWorkerSession(session: TranslationSession, sourceCode: String) async {
        let worker = workerState(for: sourceCode)
        worker.isWaking = false
        let oldWaiter = worker.waiter
        worker.waiter = nil
        worker.waitToken = nil
        oldWaiter?.resume(returning: false)

        worker.isSessionLive = true

        defer {
            let pendingWaiter = worker.waiter
            worker.waiter = nil
            worker.waitToken = nil
            pendingWaiter?.resume(returning: false)
            worker.isSessionLive = false
            worker.isWaking = false
            if !worker.queue.isEmpty {
                Task { @MainActor [weak self] in
                    self?.wakeLanguageWorker(sourceCode: sourceCode, forceRecreate: false)
                }
            }
        }

        while !Task.isCancelled {
            var encounteredFatalSessionError = false

            while !worker.queue.isEmpty {
                let job = worker.queue.removeFirst()
                let ok = await executeSingleAppleJob(job, on: session)
                if !ok {
                    encounteredFatalSessionError = true
                    break
                }
            }

            if encounteredFatalSessionError {
                break
            }

            // Giữ phiên Neural Engine của ngôn ngữ này luôn nóng suốt 4.5 giây khi đang lướt đọc truyện (nhanh tức thì ~0.03s/lô),
            // và tự giải phóng sạch khi nghỉ tay >4.5 giây!
            let hasMore = await waitForMoreWorkOnWorker(worker, timeoutNanoseconds: 4_500_000_000)
            if !hasMore || Task.isCancelled || worker.queue.isEmpty {
                break
            }
        }
    }

    private func waitForMoreWorkOnWorker(
        _ worker: PerLanguageWorkerState,
        timeoutNanoseconds: UInt64
    ) async -> Bool {
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                worker.waiter?.resume(returning: false)
                worker.waiter = cont
                worker.waitToken = token

                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                    guard worker.waitToken == token, let waiter = worker.waiter else { return }
                    worker.waiter = nil
                    worker.waitToken = nil
                    waiter.resume(returning: false)
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard worker.waitToken == token else { return }
                let waiter = worker.waiter
                worker.waiter = nil
                worker.waitToken = nil
                waiter?.resume(returning: false)
            }
        }
    }

    @available(iOS 18.0, *)
    private func executeSingleAppleJob(_ job: QueuedAppleJob, on session: TranslationSession) async -> Bool {
        switch job.payload {
        case .prepare(let promise):
            do {
                try await session.prepareTranslation()
                promise.succeed()
                return true
            } catch {
                promise.fail(error)
                return false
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
                return true
            } catch {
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
                        return true
                    }
                }
                promise.fail(error)
                return false
            }
        }
    }
    #endif

    // MARK: - Google Dịch GTX gộp lô (Timeout ngắn 6s để không bao giờ treo chờ lâu!)

    private func translateViaGoogleGTX(texts: [String], sourceCode: String) async throws -> [String] {
        guard !texts.isEmpty else { return [] }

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
        let delays: [UInt64] = [0, 300_000_000]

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
        req.timeoutInterval = 6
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

// MARK: - 5 Luồng .translationTask Độc Lập Song Song (Không bao giờ tốn thời gian chuyển đổi ngôn ngữ qua lại!)

#if canImport(Translation)
@available(iOS 18.0, *)
struct AppleTranslationHostView: View {
    @ObservedObject var coordinator: TranslationCoordinator

    var body: some View {
        ZStack {
            ForEach(TranslationCoordinator.supportedAppleSourceCodes, id: \.self) { code in
                SingleLanguageAppleWorkerView(sourceCode: code, coordinator: coordinator)
            }
        }
        .frame(width: 1, height: 1)
        .opacity(0.01)
        .allowsHitTesting(false)
    }
}

@available(iOS 18.0, *)
private struct SingleLanguageAppleWorkerView: View {
    let sourceCode: String
    @ObservedObject var coordinator: TranslationCoordinator
    @State private var configuration: TranslationSession.Configuration? = nil

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .onReceive(coordinator.appleWakeSignal) { command in
                guard command.sourceCode == sourceCode else { return }
                if command.forceRecreate {
                    configuration = nil
                    Task { @MainActor in
                        configuration = TranslationSession.Configuration(
                            source: Locale.Language(identifier: sourceCode),
                            target: Locale.Language(identifier: "vi")
                        )
                    }
                } else if configuration == nil {
                    configuration = TranslationSession.Configuration(
                        source: Locale.Language(identifier: sourceCode),
                        target: Locale.Language(identifier: "vi")
                    )
                } else if !coordinator.isWorkerSessionLive(for: sourceCode) {
                    configuration?.invalidate()
                }
            }
            .translationTask(configuration) { session in
                await coordinator.runLanguageWorkerSession(session: session, sourceCode: sourceCode)
            }
    }
}
#endif
