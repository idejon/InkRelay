import AppKit
import XCTest

@testable import InkRelay
@testable import MantaKit

final class MeetingTests: XCTestCase {
    @MainActor
    func testAboutShowsMarketingVersionOnly() async {
        XCTAssertEqual(
            AboutView.versionLabel(["CFBundleVersion": "4", "CFBundleShortVersionString": "0.2.0"]),
            "Version 0.2.0")
        XCTAssertFalse(AboutView.versionLabel([:]).contains("()"))
    }

    @MainActor
    func testStyleAtInsertionAndSelection() async throws {
        let w = WritingSession(anchor: try Region(120, 120, 920, 84), text: "")
        w.change {
            $0.size = 18
            $0.bold = true
        }
        w.view.insertText("Topic", replacementRange: w.view.selectedRange())
        XCTAssertEqual(TypeRun(w.content.attributes(at: 0, effectiveRange: nil)).size, 18)
        w.view.insertNewline(nil)
        w.change {
            $0.size = 14
            $0.bold = false
        }
        w.view.insertText("Notes", replacementRange: w.view.selectedRange())
        w.view.setSelectedRange(NSRange(location: 0, length: 5))
        XCTAssertEqual(w.current.size, 18)
        XCTAssertTrue(w.current.bold)
        w.view.setSelectedRange(NSRange(location: 6, length: 5))
        XCTAssertEqual(w.current.size, 14)
        XCTAssertFalse(w.current.bold)
        w.change(paragraph: true) { $0.alignment = 2 }
        XCTAssertEqual(w.current.alignment, 2)
        XCTAssertEqual(TypeRun(w.content.attributes(at: 1, effectiveRange: nil)).alignment, 0)
    }

    @MainActor
    func testReturnAndIndentation() async throws {
        let w = WritingSession(anchor: try Region(60, 60, 1600, 84), text: "")
        w.lines(.list(.numbers))
        XCTAssertEqual(w.content.string, "1. ")
        w.view.insertText("Budget", replacementRange: w.view.selectedRange())
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "1. Budget\n2. ")
        w.view.insertTab(nil)
        XCTAssertEqual(w.content.string, "1. Budget\n    2. ")
        w.view.insertBacktab(nil)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "1. Budget\n")
        w.lines(.list(.bullets))
        w.view.insertText("Owner", replacementRange: w.view.selectedRange())
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "1. Budget\n• Owner\n• ")
        w.lines(.list(.checks))
        w.lines(.check)
        XCTAssertTrue(w.content.string.hasSuffix("☑ "))
    }

    @MainActor
    func testFormattingAndMultipleSelectedParagraphs() async throws {
        let w = WritingSession(anchor: try Region(100, 100, 1300, 84), text: "Café ☕\n🌐 Sync\nReview")
        w.view.setSelectedRange(NSRange(location: 0, length: 4))
        w.change {
            $0.bold = true
            $0.underline = true
        }
        w.view.setSelectedRange(NSRange(location: 0, length: w.content.length))
        w.lines(.list(.numbers))
        XCTAssertEqual(w.content.string, "1. Café ☕\n2. 🌐 Sync\n3. Review")
        XCTAssertTrue(TypeRun(w.content.attributes(at: 4, effectiveRange: nil)).bold)
        w.lines(.list(.numbers))
        XCTAssertEqual(w.content.string, "Café ☕\n🌐 Sync\nReview")
    }

    @MainActor
    func testClickTypeCommitAndReopen() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let origin = CGPoint(x: 130, y: 190)
        editor.select(start: origin, end: origin)
        let w = try XCTUnwrap(editor.writing)
        let text =
            "Weekly review\n\n• Review release scope\n• Assign owners\n\n1. Verify the rollback procedure\n2. Publish the release schedule"
        w.view.insertText(text, replacementRange: w.view.selectedRange())
        w.view.setSelectedRange(NSRange(location: 0, length: 13))
        w.change {
            $0.bold = true
            $0.size = 22
        }
        XCTAssertEqual(editor.draft, text)
        XCTAssertTrue(editor.finishWriting(), editor.message ?? "")
        let note = try XCTUnwrap(editor.snapshot?.note)
        XCTAssertFalse(note.hasFlattenedInk)
        let restored = try Notebook(note.bytes)
        let page = try restored.page(0)
        let box = try XCTUnwrap(page.boxes.first)
        XCTAssertEqual(box.text, text)
        let styled = TypeRun.restore(box.text, size: 14, style: page.styles(for: box.id))
        let heading = TypeRun(styled.attributes(at: 0, effectiveRange: nil))
        XCTAssertTrue(heading.bold)
        XCTAssertEqual(heading.size, 22)
        XCTAssertFalse(TypeRun(styled.attributes(at: 22, effectiveRange: nil)).bold)
        let copy = try restored.addingPage()
        XCTAssertEqual(copy.pageCount, 2)
        XCTAssertEqual(try copy.page(0).boxes.first?.text, text)
        XCTAssertTrue(try copy.page(1).boxes.isEmpty)
        if let path = ProcessInfo.processInfo.environment["INKRELAY_MEETING"] {
            try copy.bytes.write(to: URL(fileURLWithPath: path))
        }
        editor.select(start: origin, end: origin)
        let reopened = try XCTUnwrap(editor.writing)
        reopened.view.setSelectedRange(NSRange(location: 0, length: 6))
        reopened.view.insertText("Daily", replacementRange: reopened.view.selectedRange())
        editor.addPage()
        XCTAssertEqual(editor.number, 1)
        editor.navigate(0)
        XCTAssertTrue(editor.page?.boxes.first?.text.hasPrefix("Daily") == true)
    }

    @MainActor
    func testSaveMeetingAgainAndEditImportedNotebook() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.note")
        try Storage.export(Notebook.newMeeting(), to: url)
        let original = try Storage.read(url)
        let text = TypeRun.restore("• Owners\n• Decisions", size: 14, style: nil)
        let style = try XCTUnwrap(
            text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertGreaterThan(style.headIndent, 0)
        let block = try MeetingLayout.render(text, at: Region(500, 500, 900, 84))
        let edit = Edit.meeting(box: nil, text: block)
        let next = try original.applying(edit, to: 0).addingPage()
        let backup = try Storage.save(next, base: original, to: url, backupFolder: directory)
        XCTAssertEqual(try Storage.read(backup).bytes, original.bytes)
        XCTAssertEqual(try Storage.read(url).page(0).boxes.first?.text, text.string)
        let imported = try Fixture.make()
        XCTAssertFalse(try imported.applying(edit, to: 0).hasFlattenedInk)
        XCTAssertFalse(try imported.addingPage().hasFlattenedInk)
        var rewritten = next.bytes
        rewritten.finish(next.footer)
        XCTAssertFalse(try Notebook(rewritten).addingPage().hasFlattenedInk)
    }

    @MainActor
    func testDeleteBlockAndUndo() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let point = CGPoint(x: 80, y: 100)
        editor.select(start: point, end: CGPoint(x: 800, y: 140))
        let session = try XCTUnwrap(editor.writing)
        XCTAssertEqual(session.anchor.width, 720)
        session.view.insertText("Decisions", replacementRange: session.view.selectedRange())
        let other = CGPoint(x: 900, y: 180)
        editor.select(start: other, end: other)
        let second = try XCTUnwrap(editor.writing)
        second.view.insertText("Follow-up", replacementRange: second.view.selectedRange())
        editor.select(start: point, end: point)
        let view = try XCTUnwrap(editor.writing?.view)
        view.selectAll(nil)
        view.deleteBackward(nil)
        XCTAssertTrue(editor.finishWriting())
        XCTAssertEqual(editor.page?.boxes.map(\.text), ["Follow-up"])
        editor.undo()
        XCTAssertEqual(editor.page?.boxes.map(\.text), ["Decisions", "Follow-up"])
    }

    @MainActor
    func testOverflowAndOverlapRetainDraft() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let w = Workspace(defaults: defaults)
        w.autoContinue = false
        w.newMeeting()
        let point = CGPoint(x: 120, y: 2410)
        w.select(start: point, end: point)
        let editor = try XCTUnwrap(w.writing)
        editor.view.insertText(
            String(repeating: "A line\n", count: 12), replacementRange: editor.view.selectedRange())
        XCTAssertFalse(w.finishWriting())
        XCTAssertTrue(editor.overflows)
        XCTAssertFalse(w.draft.isEmpty)
        let doc = try Fixture.make()
        let box = try Region(90, 90, 1200, 64)
        let text = NSAttributedString(string: "Over ink", attributes: TypeRun.body().attributes)
        let paragraph = try MeetingLayout.render(text, at: box)
        XCTAssertThrowsError(try doc.applying(.meeting(box: nil, text: paragraph), to: 0))
    }
}
