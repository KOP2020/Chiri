import AppKit
import Carbon
@testable import Easydict
import Magnet
import Testing

@Suite("Control double-tap selection")
struct SelectionShortcutTests {
    // MARK: Internal

    @Test("Only the configured double Control shortcut bypasses Magnet")
    func binding() {
        #expect(ShortcutManager.usesDoubleControl(ShortcutManager.defaultSelectionShortcut))
        #expect(!ShortcutManager.usesDoubleControl(nil))
        #expect(!ShortcutManager.usesDoubleControl(KeyCombo(doubledCocoaModifiers: .option)))
        #expect(!ShortcutManager.usesDoubleControl(KeyCombo(key: .d, cocoaModifiers: .control)))
    }

    @Test("Either Control key triggers once on the second release", arguments: [kVK_Control, kVK_RightControl])
    func doubleTap(code: Int) throws {
        let down = KeyChange(.flagsChanged, code, .control)
        let up = KeyChange(.flagsChanged, code, [])
        let matches = try triggerIndices([down, up, down, up, down, up])
        #expect(matches == [3])
    }

    @Test("Typing with Control, including on the second press, interrupts the gesture")
    func keyChords() throws {
        let firstChord = [down, KeyChange(.keyDown, kVK_ANSI_A, .control), KeyChange(.keyUp, kVK_ANSI_A, .control), up]
        let secondChord = [down, KeyChange(.keyDown, kVK_ANSI_E, .control), KeyChange(.keyUp, kVK_ANSI_E, .control), up]
        #expect(try triggerIndices(firstChord + secondChord).isEmpty)
        #expect(try triggerIndices([down, up] + secondChord).isEmpty)
        #expect(try triggerIndices(firstChord + [down, up]).isEmpty)
        #expect(try triggerIndices([down, up, KeyChange(.keyDown, kVK_ANSI_A, []), down, up]).isEmpty)
    }

    @Test("Modifier chords, overlapping presses and slow taps are not double taps")
    func incomplete() throws {
        let shift = KeyChange(.flagsChanged, kVK_Shift, [.shift, .control])
        let releaseShift = KeyChange(.flagsChanged, kVK_Shift, .control)
        #expect(try triggerIndices([down, shift, releaseShift, up, down, up]).isEmpty)
        #expect(try triggerIndices([down, up, down, down, up]).isEmpty)
        #expect(try triggerIndices([down, up, down, up], interval: 0.25).isEmpty)
        #expect(try triggerIndices([down, up, down]).isEmpty)
    }

    // MARK: Private

    private struct KeyChange {
        // MARK: Lifecycle

        init(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags) {
            self.type = type
            self.code = UInt16(code)
            self.flags = flags
        }

        // MARK: Internal

        let type: NSEvent.EventType
        let code: UInt16
        let flags: NSEvent.ModifierFlags
    }

    private let down = KeyChange(.flagsChanged, kVK_Control, .control)
    private let up = KeyChange(.flagsChanged, kVK_Control, [])

    private func triggerIndices(_ keys: [KeyChange], interval: TimeInterval = 0.04) throws -> [Int] {
        var gesture = DoubleControlGesture()
        var indices: [Int] = []
        for (index, key) in keys.enumerated() {
            let event = try #require(NSEvent.keyEvent(
                with: key.type, location: .zero, modifierFlags: key.flags, timestamp: 10 + Double(index) * interval,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: key.code
            ))
            if gesture.receive(event) { indices.append(index) }
        }
        return indices
    }
}
