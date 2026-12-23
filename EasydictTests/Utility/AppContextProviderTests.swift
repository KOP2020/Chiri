//
//  AppContextProviderTests.swift
//  EasydictTests
//

@testable import Easydict
import Testing

// MARK: - AppContextProviderTests

@Suite("Per-app selection policy", .tags(.utilities, .unit))
struct AppContextProviderTests {
    @Test("A disabled app never triggers automatic selection", arguments: ForceGetSelectedTextType.allCases)
    func respectsDisabledApps(_ method: ForceGetSelectedTextType) {
        let app = "com.apple.keychainaccess"
        let override = AppTriggerConfig(appBundleID: app, triggerType: [])
        let result = AppContextProvider().triggerType(for: app, copyMethod: method, overrides: [override])
        #expect(result.isEmpty)
    }

    @Test("Changing the copy method keeps app exceptions and explicit user preferences")
    func copyMethod() {
        let provider = AppContextProvider()
        let app = AppBundleIDs.weChat
        let menu = provider.triggerType(for: app, copyMethod: .menuBarActionCopy, overrides: [])
        let keyboard = provider.triggerType(for: app, copyMethod: .simulatedShortcutCopy, overrides: [])
        #expect(menu.contains(.dragged))
        #expect(keyboard == [.doubleClick, .tripleClick])
        let override = AppTriggerConfig(appBundleID: app, triggerType: [.shift])
        let selected = provider.triggerType(for: app, copyMethod: .simulatedShortcutCopy, overrides: [override])
        #expect(selected == [.shift])
    }
}
