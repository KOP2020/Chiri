import AppKit
import AXSwift
@testable import Easydict
import Testing

@Suite("Replacement target identity")
struct ReplacementTargetTests {
    // MARK: Internal

    @Test("Equal text at the same offset in another field, window or process cannot be replaced")
    func changedFocus() {
        // Opaque AX references suffice for identity tests. No accessibility attributes
        // are read and no input is sent to any application.
        let first = UIElement(AXUIElementCreateApplication(getpid()))
        let other = UIElement(AXUIElementCreateSystemWide())
        let origin = target(field: first, window: other)
        let original = selection()
        let same = target(field: UIElement(first.element), window: UIElement(other.element))
        #expect(origin.matches(same, original: original, selection: original))
        #expect(!origin.matches(nil, original: original, selection: original))
        let changes = [
            target(field: other, window: other),
            target(field: first, window: first),
            target(field: first, window: nil),
            target(field: first, window: other, process: getpid() + 1),
        ]
        for current in changes {
            #expect(!origin.matches(current, original: original, selection: original))
        }
    }

    @Test("Selection or document changes invalidate even the original field")
    func editedText() {
        let field = UIElement(AXUIElementCreateApplication(getpid()))
        let origin = target(field: field, window: nil)
        let original = selection()
        #expect(!origin.matches(origin, original: original, selection: selection(offset: 5)))
        #expect(!origin.matches(origin, original: original, selection: selection(text: "ot")))
        #expect(!origin.matches(origin, original: original, selection: selection(document: "word changed")))
    }

    // MARK: Private

    private func target(field: UIElement, window: UIElement?, process: pid_t = getpid()) -> ReplacementTarget {
        ReplacementTarget(processID: process, bundleID: "test.editor", window: window, element: field)
    }

    private func selection(text: String = "word", offset: Int = 0, document: String = "word word")
        -> FocusedElementInfo {
        FocusedElementInfo(
            fullText: document, selectedRange: CFRange(location: offset, length: text.utf16.count),
            selectedText: text, roleValue: kAXTextFieldRole
        )
    }
}
