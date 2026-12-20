import SwiftUI
import XCTest

@testable import InkRelay
@testable import MantaKit

final class ViewportTests: XCTestCase {
    @MainActor
    func testEditingAndUndoAcrossPages() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let host = NSHostingView(rootView: Editor(model: editor))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1150, height: 780), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(110))
            let session = try XCTUnwrap(editor.writing)
            let view = session.view
            XCTAssertTrue(window.firstResponder === view)
            view.insertText("Next steps\nReview 📚\nSend minutes", replacementRange: view.selectedRange())
            view.breakUndoCoalescing()
            view.selectAll(nil)
            session.lines(.list(.bullets))
            session.change { $0.bold = true }
            view.insertText("Agenda", replacementRange: view.selectedRange())
            view.breakUndoCoalescing()
            try await Task.sleep(for: .milliseconds(25))
            let undo = try XCTUnwrap(view.undoManager)
            if undo.canUndo { undo.undo() }
            if undo.canRedo { undo.redo() }
            XCTAssertEqual(editor.draft, "Agenda")
            editor.addPage()
        }
    }

    @MainActor
    func testInvalidGestureKeepsActiveDraft() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let session = try XCTUnwrap(editor.writing)
        session.view.insertText("Agenda", replacementRange: session.view.selectedRange())
        editor.select(start: CGPoint(x: CGFloat.nan, y: 150), end: .zero)
        XCTAssertTrue(editor.writing === session)
        XCTAssertEqual(editor.draft, "Agenda")
    }

    func testAdaptiveZoomAndSidebar() {
        var layout = PageViewport()
        layout.size = CGSize(width: 1440, height: 780)
        let normal = layout.scale(in: layout.size)
        XCTAssertTrue(layout.showsPages)
        layout.fullScreen = true
        XCTAssertFalse(layout.showsPages)
        XCTAssertEqual(layout.factor, 1.6)
        XCTAssertGreaterThan(layout.scale(in: layout.size), normal)
        layout.showsPages = true
        layout.fullScreen = false
        layout.showsPages = false
        layout.fullScreen = true
        XCTAssertTrue(layout.showsPages)
        layout.fullScreen = false
        XCTAssertFalse(layout.showsPages)
        layout.zoom = .page
        XCTAssertEqual(layout.scale(in: layout.size) * CGFloat(Canvas.height), 744, accuracy: 0.001)
        layout.zoom = .width
        XCTAssertEqual(layout.scale(in: layout.size) * CGFloat(Canvas.width), 1404, accuracy: 0.001)
        let before = layout.factor
        layout.step(-1)
        XCTAssertEqual(layout.factor, before - 0.1, accuracy: 0.001)
        layout.magnify(1.1)
        XCTAssertEqual(layout.factor, (before - 0.1) * 1.1, accuracy: 0.001)
        layout.zoom = .writing
        XCTAssertEqual(layout.scale(in: CGSize(width: 500, height: 900)) * 1920, 464, accuracy: 0.001)
    }

    func testTransitionAndSelectionBounds() {
        var layout = PageViewport()
        for value in [CGFloat.nan, .infinity, -.infinity, 0, -1] {
            layout.magnify(value)
            XCTAssertEqual(layout.zoom, .writing)
            let scale = layout.scale(in: CGSize(width: value, height: 0), pinch: value)
            XCTAssertTrue(scale.isFinite && scale > 0)
        }
        XCTAssertFalse(NSRange(location: NSNotFound, length: 2).isValid(in: 2))
        XCTAssertFalse(NSRange(location: 2, length: Int.max).isValid(in: 2))
        XCTAssertTrue(NSRange(location: 2, length: 0).isValid(in: 2))
    }

    @MainActor
    func testZoomPreservesLayoutAndFollowsTyping() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let session = try XCTUnwrap(editor.writing)
        let view = session.view
        let host = NSHostingView(rootView: Editor(model: editor))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1150, height: 780), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let notes = (1...20).map { "• Review item " + String($0) }.joined(separator: "\n")
        view.insertText(notes, replacementRange: view.selectedRange())
        let selection = view.selectedRange()
        let before = try MeetingLayout.render(session.content, at: session.anchor)
        let document = editor.snapshot?.note.bytes
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        XCTAssertTrue(editor.viewport.fullScreen)
        XCTAssertFalse(editor.viewport.showsPages)
        editor.viewport.zoom = .width
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(view.selectedRange(), selection)
        XCTAssertEqual(editor.draft, notes)
        XCTAssertTrue(window.firstResponder === view)
        view.insertText("!", replacementRange: view.selectedRange())
        try await Task.sleep(for: .milliseconds(200))
        let manager = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        let end = manager.usedRect(for: container).maxY + view.textContainerOrigin.y
        XCTAssertGreaterThanOrEqual(view.visibleRect.maxY + 1, end)
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertEqual(view.selectedRange().location, selection.location + 1)
        view.deleteBackward(nil)
        let after = try MeetingLayout.render(session.content, at: session.anchor)
        XCTAssertEqual(after.region, before.region)
        XCTAssertTrue(after.tones == before.tones)
        XCTAssertEqual(editor.snapshot?.note.bytes, document)
        view.insertNewline(nil)
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertGreaterThanOrEqual(
            view.visibleRect.maxY + 1,
            manager.usedRect(for: container).maxY + view.textContainerOrigin.y)
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        XCTAssertFalse(editor.viewport.fullScreen)
        XCTAssertTrue(editor.viewport.showsPages)
        XCTAssertEqual(editor.viewport.zoom, .width)
    }
}
