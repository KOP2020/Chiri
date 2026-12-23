//
//  ActionManager.swift
//  Easydict
//
//  Created by tisfeng on 2025/8/29.
//  Copyright © 2025 izual. All rights reserved.
//

import AppKit
import Defaults
import Foundation

// MARK: - ActionManager

/// Singleton class responsible for handling various application actions
class ActionManager {
    // MARK: Internal

    // MARK: - Singleton

    static let shared = ActionManager()

    // MARK: - Public Methods

    /// Translate selected text and replace it with the translation result
    func translateAndReplace() async {
        logInfo("Translate and Replace")
        await executeTextReplacementAction(.translate)
    }

    /// Polish selected text and replace it with the polished result
    func polishAndReplace() async {
        let storage = LocalStorage.shared()
        let enabled = [QueryWindowType.fixed, .main, .mini].contains {
            storage.enabledServiceTypeIDs($0).contains(ServiceType.polishing.rawValue)
        }
        guard enabled else {
            await AppToast.banner(I18nHelper.localizedString("service.local_ai.polishing_required"), kind: .warning)
            return
        }
        await executeTextReplacementAction(.polish)
    }

    // MARK: Private

    /// Type of text processing action
    private enum ProcessingType {
        case translate
        case polish
    }

    private let systemUtility = SystemUtility.shared

    // MARK: - Core Action Methods

    /// Common method to execute text replacement actions
    private func executeTextReplacementAction(_ type: ProcessingType) async {
        guard let target = systemUtility.replacementTarget else { return }
        let enableSelectAll = Defaults[.autoSelectAllTextFieldText]
        let elementInfo = await systemUtility.focusedElementInfo(enableSelectAll: enableSelectAll)

        // Prepare translation request
        var queryText = elementInfo.focusedText
        if queryText?.isEmpty ?? true {
            queryText = await systemUtility.getSelectedText()
        }

        guard let queryText, !queryText.isEmpty, systemUtility.replacementTarget == target else {
            logInfo("No text selected or focused for \(type), skipping action")
            return
        }

        // Prepare translation request
        guard let request = await prepareTranslationRequest(queryText: queryText, type: type) else {
            return
        }

        await performReplacement(request: request, elementInfo: elementInfo, target: target)
    }

    // MARK: - Helper Methods

    /// Prepare translation request from text field information
    /// - Parameters:
    ///   - queryText: Text to translate or polish.
    ///   - type: The type of processing (translate or polish)
    /// - Returns: A configured TranslationRequest or nil if preparation fails
    private func prepareTranslationRequest(
        queryText: String,
        type: ProcessingType
    ) async
        -> TranslationRequest? {
        // Detect language and target
        let queryModel = try? await DetectManager().detectText(queryText)
        guard let detectedLanguage = queryModel?.detectedLanguage,
              let targetLanguage = queryModel?.queryTargetLanguage
        else {
            logError("Failed to detect target language, skipping \(type) and replace")
            return nil
        }

        return TranslationRequest(
            text: queryText,
            sourceLanguage: detectedLanguage.code,
            targetLanguage: targetLanguage.code,
            serviceType: type == .translate ? ServiceType.localAI.rawValue : ServiceType.polishing.rawValue,
            queryType: .translation
        )
    }

    // MARK: - Text Replacement

    private func performReplacement(
        request: TranslationRequest,
        elementInfo: FocusedElementInfo,
        target: ReplacementTarget
    ) async {
        guard let service = QueryServiceFactory.shared.service(withTypeId: request.serviceType) else { return }

        do {
            try Task.checkCancellation()
            // Commit a single edit after generation. A failed request or focus
            // change must not leave a partial translation in a document.
            let translated = try await service.translate(request: request)
            try Task.checkCancellation()
            if let error = translated.error { throw error }
            guard let text = translated.translatedText, !text.trim().isEmpty else { throw QueryError(type: .noResult) }

            guard systemUtility.replacementTarget == target else { return }
            let current = await systemUtility.focusedElementInfo()
            guard target.matches(systemUtility.replacementTarget, original: elementInfo, selection: current)
            else { return }
            if elementInfo.focusedText == nil {
                guard await systemUtility.getSelectedText() == request.text else { return }
            }
            try await systemUtility.insertReplacement(text, into: target, original: elementInfo)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            await AppToast.banner(error.localizedDescription, kind: .error)
        }
    }
}
