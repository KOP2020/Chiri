//
//  LocalAIService.swift
//  Easydict
//

import AppKit
import Foundation
import SwiftUI

// MARK: - LocalAIService

/// The interactive translation and OCR service shares the same model runtime as paper translation.
final class LocalAIService: QueryService {
    // MARK: Internal

    override func serviceType() -> ServiceType { .localAI }

    override func name() -> String { I18nHelper.localizedString("service.local_ai.name") }

    override func configurationListItems() -> Any? {
        Button("local_models.title") {
            Task { @MainActor in LocalWindows.shared.showModels() }
        }
    }

    override func apiKeyRequirement() -> ServiceAPIKeyRequirement { .none }

    override func isStream() -> Bool { true }

    override func supportsOCR() -> Bool { true }

    override func autoConvertTraditionalChinese(for result: QueryResult) -> Bool { true }

    override func intelligentQueryTextType() -> QueryTextType {
        MyConfiguration.shared.intelligentQueryTextTypeForServiceType(serviceType())
    }

    override func cancelStream() {
        updateResultLock.withLock {
            guard let translationTask else { return }
            translationTask.cancel()
            self.translationTask = nil
            result?.isStreamFinished = true
            result?.isLoading = false
        }
    }

    @discardableResult
    override func resetServiceResult() -> QueryResult {
        updateResultLock.withLock {
            cancelStream()
            return super.resetServiceResult()
        }
    }

    override func translate(
        _ text: String, from: TranslationLanguage, to: TranslationLanguage
    ) async throws
        -> QueryResult {
        try Task.checkCancellation()
        let generation = updateResultLock.withLock { resultGeneration }
        var latest: QueryResult?
        for try await update in translateStream(text, from: from, to: to) {
            latest = update
        }
        try Task.checkCancellation()
        return try updateResultLock.withLock {
            guard generation == resultGeneration, let latest else { throw CancellationError() }
            return latest
        }
    }

    override func translateStream(
        _ text: String, from: TranslationLanguage, to: TranslationLanguage
    )
        -> AsyncThrowingStream<QueryResult, Error> {
        let source = from == .auto ? AppleLanguageDetector().detectLanguage(text: text) : from
        let target = to == .auto ? LanguagePreferences.target(for: source) : to

        return AsyncThrowingStream { continuation in
            updateResultLock.withLock {
                cancelStream()
                let generation = resultGeneration
                let current = result ?? QueryResult()
                if result == nil { result = current }
                current.queryText = text
                current.from = source
                current.to = target
                current.error = nil
                current.translatedResults = nil
                current.isStreamFinished = false
                current.isLoading = true

                let task = Task { @MainActor [weak self] in
                    guard let self else {
                        continuation.finish()
                        return
                    }
                    do {
                        try Task.checkCancellation()
                        var lastUpdate: ContinuousClock.Instant?
                        for try await update in Self.updates(for: text, source: source, target: target) {
                            try Task.checkCancellation()
                            if !update.finished, let lastUpdate, lastUpdate.duration(to: .now) < .milliseconds(75) {
                                continue
                            }
                            lastUpdate = .now
                            try updateResultLock.withLock {
                                guard self.resultGeneration == generation, !Task.isCancelled else {
                                    throw CancellationError()
                                }
                                current.translatedResults = [update.text]
                                current.isStreamFinished = update.finished
                                current.isLoading = false
                                continuation.yield(current)
                            }
                        }
                        try Task.checkCancellation()
                        continuation.finish()
                    } catch {
                        updateResultLock.withLock {
                            guard self.resultGeneration == generation, !Task.isCancelled,
                                  !(error is CancellationError) else {
                                continuation.finish(throwing: CancellationError())
                                return
                            }
                            let failure = self.queryError(error)
                            current.isStreamFinished = true
                            current.isLoading = false
                            current.error = failure
                            continuation.yield(current)
                            continuation.finish(throwing: failure)
                        }
                    }
                }
                translationTask = task
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    override func ocr(
        _ image: NSImage, from: TranslationLanguage, to: TranslationLanguage
    ) async throws
        -> OCRResult? {
        try Task.checkCancellation()
        guard image.isValid, let png = image.pngData() else {
            throw QueryError(type: .parameter, message: I18nHelper.localizedString("service.local_ai.invalid_image"))
        }
        do {
            let text = try await LocalInference.shared.recognize(png, prompt: "OCR:", priority: true)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard !text.isEmpty else {
                throw QueryError(type: .noResult, message: I18nHelper.localizedString("ocr_result_is_empty"))
            }
            let result = OCRResult()
            result.from = from == .auto ? AppleLanguageDetector().detectLanguage(text: text) : from
            result.to = to
            result.mergedText = text
            result.texts = text.components(separatedBy: .newlines)
            return result
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw queryError(error)
        }
    }

    // MARK: Private

    private typealias TranslationUpdate = (text: String, finished: Bool)

    /// Accessed only under `updateResultLock`. A reset may reuse the same result object.
    private var translationTask: Task<(), Never>?

    /// Only the latest cumulative output is needed if the window falls behind the decoder.
    private static func updates(for text: String, source: TranslationLanguage, target: TranslationLanguage)
        -> AsyncThrowingStream<TranslationUpdate, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    let translated = try await LocalInference.shared.translate(
                        text, source: source, target: target, priority: true
                    ) { partial in
                        if !partial.isEmpty { continuation.yield((partial, false)) }
                    }
                    try Task.checkCancellation()
                    guard !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw QueryError(type: .localInference, message: I18nHelper.localizedString("no_result_error"))
                    }
                    continuation.yield((translated, true))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func queryError(_ error: Error) -> QueryError {
        (error as? QueryError) ?? QueryError(type: .localInference, message: error.localizedDescription)
    }
}

extension TranslationLanguage {
    /// Model instructions use a stable language name regardless of the app's interface language.
    var localTranslationName: String {
        switch self {
        case .simplifiedChinese: "中文"
        case .traditionalChinese: "繁体中文"
        case .classicalChinese: "文言文"
        default: rawValue.replacingOccurrences(of: "-", with: " ")
        }
    }
}
