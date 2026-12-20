import SwiftUI
import XCTest

@testable import InkRelay
@testable import MantaKit

final class TextPlacementTests: XCTestCase {
    @MainActor
    private func place(_ editor: Workspace, from start: CGPoint, to end: CGPoint) throws {
        let session = try XCTUnwrap(editor.writing)
        if !editor.movingText { editor.toggleMoveText() }
        XCTAssertTrue(editor.movingText)
        editor.dropText(
            try XCTUnwrap(
                TextPlacement(
                    anchor: session.anchor, height: session.height, start: start, end: end, grip: 20)))
    }

    @MainActor
    func testToolbarFollowsTypingFormattingAndRedoBranch() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let host = NSHostingView(rootView: Editor(model: editor))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(130))
        let session = try XCTUnwrap(editor.writing)
        let view = session.view
        XCTAssertTrue(view.undoManager === session.history)
        XCTAssertFalse(editor.canUndo)
        view.insertText("Meeting", replacementRange: view.selectedRange())
        XCTAssertTrue(editor.canUndo)
        editor.undo()
        XCTAssertEqual(editor.draft, "")
        XCTAssertTrue(editor.canRedo)
        editor.redo()
        XCTAssertEqual(editor.draft, "Meeting")
        view.selectAll(nil)
        session.change { $0.bold = true }
        try await Task.sleep(for: .milliseconds(35))
        func bold() -> Bool { TypeRun(session.content.attributes(at: 0, effectiveRange: nil)).bold }
        XCTAssertTrue(bold())
        editor.undo()
        XCTAssertFalse(bold())
        editor.redo()
        XCTAssertTrue(bold())
        editor.undo()
        view.insertText("New branch", replacementRange: view.selectedRange())
        XCTAssertFalse(editor.canRedo)
        XCTAssertTrue(editor.writing === session)
    }

    @MainActor
    func testRecoverBlockedDraftAndMoveAfterAutosave() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Meeting.note")
        let original = try Fixture.make()
        try original.bytes.write(to: url)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let editor = Workspace(defaults: defaults, backups: folder.appendingPathComponent("Backups"))
        editor.open(url, addToRecents: false)
        let start = CGPoint(x: 90, y: 90)
        editor.select(start: start, end: start)
        let session = try XCTUnwrap(editor.writing)
        let view = session.view
        view.insertText("• Follow up\n• Review", replacementRange: view.selectedRange())
        let range = NSRange(location: 2, length: 6)
        view.setSelectedRange(range)
        session.change { $0.italic = true }
        let blocked = session.anchor
        XCTAssertFalse(editor.finishWriting())
        XCTAssertTrue(editor.placementWarning)
        editor.message = nil
        try place(editor, from: start, to: CGPoint(x: 97, y: 97))
        XCTAssertNotNil(editor.moveHint)
        XCTAssertEqual(session.anchor, blocked)
        XCTAssertTrue(editor.movingText)
        XCTAssertEqual(try Data(contentsOf: url), original.bytes)
        try await Task.sleep(for: .milliseconds(35))
        try place(editor, from: CGPoint(x: 300, y: 420), to: CGPoint(x: 1300, y: 560))
        XCTAssertFalse(editor.movingText)
        XCTAssertEqual(session.anchor.width, 1000)
        XCTAssertEqual(view.selectedRange(), range)
        let target = session.anchor
        editor.undo()
        XCTAssertEqual(session.anchor, blocked)
        XCTAssertEqual(editor.draft, "• Follow up\n• Review")
        XCTAssertTrue(editor.canRedo)
        editor.redo()
        XCTAssertEqual(session.anchor, target)
        editor.autosaveNow()
        XCTAssertTrue(editor.safeToClose)
        let saved = try Storage.read(url).page(0)
        XCTAssertEqual(saved.boxes.map(\.region), [target])
        XCTAssertEqual(saved.main[150 * Canvas.width + 150], Canvas.ink)
        let old = try XCTUnwrap(saved.boxes.first)
        let restored = TypeRun.restore(old.text, size: 14, style: saved.styles(for: old.id))
        XCTAssertTrue(TypeRun(restored.attributes(at: 2, effectiveRange: nil)).italic)
        let grab = CGPoint(x: 350, y: 441)
        try place(editor, from: grab, to: CGPoint(x: 410, y: 800))
        XCTAssertTrue(editor.hasDraft)
        let next = session.anchor
        XCTAssertEqual(next.x, 360)
        XCTAssertEqual(next.y, 779)
        editor.save()
        XCTAssertTrue(editor.safeToClose)
        let moved = try Storage.read(url).page(0)
        XCTAssertTrue(target.isClear(in: moved.main))
        XCTAssertEqual(moved.boxes.map(\.region), [next])
        XCTAssertTrue(editor.canUndo)
        editor.undo()
        XCTAssertEqual(session.anchor, target)
        XCTAssertTrue(editor.hasDraft)
        editor.autosaveNow()
        XCTAssertEqual(try Storage.read(url).page(0).boxes.map(\.region), [target])
        editor.redo()
        XCTAssertEqual(session.anchor, next)
        XCTAssertTrue(editor.hasDraft)
        editor.save()
        editor.navigate(1)
        editor.undo()
        XCTAssertEqual(editor.number, 0)
        XCTAssertTrue(try XCTUnwrap(editor.page).boxes.isEmpty)
        editor.redo()
        XCTAssertEqual(editor.page?.boxes.map(\.region), [next])
        editor.autosave.cancel()
    }

    func testPlacementGeometryAndResize() throws {
        let anchor = try Region(100, 100, 1000, 100)
        let resize = try XCTUnwrap(
            TextPlacement(
                anchor: anchor, height: 100, start: CGPoint(x: 1100, y: 150), end: CGPoint(x: 600, y: 800),
                grip: 20))
        XCTAssertEqual(resize.x, 100)
        XCTAssertEqual(resize.y, 100)
        XCTAssertEqual(resize.width, 500)
        let edge = try XCTUnwrap(
            TextPlacement(
                anchor: anchor, height: 100, start: CGPoint(x: 120, y: 150), end: CGPoint(x: 2200, y: 3100),
                grip: 20))
        XCTAssertEqual(edge.x + edge.width, Canvas.width)
        XCTAssertEqual(edge.y + 100, Canvas.height)
        XCTAssertNil(
            TextPlacement(
                anchor: anchor, height: 100, start: .zero, end: CGPoint(x: CGFloat.nan, y: 0), grip: 20))
    }

    @MainActor
    func testMovingExistingNativeTextDoesNotDuplicateOrCoverOtherText() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let source = try Region(180, 300, 800, 88)
        let other = try Region(300, 700, 700, 88)
        editor.apply(.insert(source, "Agenda"))
        editor.apply(.insert(other, "Owner"))
        let start = CGPoint(x: 200, y: 330)
        editor.select(start: start, end: start)
        let session = try XCTUnwrap(editor.writing)
        try place(editor, from: start, to: CGPoint(x: 360, y: 730))
        XCTAssertEqual(session.anchor, source)
        XCTAssertNotNil(editor.moveHint)
        try place(editor, from: start, to: CGPoint(x: 230, y: 350))
        let new = session.anchor
        XCTAssertTrue(new.rect.intersects(source.rect))
        XCTAssertTrue(editor.hasDraft)
        XCTAssertTrue(editor.finishWriting())
        XCTAssertEqual(editor.page?.boxes.count, 2)
        XCTAssertEqual(editor.page?.boxes.first { $0.text == "Agenda" }?.region, new)
        XCTAssertEqual(editor.page?.boxes.first { $0.text == "Owner" }?.region, other)
        editor.undo()
        XCTAssertEqual(editor.page?.boxes.first { $0.text == "Agenda" }?.region, source)
        editor.redo()
        XCTAssertEqual(editor.page?.boxes.first { $0.text == "Agenda" }?.region, new)
    }
}
