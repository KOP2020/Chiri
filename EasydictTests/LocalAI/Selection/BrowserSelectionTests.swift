import Defaults
@testable import Easydict
import Foundation
import Testing

@Suite("Browser selection and Automation")
struct BrowserSelectionTests {
    @Test("Reading a selection does not require browser automation by default")
    func defaultPreference() {
        #expect(!Defaults.Keys.preferAppleScriptAPI.defaultValue)
    }

    @Test("Disabling AppleScript also covers the empty accessibility result", arguments: [true, false])
    func disabled(isShortcut: Bool) {
        let request = BrowserSelectionRequest(
            bundleID: AppBundleIDs.microsoftEdge, pid: 45, preferAppleScript: false, isShortcut: isShortcut
        )
        #expect(request == nil)
    }

    @Test(
        "Only an explicit shortcut may ask for consent in a supported browser",
        arguments: [AppBundleIDs.microsoftEdge, AppBundleIDs.googleChrome, AppBundleIDs.safari]
    )
    func consent(bundleID: String) throws {
        let passive = try #require(BrowserSelectionRequest(
            bundleID: bundleID, pid: 45, preferAppleScript: true, isShortcut: false
        ))
        #expect(!passive.askUserIfNeeded)
        let shortcut = try #require(BrowserSelectionRequest(
            bundleID: bundleID, pid: 45, preferAppleScript: true, isShortcut: true
        ))
        #expect(shortcut.askUserIfNeeded)
        #expect(shortcut.bundleID == bundleID)
    }

    @Test("The preference cannot authorize an unrelated app")
    func unsupported() {
        let request = BrowserSelectionRequest(
            bundleID: "com.apple.TextEdit", pid: 45, preferAppleScript: true, isShortcut: true
        )
        #expect(request == nil)
    }
}
