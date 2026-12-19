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
            XCTAssertFalse(editor.copyOnly)
            XCTAssertTrue(editor.changed)
            editor.undo()
            XCTAssertFalse(editor.changed)
            editor.redo()
            XCTAssertEqual(editor.page?.boxes.first?.text, "Ready for review")
            editor.apply(.insert(try Region(300, 600, 1200, 64), "Schedule release"))
            XCTAssertTrue(editor.copyOnly)
            editor.undo()
            XCTAssertFalse(editor.copyOnly)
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
    func testPreview() async throws {
        try temporaryDocument { editor, _, url in
            for (y, text) in [
                (230, "Release planning"), (710, "01    Verify the Mac build"),
                (870, "02    Check the restore flow"), (1030, "03    Tag a preview release"),
                (1410, "Next review"), (1590, "Thursday, 10 AM   /   Engineering"),
            ] {
                editor.apply(.insert(try Region(170, y, 1500, y == 230 ? 130 : 74), text))
            }
            try XCTUnwrap(editor.snapshot).note.bytes.write(to: url, options: .atomic)
            let preview = Workspace()
            preview.open(url, addToRecents: false)
            let point = CGPoint(x: 300, y: 445)
            preview.select(start: point, end: point)
            XCTAssertNotNil(preview.image)
            guard let path = ProcessInfo.processInfo.environment["INKRELAY_PREVIEW"] else { return }
            preview.draft = "Publish the v0.1 release notes"
            let host = NSHostingView(
                rootView: Editor(model: preview).frame(width: 1220, height: 830).environment(
                    \.colorScheme, .light))
            host.frame = NSRect(x: 0, y: 0, width: 1220, height: 830)
            let window = NSWindow(
                contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.4))
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: path))
        }
    }
}
