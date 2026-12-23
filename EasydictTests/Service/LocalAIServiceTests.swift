//
//  LocalAIServiceTests.swift
//  EasydictTests
//

import AppKit
import Defaults
@testable import Easydict
import Testing

@Suite("On-device query service", .serialized)
@MainActor
struct LocalAIServiceTests {
    @Test("The default selection gesture, OCR, detection, and speech all work offline")
    func offlineDefaults() throws {
        let combo = try #require(ShortcutManager.defaultSelectionShortcut)
        #expect(combo.doubledModifiers)
        #expect(combo.keyEquivalentModifierMask == .control)
        #expect(!Defaults.Keys.autoShowQueryIcon.defaultValue)
        #expect(Defaults.Keys.ocrServiceID.defaultValue == ServiceType.localAI.rawValue)
        #expect(Defaults.Keys.languageDetectOptimize.defaultValue == .none)
        #expect(Defaults.Keys.defaultTTSServiceType.defaultValue == .apple)
        #expect(!Defaults.Keys.preferYoudaoTTSForEnglishWord.defaultValue)
        #expect(!Defaults.Keys.enableYoudaoOCR.defaultValue)
    }

    @Test("The local service is registered without credentials and supports separate OCR")
    func serviceContract() throws {
        let factory = QueryServiceFactory.shared
        let metadata = try #require(factory.metadata(withTypeId: ServiceType.localAI.rawValue))
        let service = try #require(factory.service(withTypeId: ServiceType.localAI.rawValue) as? LocalAIService)
        #expect(service.apiKeyRequirement() == .none)
        #expect(service.apiKeyRequirement() == metadata.apiKeyRequirement)
        #expect(service.serviceType() == .localAI)
        #expect(!service.name().isEmpty)
        #expect(service.isStream() && service.deliversIncrementalTextResults)
        #expect(service.supportsOCR() && !service.supportsOCRAndTranslation())
        #expect(DetectManager.ocrServiceIDs.contains(ServiceType.localAI.rawValue))
        #expect(TranslationLanguage.simplifiedChinese.localTranslationName == "中文")
        #expect(TranslationLanguage.traditionalChinese.localTranslationName == "繁体中文")
        #expect(TranslationLanguage.english.localTranslationName == "English")
        #expect(TranslationLanguage.brazilianPortuguese.localTranslationName == "Brazilian Portuguese")
    }

    @Test("Chinese script conversion stays local without loading a model")
    func scriptConversion() async throws {
        let service = LocalAIService()
        let (handled, result) = try await service.prehandleQueryText(
            "繁體中文", from: .traditionalChinese, to: .simplifiedChinese
        )
        #expect(handled)
        #expect(result.translatedText == "繁体中文")
        #expect(result.isStreamFinished)
    }

    @Test("Resetting before the first token prevents stale output in the next result")
    func resetBeforeDecode() async throws {
        let service = LocalAIService()
        let old = service.translateStream("Translate this text.", from: .english, to: .simplifiedChinese)
        let current = service.resetServiceResult()
        current.queryText = "New selection"
        do {
            for try await _ in old {
                Issue.record("A reset query yielded another update")
            }
        } catch is CancellationError {
            // Superseded queries can end without emitting any result.
        }
        #expect(current.queryText == "New selection")
        #expect(current.translatedText == nil && current.error == nil)
        #expect(current.isStreamFinished)
    }

    @Test("An invalid screenshot produces an actionable error without starting an engine")
    func invalidImage() async throws {
        let service = LocalAIService()
        do {
            _ = try await service.ocr(NSImage(), from: .auto, to: .auto)
            Issue.record("OCR accepted an invalid image")
        } catch let failure as QueryError {
            #expect(failure.type == .parameter)
            #expect(failure.message?.isEmpty == false)
        }
    }

    @Test("A selected passage streams a complete translation", .tags(.integration, .requiresLocalEnvironment))
    func translateSelection() async throws {
        let model = QueryModel()
        model.inputText = "Paris is the capital of France. The Eiffel Tower stands near the river Seine in Paris."
        model.userSourceLanguage = .english
        model.userTargetLanguage = .simplifiedChinese
        model.actionType = .shortcutQuery
        let service = LocalAIService()
        let current = service.resetServiceResult()
        var partials = [String]()
        for try await result in service.startQueryStream(model) {
            #expect(current === result)
            if !result.isStreamFinished, let text = result.translatedText { partials.append(text) }
        }
        let translated = try #require(current.translatedText)
        #expect(!partials.isEmpty)
        #expect(translated.contains("巴黎"))
        #expect(current.from == .english && current.to == .simplifiedChinese)
        #expect(current.isStreamFinished && !current.isLoading)
        #expect(current.error == nil)
    }
}
