import SwiftUI
import XCTest

@testable import InkRelay
@testable import MantaKit

final class ContinuationTests: XCTestCase {
    @MainActor
    func testContinuationRoundTrip() async throws {
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("List.note")
        let original = try Fixture.make(ruled: true)
        try original.bytes.write(to: url)
        let w = Workspace(defaults: try XCTUnwrap(UserDefaults(suiteName: id)), backups: directory)
        w.open(url, addToRecents: false)
        XCTAssertTrue(w.autoContinue)
        let session = try XCTUnwrap(w.writing)
        session.change { $0.bold = true }
        let text = (1...64).map { "\($0). Review café budget" }.joined(separator: "\n")
        session.view.insertText(text, replacementRange: session.view.selectedRange())
        // Saving before the queued continuation runs must produce the same result.
        w.autosaveNow()
        XCTAssertNil(w.autosaveError)
        XCTAssertTrue(w.safeToClose)
        let saved = try Storage.read(url)
        XCTAssertGreaterThan(saved.pageCount, 3)
        XCTAssertEqual(saved.fileID, original.fileID)
        let last = saved.pageCount - 1
        XCTAssertEqual(w.number, last - 1)
        XCTAssertEqual(try saved.page(last).metadata.bytes, try original.page(1).metadata.bytes)
        XCTAssertEqual(try saved.page(last).main, try original.page(1).main)
        var sections = [String]()
        for i in 0..<last {
            XCTAssertEqual(try saved.template(on: i), try original.template(on: 0))
            let page = try saved.page(i)
            let box = try XCTUnwrap(page.boxes.first)
            XCTAssertEqual(page.boxes.count, 1)
            XCTAssertLessThanOrEqual(box.region.y + box.region.height, Canvas.height)
            let value = TypeRun.restore(box.text, size: 14, style: page.styles(for: box.id))
            XCTAssertTrue(TypeRun(value.attributes(at: 0, effectiveRange: nil)).bold)
            sections.append(box.text)
        }
        XCTAssertEqual(sections.joined(separator: "\n"), text)
        if let path = ProcessInfo.processInfo.environment["INKRELAY_CONTINUATION"] {
            try saved.bytes.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        w.undo()
        XCTAssertEqual(w.snapshot?.note.bytes, original.bytes)
        XCTAssertEqual(w.number, 0)
        w.redo()
        XCTAssertEqual(w.snapshot?.note.bytes, saved.bytes)
        XCTAssertEqual(w.number, last - 1)
        w.writing?.view.insertNewline(nil)
        XCTAssertTrue(w.draft.hasSuffix("\n65. "))
        w.autosave.cancel()
    }

    @MainActor
    func testAutomaticContinuationPreservesUnsavedPrefixOnUndo() async throws {
        let w = Workspace(defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        w.newMeeting()
        let session = try XCTUnwrap(w.writing)
        session.view.insertText("Agenda", replacementRange: session.view.selectedRange())
        let rest = String(repeating: "\n• Review the timeline", count: 56)
        session.view.insertText(rest, replacementRange: session.view.selectedRange())
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertGreaterThan(w.count, 1)
        XCTAssertEqual(w.number, w.count - 1)
        XCTAssertFalse(w.hasDraft)
        let after = try XCTUnwrap(w.snapshot?.note.bytes)
        w.undo()
        XCTAssertEqual(w.count, 1)
        XCTAssertEqual(w.draft, "Agenda")
        w.redo()
        XCTAssertEqual(w.snapshot?.note.bytes, after)
        XCTAssertTrue(w.draft.hasSuffix("• Review the timeline"))
    }

    @MainActor
    func testTrailingReturnOnLastLine() async throws {
        let attrs = TypeRun.body().attributes
        let line = NSAttributedString(string: "Topic", attributes: attrs)
        let h = MeetingLayout.height(line, width: 1000)
        let anchor = try Region(112, Canvas.height - h, 1000, h)
        let newline = NSAttributedString(string: "Topic\n", attributes: attrs)
        let (head, tail) = try PageContinuation.split(newline, at: anchor)
        XCTAssertEqual(head.string, "Topic")
        XCTAssertEqual(tail?.length, 0)
    }

    @MainActor
    func testWrappedUnicodeParagraph() async throws {
        let attrs = TypeRun.body().attributes
        let h = MeetingLayout.height(NSAttributedString(string: "🌱 résumé", attributes: attrs), width: 1000)
        let anchor = try Region(112, Canvas.height - h, 1000, h)
        let text = String(repeating: "Cafe\u{301} 🌱 résumé ", count: 80)
        let (first, rest) = try PageContinuation.split(
            NSAttributedString(string: text, attributes: attrs), at: anchor)
        XCTAssertTrue(text.hasPrefix(first.string))
        XCTAssertEqual(first.string + (try XCTUnwrap(rest)).string, text)
        XCTAssertLessThanOrEqual(MeetingLayout.height(first, width: anchor.width), h)
    }

    @MainActor
    func testOptOutAndManualContinuation() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let w = Workspace(defaults: defaults)
        w.autoContinue = false
        XCTAssertFalse(Workspace(defaults: defaults).autoContinue)
        w.newMeeting()
        let session = try XCTUnwrap(w.writing)
        session.view.insertText(
            String(repeating: "One line\n", count: 52), replacementRange: session.view.selectedRange())
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(w.count, 1)
        XCTAssertTrue(w.hasDraft)
        w.continueOnNewPage()
        XCTAssertGreaterThan(w.count, 1)
        XCTAssertFalse(w.hasDraft)
        XCTAssertNil(w.message)
    }

    @MainActor
    func testReturnMovesKeyboardFocusAndContinuesNumbering() async throws {
        let w = Workspace(defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        w.newMeeting()
        let host = NSHostingView(rootView: Editor(model: w).frame(width: 1080, height: 740))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let point = CGPoint(x: 120, y: 2450)
        w.select(start: point, end: point)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(220))
        let initial = try XCTUnwrap(window.firstResponder as? MeetingView)
        initial.insertText("1. Review", replacementRange: initial.selectedRange())
        initial.insertNewline(nil)
        for _ in 0..<50 {
            if w.number == 1, window.firstResponder === w.writing?.view { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(w.count, 2)
        XCTAssertEqual(w.draft, "2. ")
        let active = try XCTUnwrap(window.firstResponder as? MeetingView)
        XCTAssertFalse(initial === active)
        XCTAssertTrue(w.writing?.view === active)
        active.insertText("Decide", replacementRange: active.selectedRange())
        XCTAssertEqual(w.draft, "2. Decide")
        XCTAssertEqual(try w.snapshot?.note.page(0).boxes.first?.text, "1. Review")
    }

    @MainActor
    func testSelectionAndFailedContinuationPreserveDraft() async throws {
        let w = Workspace(defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        w.newMeeting()
        let session = try XCTUnwrap(w.writing)
        let original = w.snapshot?.note.bytes
        let lines = String(repeating: "Meeting\n", count: 60)
        session.view.insertText(lines, replacementRange: session.view.selectedRange())
        session.view.setSelectedRange(NSRange(location: 0, length: 3))
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(w.count, 1)
        XCTAssertTrue(w.hasDraft)
        // A failure after laying out a valid first page must leave no inserted pages.
        let invalid = lines + "invalid\u{0}text"
        session.view.insertText(invalid, replacementRange: NSRange(location: 0, length: lines.utf16.count))
        w.continueOnNewPage()
        XCTAssertNotNil(w.message)
        XCTAssertEqual(w.snapshot?.note.bytes, original)
        XCTAssertEqual(w.draft, invalid)
        XCTAssertTrue(w.writing === session)
    }

    @MainActor
    func testRepeatedContinuationAfterInPlaceSaves() async throws {
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Review.note")
        let w = Workspace(
            defaults: try XCTUnwrap(UserDefaults(suiteName: id)),
            backups: folder.appendingPathComponent("backups"))
        w.newMeeting()
        try w.writeExport(to: url, addToRecents: false)
        let fileID = try Storage.read(url).fileID
        w.writing?.lines(.list(.numbers))
        var expected = [String]()
        for n in 1...85 {
            let view = try XCTUnwrap(w.writing?.view)
            let item = "Review item \(n)"
            view.insertText(item, replacementRange: view.selectedRange())
            expected.append("\(n). " + item)
            if n < 85 { view.insertNewline(nil) }
            if n.isMultiple(of: 10) || w.writing?.overflows == true { w.autosaveNow() }
            XCTAssertNil(w.autosaveError)
        }
        w.save()
        XCTAssertTrue(w.safeToClose)
        let note = try Storage.read(url)
        XCTAssertEqual(note.fileID, fileID)
        XCTAssertGreaterThanOrEqual(note.pageCount, 3)
        let pages = try (0..<note.pageCount).map { try XCTUnwrap(note.page($0).boxes.first?.text) }
        XCTAssertEqual(pages.joined(separator: "\n"), expected.joined(separator: "\n"))
    }

    @MainActor
    func testDeviceRewriteWithoutMacStylesPreservesInkOnAutosave() async throws {
        // Model a Manta rewriting TOTALPATH with text and two opaque records.
        // All bytes are synthetic. The fixture also has ink above the text.
        let text = NSAttributedString(
            string: "42. Done\n43. Review", attributes: TypeRun.body().attributes)
        let block = try MeetingLayout.render(text, at: Region(112, 300, 1696, 100))
        let note = try Fixture.make().applying(.meeting(box: nil, text: block), to: 0)
        let first = try note.page(0)
        var paths = first.paths
        let ink = [Data([1, 2, 3]), Data([4, 5, 6])]
        paths.records.append(contentsOf: ink)
        var data = note.bytes
        var metadata = first.metadata
        var footer = note.footer
        metadata["TOTALPATH"] = String(data.add(paths.bytes))
        footer["PAGE1"] = String(data.add(metadata.bytes))
        data.finish(footer)
        let returned = try Notebook(data)
        let before = try returned.page(0)
        XCTAssertNil(before.styles(for: 0))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Returned.note")
        try data.write(to: url)
        let w = Workspace(
            defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)),
            backups: folder.appendingPathComponent("Backups"))
        w.open(url, addToRecents: false)
        let point = CGPoint(x: 120, y: 320)
        w.select(start: point, end: point)
        let view = try XCTUnwrap(w.writing?.view)
        XCTAssertEqual(view.string, text.string)
        view.insertText("Confirm", replacementRange: (view.string as NSString).range(of: "Review"))
        w.autosaveNow()
        XCTAssertTrue(w.safeToClose, w.autosaveError ?? "")
        let saved = try Storage.read(url)
        let after = try saved.page(0)
        XCTAssertEqual(saved.fileID, returned.fileID)
        XCTAssertEqual(after.boxes.map(\.text), ["42. Done\n43. Confirm"])
        XCTAssertEqual(Array(after.paths.records.dropFirst()), ink)
        XCTAssertEqual(try saved.page(1).metadata.bytes, try returned.page(1).metadata.bytes)
        var pixels = after.main
        try XCTUnwrap(after.boxes.first).region.clear(&pixels)
        XCTAssertTrue(pixels == (try Fixture.make().page(0).main))
    }
}
