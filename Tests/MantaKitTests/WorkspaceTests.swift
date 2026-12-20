import SwiftUI
import XCTest

@testable import InkRelay
@testable import MantaKit

final class WorkspaceTests: XCTestCase {
    @MainActor
    private func temporaryDocument(_ test: (Workspace, Notebook, URL) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".note")
        defer { try? FileManager.default.removeItem(at: url) }
        let note = try Fixture.make(ink: false, ruled: true).applying(
            .insert(Region(170, 420, 1450, 82), "Publish the release notes"), to: 0)
        try note.bytes.write(to: url)
        let editor = Workspace()
        editor.open(url, addToRecents: false)
        try test(editor, note, url)
    }

    @MainActor
    func testSelectApplyUndoAndRedo() async throws {
        try temporaryDocument { editor, _, _ in
            let point = CGPoint(x: 300, y: 445)
            editor.select(start: point, end: point)
            XCTAssertEqual(editor.draft, "Publish the release notes")
            editor.draft = "Ready for review"
            editor.applyText()
            XCTAssertEqual(editor.page?.boxes.first?.text, "Ready for review")
            XCTAssertFalse(editor.needsInkConfirmation)
            XCTAssertTrue(editor.changed)
            editor.undo()
            XCTAssertFalse(editor.changed)
            editor.redo()
            XCTAssertEqual(editor.page?.boxes.first?.text, "Ready for review")
            editor.apply(.insert(try Region(300, 600, 1200, 64), "Schedule release"))
            XCTAssertFalse(editor.needsInkConfirmation)
            editor.undo()
            XCTAssertFalse(editor.needsInkConfirmation)
        }
    }

    @MainActor
    func testReloadAndProtectDraft() async throws {
        try temporaryDocument { editor, note, url in
            let remote = try note.applying(.replace(box: 0, text: "Remote edit"), to: 0)
            try remote.bytes.write(to: url, options: .atomic)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: url.path)
            editor.observeFile()
            XCTAssertEqual(editor.page?.boxes.first?.text, "Remote edit")
            editor.draft = "Unfinished"
            try note.bytes.write(to: url, options: .atomic)
            editor.observeFile()
            XCTAssertTrue(editor.conflict)
            XCTAssertEqual(editor.draft, "Unfinished")
            XCTAssertEqual(try Data(contentsOf: url), note.bytes)
        }
    }

    @MainActor
    func testLocalVisionRecognition() async throws {
        guard ProcessInfo.processInfo.environment["INKRELAY_VISION"] == "1" else {
            throw XCTSkip("Opt in on a Mac with Vision available")
        }
        let region = try Region(300, 400, 1150, 112)
        let source = try Fixture.make(ink: false).applying(.insert(region, "PROJECT REVIEW"), to: 0)
        let result = try await Workspace.readSelection(source, 0, region)
        XCTAssertTrue(result.uppercased().contains("REVIEW"))
    }

    @MainActor
    func testStartTypingWithoutAClick() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let session = try XCTUnwrap(editor.writing)
        XCTAssertTrue(editor.safeToClose)
        XCTAssertEqual(editor.page?.boxes.count, 0)
        let host = NSHostingView(rootView: Editor(model: editor).frame(width: 1100, height: 760))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(220))
        let responder = try XCTUnwrap(window.firstResponder as? MeetingView)
        XCTAssertTrue(responder === session.view)
        XCTAssertFalse(responder.drawsBackground)
        XCTAssertFalse(try XCTUnwrap(responder.enclosingScrollView).drawsBackground)
        responder.insertText("First line", replacementRange: responder.selectedRange())
        responder.insertNewline(nil)
        responder.insertText("Second line", replacementRange: responder.selectedRange())
        XCTAssertEqual(editor.draft, "First line\nSecond line")
        editor.addPage()
        XCTAssertEqual(editor.number, 1)
        XCTAssertTrue(try XCTUnwrap(editor.writing).content.string.isEmpty)
        XCTAssertFalse(editor.hasDraft)
        editor.navigate(0)
        let resumed = try XCTUnwrap(editor.writing)
        XCTAssertEqual(resumed.content.string, "First line\nSecond line")
        XCTAssertEqual(resumed.view.selectedRange().location, resumed.content.length)
        XCTAssertFalse(editor.hasDraft)
        editor.switchTo(.ink)
        XCTAssertNil(editor.writing)
        editor.switchTo(.text)
        XCTAssertNotNil(editor.writing)
        XCTAssertEqual(editor.page?.boxes.count, 1)
        window.contentView = nil
    }

    @MainActor
    func testRuledPagePreservesInkAndPaperWhenEditing() async throws {
        let original = try Fixture.make(ink: true, ruled: true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".note")
        defer { try? FileManager.default.removeItem(at: url) }
        try original.bytes.write(to: url)
        let editor = Workspace()
        editor.open(url, addToRecents: false)
        let session = try XCTUnwrap(editor.writing)
        XCTAssertGreaterThan(session.anchor.y, 219)
        XCTAssertEqual(session.current.lineHeight, 26.5)
        session.view.insertText("Agenda\nDecisions", replacementRange: session.view.selectedRange())
        XCTAssertEqual(session.height, 2 * 106 + Int(2 * MeetingLayout.inset * MeetingLayout.density))
        XCTAssertTrue(editor.finishWriting(), editor.message ?? "")
        let note = try XCTUnwrap(editor.snapshot?.note)
        let page = try note.page(0)
        let box = try XCTUnwrap(page.boxes.first)
        XCTAssertEqual(page.main[111 * Canvas.width + 111], Canvas.ink)
        let paper = try note.image(0, hidingText: box.id)
        let before = try original.image(0)
        XCTAssertEqual(
            try XCTUnwrap(paper.dataProvider?.data) as Data, try XCTUnwrap(before.dataProvider?.data) as Data)
        let click = CGPoint(x: box.region.x + 5, y: box.region.y + 5)
        editor.select(start: click, end: click)
        let reopened = try XCTUnwrap(editor.writing)
        XCTAssertEqual(TypeRun(reopened.content.attributes(at: 0, effectiveRange: nil)).lineHeight, 26.5)
        XCTAssertEqual(reopened.height, box.region.height)
        XCTAssertNotNil(editor.writingPaper)
        editor.switchTo(.recognize)
        XCTAssertNil(editor.writingPaper)
        XCTAssertEqual(try Storage.read(url).bytes, original.bytes)
    }

    @MainActor
    func testPreview() async throws {
        let preview = Workspace()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".note")
        defer { try? FileManager.default.removeItem(at: url) }
        try Fixture.make(ink: false, ruled: true).bytes.write(to: url)
        preview.open(url, addToRecents: false)
        let session = try XCTUnwrap(preview.writing)
        let notes = """
            Platform review
            Thursday, 10 AM   /   Engineering

            We agreed to roll out the new dashboard in stages and keep the existing reports available through Friday.

            Decisions
            • Start with a small group of reviewers
            • Keep alerts on during the pilot and check response times before expanding access
            • Review feedback at the next stand-up

            Next steps
            1. Confirm the release window
            2. Share the rollback procedure

            Action items
            ☑ Update the runbook
            ☐ Schedule the follow-up
            """
        session.view.insertText(notes, replacementRange: session.view.selectedRange())
        for heading in ["Platform review", "Decisions", "Next steps", "Action items"] {
            session.view.setSelectedRange((notes as NSString).range(of: heading))
            session.change {
                $0.bold = true
                $0.size = heading == "Platform review" ? 24 : 17
            }
        }
        XCTAssertTrue(preview.finishWriting(), preview.message ?? "")
        preview.navigate(1)
        preview.navigate(0)
        let editing = try XCTUnwrap(preview.writing)
        let selection = (notes as NSString).range(of: "small group of reviewers")
        XCTAssertNotNil(preview.image)
        guard let path = ProcessInfo.processInfo.environment["INKRELAY_PREVIEW"] else { return }
        do {
            let host = NSHostingView(
                rootView: Editor(model: preview).frame(width: 1220, height: 830).environment(
                    \.colorScheme, .light))
            host.frame = NSRect(x: 0, y: 0, width: 1220, height: 830)
            let window = NSWindow(
                contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertTrue(window.firstResponder === editing.view)
            if ProcessInfo.processInfo.environment["INKRELAY_FULLSCREEN_PREVIEW"] == "1" {
                preview.viewport.fullScreen = true
            }
            editing.view.setSelectedRange(selection)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(editing.current.size, 14)
            XCTAssertEqual(editing.list, .bullets)
            let live = try XCTUnwrap(editing.view.layoutManager)
            let container = try XCTUnwrap(editing.view.textContainer)
            XCTAssertLessThanOrEqual(
                live.usedRect(for: container).maxY + MeetingLayout.inset,
                CGFloat(editing.displayedHeight) / MeetingLayout.density)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: path))
        }
    }
}
