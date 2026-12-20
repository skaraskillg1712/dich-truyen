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

// MARK: - Bộ điều phối OCR + Dịch Offline Đa Tab không kẹt phiên (iOS 18+) + Google GTX gộp lô

@MainActor
final class TranslationCoordinator: ObservableObject {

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
        let payload: Payload
    }

    @Published var activeJobsCount: Int = 0
    @Published var lastStatusBanner: String? = nil
    @Published var packStatuses: [ComicSourceLanguage: OfflinePackStatus] = [:]

    let appleWakeSignal = PassthroughSubject<AppleWakeCommand, Never>()

    private var appleQueue: [QueuedAppleJob] = []
    private(set) var hasLiveAppleSession: Bool = false
    private var liveAppleSessionSource: String = ""
    private var isWaitingForAppleSessionWake: Bool = false
    private var sessionJobWaiter: CheckedContinuation<Bool, Never>? = nil
    private var currentWaitToken: UUID? = nil
    private var hasRefreshedPacksOnce: Bool = false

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
                if cgImage.width >= 200 && cgImage.height >= 60 {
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
                if cgImage.width >= 200 && cgImage.height >= 60 {
                    imageBubblesCache[fullCacheKey] = []
                }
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

            if imageBubblesCache.count > 140 {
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

    // MARK: - Dịch danh sách câu thoại

    func translateBatch(
        texts: [String],
        sourceLanguage: ComicSourceLanguage,
        engineMode: TranslationEngineMode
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
                    userInfo: [NSLocalizedDescriptionKey: "Chế độ Offline 100% của Apple yêu cầu iOS 18 trở lên. Hãy đổi sang chế độ Google Dịch trong Cài đặt."]
                )
            }
            fetchedTranslations = try await enqueueAppleBatchWithRetry(
                texts: uncachedTexts,
                sourceCode: resolvedAppleSource
            )
            engineLabel = "Apple Offline"

        case .appleOfflineFirst:
            // QUAN TRỌNG: Chỉ gọi TranslationSession ngầm khi gói Offline ĐÃ TẢI SẴN (.installed)!
            // Tránh việc iOS 18 tự bật bảng hỏi tải ngôn ngữ ngầm bị kẹt đằng sau các bảng Đa Tab làm treo toàn bộ Tab 2!
            if isAppleTranslationSupportedOnDevice && isPackInstalledOffline(forSourceCode: resolvedAppleSource) {
                do {
                    fetchedTranslations = try await enqueueAppleBatchWithRetry(
                        texts: uncachedTexts,
                        sourceCode: resolvedAppleSource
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

        if textCache.count > 4500 {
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

    // MARK: - Dịch chữ giao diện HTML trên trang Web (hỗ trợ trộn lẫn cả Tiếng Anh + Trung + Hàn + Nhật trên cùng 1 trang!)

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
                engineMode: engineMode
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

    func promptDownloadOfflinePack(for language: ComicSourceLanguage) async throws {
        guard let code = language.appleLocaleIdentifier else { return }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let promise = PreparePackPromise(cont)
            appleQueue.append(QueuedAppleJob(sourceCode: code, payload: .prepare(promise: promise)))
            notifyOrWakeAppleWorker(forceRecreate: false)
        }
        await refreshOfflinePackStatuses()
    }

    private func enqueueAppleBatchWithRetry(texts: [String], sourceCode: String) async throws -> [String] {
        do {
            return try await enqueueAppleBatchWithTimeout(texts: texts, sourceCode: sourceCode, timeoutNanoseconds: 7_000_000_000)
        } catch {
            // Nếu phiên cũ của Tab trước bị iOS thu hồi hoặc kẹt XPC -> ép dựng mới hoàn toàn phiên dịch cho Tab mới!
            forceResetAppleSession(nextSourceCode: sourceCode)
            try? await Task.sleep(nanoseconds: 180_000_000)
            return try await enqueueAppleBatchWithTimeout(texts: texts, sourceCode: sourceCode, timeoutNanoseconds: 7_000_000_000)
        }
    }

    private func enqueueAppleBatchWithTimeout(
        texts: [String],
        sourceCode: String,
        timeoutNanoseconds: UInt64
    ) async throws -> [String] {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String], Error>) in
            let promise = BatchTranslationPromise(cont)
            let job = QueuedAppleJob(sourceCode: sourceCode, payload: .batch(texts: texts, promise: promise))
            appleQueue.append(job)
            notifyOrWakeAppleWorker(forceRecreate: false)

            // Chốt chặn chống treo 7 giây: Không bao giờ để 1 yêu cầu bị kẹt làm tê liệt hàng đợi dịch của Tab 2!
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard !promise.isResolved else { return }
                self?.appleQueue.removeAll { $0.id == job.id }
                promise.fail(URLError(.timedOut))
                self?.forceResetAppleSession(nextSourceCode: nil)
            }
        }
    }

    private func forceResetAppleSession(nextSourceCode: String?) {
        sessionJobWaiter?.resume(returning: false)
        sessionJobWaiter = nil
        hasLiveAppleSession = false
        liveAppleSessionSource = ""
        isWaitingForAppleSessionWake = false
        if let code = nextSourceCode ?? appleQueue.first?.sourceCode {
            isWaitingForAppleSessionWake = true
            appleWakeSignal.send(AppleWakeCommand(sourceCode: code, forceRecreate: true))
        }
    }

    private func notifyOrWakeAppleWorker(forceRecreate: Bool) {
        guard let next = appleQueue.first else { return }

        if !forceRecreate && hasLiveAppleSession {
            if liveAppleSessionSource == next.sourceCode {
                sessionJobWaiter?.resume(returning: true)
                sessionJobWaiter = nil
                return
            } else {
                // Có yêu cầu ngôn ngữ khác -> báo phiên hiện tại thoát ngay lập tức để nhường chỗ
                sessionJobWaiter?.resume(returning: false)
                sessionJobWaiter = nil
                return
            }
        }

        guard !isWaitingForAppleSessionWake || forceRecreate else { return }
        isWaitingForAppleSessionWake = true
        appleWakeSignal.send(AppleWakeCommand(sourceCode: next.sourceCode, forceRecreate: forceRecreate))

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self = self else { return }
            if self.isWaitingForAppleSessionWake && !self.hasLiveAppleSession {
                self.isWaitingForAppleSessionWake = false
                if !self.appleQueue.isEmpty {
                    self.notifyOrWakeAppleWorker(forceRecreate: true)
                }
            }
        }
    }

    #if canImport(Translation)
    @available(iOS 18.0, *)
    func runBurstAppleSessionLoop(session: TranslationSession, configuredSource: String) async {
        isWaitingForAppleSessionWake = false
        sessionJobWaiter?.resume(returning: false)
        sessionJobWaiter = nil

        hasLiveAppleSession = true
        liveAppleSessionSource = configuredSource

        defer {
            sessionJobWaiter?.resume(returning: false)
            sessionJobWaiter = nil
            if liveAppleSessionSource == configuredSource {
                hasLiveAppleSession = false
                liveAppleSessionSource = ""
            }
            if !appleQueue.isEmpty {
                Task { @MainActor [weak self] in
                    self?.notifyOrWakeAppleWorker(forceRecreate: false)
                }
            }
        }

        while !Task.isCancelled {
            var encounteredFatalSessionError = false

            while let idx = appleQueue.firstIndex(where: { $0.sourceCode == configuredSource }) {
                let job = appleQueue.remove(at: idx)
                let ok = await executeSingleAppleJob(job, on: session)
                if !ok {
                    // Phiên XPC bị lỗi -> thoát ngay để lần kế tiếp tạo phiên mới tinh, KHÔNG BAO GIỜ giữ phiên chết!
                    encounteredFatalSessionError = true
                    break
                }
            }

            if encounteredFatalSessionError {
                break
            }

            if let other = appleQueue.first, other.sourceCode != configuredSource {
                break
            }

            // Giữ phiên nóng tối đa 1.2 giây để gom chuỗi ảnh khi cuộn nhanh;
            // sau 1.2 giây nghỉ (ví dụ khi bạn chuyển sang Tab 2), tự động đóng phiên gọn gàng để Tab 2 luôn được cấp phiên mới tinh 100%!
            let gotMoreWork = await waitForMoreSameLanguageWork(timeoutNanoseconds: 1_200_000_000)
            if !gotMoreWork || Task.isCancelled {
                break
            }
            if appleQueue.firstIndex(where: { $0.sourceCode == configuredSource }) == nil {
                break
            }
        }
    }

    private func waitForMoreSameLanguageWork(timeoutNanoseconds: UInt64) async -> Bool {
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                self.sessionJobWaiter?.resume(returning: false)
                self.sessionJobWaiter = cont
                self.currentWaitToken = token

                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                    guard let self = self, self.currentWaitToken == token, let waiter = self.sessionJobWaiter else { return }
                    self.sessionJobWaiter = nil
                    self.currentWaitToken = nil
                    waiter.resume(returning: false)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self = self, self.currentWaitToken == token else { return }
                let waiter = self.sessionJobWaiter
                self.sessionJobWaiter = nil
                self.currentWaitToken = nil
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

    // MARK: - Google Dịch GTX gộp lô + Tự thử lại + Cô lập lỗi từng câu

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

// MARK: - View ẩn quản lý .translationTask theo từng đợt quét (tự làm mới sạch sẽ khi chuyển Tab)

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
            .onReceive(coordinator.appleWakeSignal) { command in
                let requestedSource = command.sourceCode
                if command.forceRecreate {
                    activeSource = requestedSource
                    configuration = nil
                    Task { @MainActor in
                        configuration = TranslationSession.Configuration(
                            source: Locale.Language(identifier: requestedSource),
                            target: Locale.Language(identifier: "vi")
                        )
                    }
                } else if configuration == nil || activeSource != requestedSource {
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
                await coordinator.runBurstAppleSessionLoop(session: session, configuredSource: activeSource)
            }
    }
}
#endif
