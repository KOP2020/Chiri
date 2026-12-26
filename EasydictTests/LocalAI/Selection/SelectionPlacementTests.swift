import AppKit
@testable import Easydict
import Testing

@Suite("Selection window placement")
struct SelectionPlacementTests {
    // MARK: Internal

    @Test("The selected text wins over the pointer, including on displays above and left of the primary")
    func screenCoordinates() {
        let screens = [
            CGRect(x: 0, y: 0, width: 1440, height: 900),
            CGRect(x: -1280, y: 100, width: 1280, height: 800),
            CGRect(x: 0, y: 900, width: 1440, height: 900),
        ]
        let source = CGRect(x: -600, y: 145, width: 216, height: 20)
        let pointer = CGPoint(x: 1438, y: 892)
        let left = QueryWindowGeometry.selectionRect(bounds: source, screens: screens, pointer: pointer)
        #expect(left == CGRect(x: -600, y: 735, width: 216, height: 20))
        let upper = QueryWindowGeometry.selectionRect(
            bounds: source.offsetBy(dx: 710, dy: -900), screens: screens, pointer: pointer
        )
        #expect(upper == CGRect(x: 110, y: 1635, width: 216, height: 20))
        let split = QueryWindowGeometry.selectionRect(
            bounds: source.offsetBy(dx: 450, dy: 0), screens: screens, pointer: pointer
        )
        #expect(split == CGRect(x: -150, y: 735, width: 150, height: 20))
    }

    @Test("Unavailable, empty and offscreen selections fall back to the captured pointer")
    func invalidRange() {
        let pointer = CGPoint(x: 260, y: 235)
        let offscreen = CGRect(x: -1000, y: 30, width: 80, height: 20)
        for bounds in [nil, .zero, .null, offscreen] as [CGRect?] {
            let rect = QueryWindowGeometry.selectionRect(bounds: bounds, screens: [visible], pointer: pointer)
            #expect(rect.contains(pointer))
        }
    }

    @Test("A mouse release expires and belongs only to the originating app")
    func releaseLifetime() {
        let point = CGPoint(x: -314, y: 500)
        let release = SelectionRelease(point: point, pid: 41, time: 650)
        #expect(release.location(in: 41, at: 652) == point)
        #expect(release.location(in: 42, at: 652) == nil)
        #expect(release.location(in: 41, at: 681) == nil)
        #expect(release.location(in: 41, at: 649) == nil)
    }

    @Test("Short and streamed results stay on the same side of the selection", arguments: [120, 650])
    func streamedContent(bottom: Int) {
        let source = CGRect(x: 100, y: bottom, width: 290, height: 35)
        let placement = SelectionPlacement(selection: source, windowWidth: 380, visible: visible, inputHeight: 97)
        for height: CGFloat in [180, 260, 550, 1200, 300] {
            let frame = placement.frame(height: height, in: visible)
            #expect(visible.contains(frame))
            #expect(frame.minX == source.minX)
            #expect(!frame.intersects(source))
            if bottom == 120 {
                #expect(frame.minY == source.maxY + 10)
            } else {
                #expect(frame.maxY == source.minY - 10)
            }
        }
    }

    @Test("Prefer below when both fit and clamp at the right edge")
    func rightEdge() {
        let source = CGRect(x: 1150, y: 445, width: 60, height: 20)
        let placement = SelectionPlacement(selection: source, windowWidth: 380, visible: visible, inputHeight: 97)
        let frame = placement.frame(height: 340, in: visible)
        #expect(frame.maxX == visible.maxX)
        #expect(frame.maxY == source.minY - 10)
    }

    @Test("A tall selection leaves room to the side", arguments: [100, 840])
    func sidePlacement(left: Int) {
        let source = CGRect(x: left, y: 100, width: 315, height: 680)
        let placement = SelectionPlacement(selection: source, windowWidth: 380, visible: visible, inputHeight: 97)
        let frame = placement.frame(height: 830, in: visible)
        #expect(visible.contains(frame))
        #expect(!source.intersects(frame))
        #expect(frame.height >= 500)
    }

    @Test("Long selections move beside the text when a short query would fit above it")
    func roomForParagraph() {
        let source = CGRect(x: 260, y: 280, width: 200, height: 270)
        let short = SelectionPlacement(selection: source, windowWidth: 380, visible: visible, inputHeight: 97)
        let long = SelectionPlacement(selection: source, windowWidth: 380, visible: visible, inputHeight: 350)
        #expect(short.frame(height: 280, in: visible).minY == source.maxY + 10)
        let frame = long.frame(height: 640, in: visible)
        #expect(frame.minX == source.maxX + 10)
        #expect(frame.height > short.region.height)
        #expect(visible.contains(frame))
        #expect(long.inputHeightLimit(maximumWindowHeight: 360) <= 120)
    }

    @Test("A wide selection leaves the first translation visible in a shallow panel")
    func limitedHeight() {
        let source = CGRect(x: 100, y: 280, width: 1000, height: 270)
        let placement = SelectionPlacement(selection: source, windowWidth: 380, visible: visible, inputHeight: 350)
        let frame = placement.frame(height: 700, in: visible)
        #expect(!source.intersects(frame))
        #expect(frame.height == 290)
        #expect(placement.inputHeightLimit(maximumWindowHeight: 700) <= frame.height / 3)
    }

    // MARK: Private

    private let visible = CGRect(x: 40, y: 70, width: 1180, height: 780)
}
