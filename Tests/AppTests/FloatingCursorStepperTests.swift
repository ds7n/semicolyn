// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
import UIKit
import SwiftTerm

/// The vendored SwiftTerm's space-bar trackpad hook (Vendor/SwiftTerm/SEMICOLYN.md):
/// an installed `TerminalFloatingCursorStepper` decides the steps, and the view sends
/// exactly that many arrows (keeping the text-input caret in step). Driven through
/// the public UITextInput floating-cursor calls the keyboard itself makes.
final class FloatingCursorStepperTests: XCTestCase {
    private let right: [UInt8] = [0x1b, 0x5b, 0x43]
    private let left: [UInt8] = [0x1b, 0x5b, 0x44]
    private let down: [UInt8] = [0x1b, 0x5b, 0x42]

    @MainActor
    func testStepperColumnsBecomeThatManyRightArrows() {
        let t = TrackpadHarness()
        t.stepper.next = (3, 0)
        t.view.beginFloatingCursor(at: CGPoint(x: 100, y: 10))
        t.view.updateFloatingCursor(at: CGPoint(x: 101, y: 10))
        XCTAssertEqual(t.sentBytes(), right + right + right)
        XCTAssertEqual(t.stepper.didStepCalls, 1)
    }

    @MainActor
    func testNegativeColumnsSendLeftArrowsAndMoveTheCaret() {
        let t = TrackpadHarness()
        t.view.insertText("ab")
        _ = t.sentBytes()
        t.stepper.next = (-2, 0)
        t.view.beginFloatingCursor(at: CGPoint(x: 100, y: 10))
        t.view.updateFloatingCursor(at: CGPoint(x: 99, y: 10))
        XCTAssertEqual(t.sentBytes(), left + left)
        // Document is "  ab" (placeholder + typed); the caret walked from 4 to 2.
        XCTAssertEqual(t.caretOffset, 2)
    }

    @MainActor
    func testRowsSendDownArrows() {
        let t = TrackpadHarness()
        t.stepper.next = (0, 2)
        t.view.beginFloatingCursor(at: .zero)
        t.view.updateFloatingCursor(at: CGPoint(x: 0, y: 1))
        XCTAssertEqual(t.sentBytes(), down + down)
    }

    @MainActor
    func testZeroStepsSendNothingAndSkipFeedback() {
        let t = TrackpadHarness()
        t.stepper.next = (0, 0)
        t.view.beginFloatingCursor(at: .zero)
        t.view.updateFloatingCursor(at: CGPoint(x: 50, y: 0))
        XCTAssertEqual(t.sentBytes(), [])
        XCTAssertEqual(t.stepper.didStepCalls, 0)
    }

    @MainActor
    func testNormalScreenReportsVerticalNotAllowed() {
        let t = TrackpadHarness()
        t.view.beginFloatingCursor(at: .zero)
        t.view.updateFloatingCursor(at: CGPoint(x: 0, y: 40))
        XCTAssertEqual(t.stepper.lastAllowsVertical, false)
    }

    @MainActor
    func testBeginAndEndAreForwarded() {
        let t = TrackpadHarness()
        t.view.beginFloatingCursor(at: CGPoint(x: 7, y: 9))
        XCTAssertEqual(t.stepper.began, CGPoint(x: 7, y: 9))
        t.view.endFloatingCursor()
        XCTAssertTrue(t.stepper.ended)
    }

    @MainActor
    func testWithoutStepperTheBuiltInMappingStillApplies() {
        let t = TrackpadHarness()
        t.view.floatingCursorStepper = nil
        t.view.beginFloatingCursor(at: CGPoint(x: 100, y: 10))
        t.view.updateFloatingCursor(at: CGPoint(x: 94, y: 10))   // 6pt left, over the built-in 5pt
        XCTAssertEqual(t.sentBytes(), left)
    }
}

@MainActor
private final class FakeStepper: TerminalFloatingCursorStepper {
    var next: (cols: Int, rows: Int) = (0, 0)
    var began: CGPoint?
    var ended = false
    var didStepCalls = 0
    var lastAllowsVertical: Bool?

    func floatingCursorBegan(at point: CGPoint) { began = point }
    func floatingCursorMoved(to point: CGPoint, allowsVertical: Bool) -> (cols: Int, rows: Int) {
        lastAllowsVertical = allowsVertical
        return next
    }
    func floatingCursorDidStep() { didStepCalls += 1 }
    func floatingCursorEnded() { ended = true }
}

@MainActor
private final class TrackpadHarness {
    let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
    let stepper = FakeStepper()
    private let sink = TrackpadSentBytes()

    init() {
        view.terminalDelegate = sink
        view.floatingCursorStepper = stepper
    }

    var caretOffset: Int {
        guard let sel = view.selectedTextRange else { return -1 }
        return view.offset(from: view.beginningOfDocument, to: sel.start)
    }

    /// The bytes sent since the last call (see DeleteRepeatPlaceholderTests).
    func sentBytes() -> [UInt8] {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        defer { sink.bytes.removeAll() }
        return sink.bytes
    }
}

private final class TrackpadSentBytes: TerminalViewDelegate {
    var bytes: [UInt8] = []

    func send(source: TerminalView, data: ArraySlice<UInt8>) { bytes.append(contentsOf: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
