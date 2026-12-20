import AppKit
import XCTest

@testable import InkRelay
@testable import MantaKit

final class AutosaveTests: XCTestCase {
    @MainActor
    private func withNotebook(
        fastTimer: Bool = false,
        _ test: @MainActor (Workspace, URL, Notebook, UserDefaults) async throws -> Void
    ) async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Imported.note")
        let original = try Fixture.make(ink: true, ruled: true)
        try original.bytes.write(to: url)
        let workspace = Workspace(
            defaults: defaults, backups: directory.appendingPathComponent("Backups"),
            delay: { fastTimer ? .milliseconds(40) : .seconds($0) })
        defer {
            workspace.autosave.cancel()
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: directory)
        }
        workspace.open(url, addToRecents: false)
        try await test(workspace, url, original, defaults)
    }

    @MainActor
    func testLocalImportedPageSave() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let input = env["INKRELAY_SAMPLE"], let export = env["INKRELAY_SAVED_SAMPLE"] else {
            throw XCTSkip("Optional device fixture and a fresh output path")
        }
        // Exercise the real save path strictly on a disposable duplicate.
        let original = try Storage.read(URL(fileURLWithPath: input))
        let copy = URL(fileURLWithPath: export)
        try original.bytes.write(to: copy, options: .withoutOverwriting)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let w = Workspace(backups: folder)
        w.open(copy, addToRecents: false)
        w.navigate(w.count - 1)
        let session = try XCTUnwrap(w.writing)
        let lines = "• Review the schedule\n• Confirm the owners"
        session.view.insertText(lines, replacementRange: session.view.selectedRange())
        w.save()
        XCTAssertTrue(w.safeToClose)
        let saved = try Storage.read(copy)
        XCTAssertEqual(saved.header["FILE_ID"], original.header["FILE_ID"])
        XCTAssertEqual(try saved.page(w.number).boxes.last?.text, lines)
        XCTAssertEqual(try saved.page(0).main, try original.page(0).main)
        session.view.insertNewline(nil)
        session.view.insertText("Set a date", replacementRange: session.view.selectedRange())
        w.autosaveNow()
        XCTAssertEqual(try Storage.read(copy).page(w.number).boxes.last?.text, lines + "\n• Set a date")
        XCTAssertTrue(w.safeToClose)
        XCTAssertEqual(original.bytes, try Storage.read(URL(fileURLWithPath: input)).bytes)
    }

    @MainActor
    func testManualSaveUpdatesImportedFileAndPreservesSelection() async throws {
        try await withNotebook { w, url, original, _ in
            w.autosave.enabled = false
            let session = try XCTUnwrap(w.writing)
            let text = "• Agenda\n• Decisions\n• Owners"
            session.view.insertText(text, replacementRange: session.view.selectedRange())
            let range = (text as NSString).range(of: "Decisions")
            session.view.setSelectedRange(range)
            session.change { $0.bold = true }
            w.save()
            let saved = try Storage.read(url)
            XCTAssertEqual(saved.header["FILE_ID"], original.header["FILE_ID"])
            XCTAssertEqual(try saved.page(0).boxes.first?.text, text)
            XCTAssertEqual(try saved.page(1).main, try original.page(1).main)
            XCTAssertEqual(w.source, url)
            XCTAssertTrue(w.safeToClose)
            XCTAssertTrue(session === w.writing)
            XCTAssertEqual(session.view.selectedRange(), range)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: w.backups.path).count, 1)
            session.view.insertText("Actions", replacementRange: range)
            w.save()
            let reopened = try Storage.read(url).page(0)
            XCTAssertEqual(reopened.boxes.map(\.text), ["• Agenda\n• Actions\n• Owners"])
            XCTAssertFalse(w.conflict)
            XCTAssertTrue(w.safeToClose)
            w.save()
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: w.backups.path).count, 2)
        }
    }

    @MainActor
    func testTimerAndPreferences() async throws {
        try await withNotebook(fastTimer: true) { w, url, original, defaults in
            XCTAssertTrue(w.autosave.enabled)
            XCTAssertEqual(w.autosave.seconds, 30)
            let session = try XCTUnwrap(w.writing)
            session.view.insertText("First draft", replacementRange: session.view.selectedRange())
            w.autosave.enabled = false
            w.autosave.seconds = 60
            let next = Autosave(defaults: defaults)
            XCTAssertFalse(next.enabled)
            XCTAssertEqual(next.seconds, 60)
            try await Task.sleep(for: .milliseconds(120))
            XCTAssertEqual(try Storage.read(url).bytes, original.bytes)
            w.autosave.enabled = true
            for _ in 0..<60 where !w.safeToClose { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertTrue(w.safeToClose)
            XCTAssertEqual(try Storage.read(url).page(0).boxes.first?.text, "First draft")
            XCTAssertTrue(w.status.hasPrefix("Autosaved"))
            XCTAssertNil(w.message)
            XCTAssertTrue(w.writing === session)
        }
    }

    @MainActor
    func testRepeatedSavesAndStyleOnlyChange() async throws {
        try await withNotebook { w, url, original, _ in
            let session = try XCTUnwrap(w.writing)
            for character in ["A", "B", "C", "D"] {
                session.view.insertText(character, replacementRange: session.view.selectedRange())
                w.autosaveNow()
                XCTAssertTrue(w.safeToClose)
            }
            session.view.setSelectedRange(NSRange(location: 1, length: 2))
            session.change { $0.italic = true }
            XCTAssertTrue(w.hasDraft)
            w.autosaveNow()
            let saved = try Storage.read(url)
            let page = try saved.page(0)
            XCTAssertEqual(page.boxes.count, 1)
            let box = try XCTUnwrap(page.boxes.first)
            XCTAssertEqual(box.text, "ABCD")
            let restored = TypeRun.restore(box.text, size: 14, style: page.styles(for: box.id))
            XCTAssertTrue(TypeRun(restored.attributes(at: 1, effectiveRange: nil)).italic)
            let backups = try FileManager.default.contentsOfDirectory(
                at: w.backups, includingPropertiesForKeys: nil)
            XCTAssertEqual(backups.count, 2)
            XCTAssertTrue(try backups.contains { try Data(contentsOf: $0) == original.bytes })
            w.autosaveNow()
            XCTAssertEqual(try Storage.read(url).bytes, saved.bytes)
            session.view.selectAll(nil)
            session.view.deleteBackward(nil)
            w.autosaveNow()
            XCTAssertTrue(try Storage.read(url).page(0).boxes.isEmpty)
        }
    }

    @MainActor
    func testInPlaceSyncWithUnchangedSizeAndDate() async throws {
        try await withNotebook { w, url, original, _ in
            let date = try XCTUnwrap(
                url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            var updated = original.bytes
            let range = try XCTUnwrap(updated.range(of: Data("FUTURETAG:preserve".utf8)))
            updated.replaceSubrange(range, with: Data("FUTURETAG:external".utf8))
            XCTAssertEqual(updated.count, original.bytes.count)
            func writeInPlace(_ bytes: Data) throws {
                let handle = try FileHandle(forWritingTo: url)
                try handle.write(contentsOf: bytes)
                try handle.close()
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            }
            try writeInPlace(updated)
            w.observeFile(verifyContents: true)
            XCTAssertEqual(w.snapshot?.note.bytes, updated)
            let session = try XCTUnwrap(w.writing)
            session.view.insertText("Local draft", replacementRange: session.view.selectedRange())
            try writeInPlace(original.bytes)
            w.observeFile(verifyContents: true)
            XCTAssertTrue(w.conflict)
            XCTAssertEqual(w.draft, "Local draft")
            w.autosaveNow()
            XCTAssertEqual(try Storage.read(url).bytes, original.bytes)
        }
    }

    @MainActor
    func testSameTimestampConflictRetainsLiveDraft() async throws {
        try await withNotebook { w, url, original, _ in
            let session = try XCTUnwrap(w.writing)
            session.view.insertText("Local changes", replacementRange: session.view.selectedRange())
            let date = try XCTUnwrap(
                url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            let remote = try original.addingPage()
            try remote.bytes.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            w.autosaveNow()
            XCTAssertTrue(w.conflict)
            XCTAssertEqual(w.draft, "Local changes")
            XCTAssertTrue(session === w.writing)
            XCTAssertNil(w.message)
            XCTAssertFalse(w.safeToClose)
            w.autosaveNow()
            XCTAssertEqual(try Storage.read(url).bytes, remote.bytes)
        }
    }

    @MainActor
    func testMixedPageProtectsInkBeforeSelection() async throws {
        try await withNotebook { w, _, _, _ in
            let session = try XCTUnwrap(w.writing)
            session.view.insertText("Keep me editable", replacementRange: session.view.selectedRange())
            w.autosaveNow()
            w.switchTo(.ink)
            XCTAssertTrue(w.inkProtected)
            let start = CGPoint(x: 100, y: 100)
            let end = CGPoint(x: 230, y: 230)
            w.select(start: start, end: end)
            XCTAssertNil(w.selection)
            XCTAssertTrue(w.safeToClose)
            XCTAssertNil(w.message)
            w.navigate(1)
            XCTAssertFalse(w.inkProtected)
            w.select(start: start, end: end)
            XCTAssertNotNil(w.selection)
            w.navigate(0)
            XCTAssertTrue(w.inkProtected)
            w.switchTo(.text)
            XCTAssertFalse(w.inkProtected)
            XCTAssertEqual(w.draft, "Keep me editable")
        }
    }

    @MainActor
    func testAutosaveAfterPageChangeAndInkSafety() async throws {
        try await withNotebook { w, url, original, _ in
            w.switchTo(.ink)
            w.apply(.erase(try Region(100, 100, 130, 130)))
            XCTAssertTrue(w.needsInkConfirmation)
            w.autosaveNow()
            XCTAssertEqual(try Storage.read(url).bytes, original.bytes)
            w.undo()
            w.switchTo(.text)
            let session = try XCTUnwrap(w.writing)
            session.view.insertText("Keep this", replacementRange: session.view.selectedRange())
            w.addPage()
            w.autosaveNow()
            let saved = try Storage.read(url)
            XCTAssertEqual(saved.pageCount, 3)
            XCTAssertEqual(try saved.page(0).boxes.first?.text, "Keep this")
            XCTAssertEqual(w.number, 2)
            XCTAssertTrue(w.safeToClose)
        }
    }

    @MainActor
    func testOverflowAndUntitledMeetingNeverPromptDuringAutosave() async throws {
        try await withNotebook { w, url, original, _ in
            w.autoContinue = false
            let session = try XCTUnwrap(w.writing)
            session.view.insertText(
                String(repeating: "Line\n", count: 60), replacementRange: session.view.selectedRange())
            w.autosaveNow()
            XCTAssertNotNil(w.autosaveError)
            XCTAssertNil(w.message)
            XCTAssertTrue(w.hasDraft)
            XCTAssertEqual(try Storage.read(url).bytes, original.bytes)
            let fresh = Workspace()
            fresh.newMeeting()
            let text = try XCTUnwrap(fresh.writing)
            text.view.insertText("Untitled", replacementRange: text.view.selectedRange())
            fresh.autosaveNow()
            XCTAssertTrue(fresh.hasDraft)
            XCTAssertNil(fresh.source)
            XCTAssertNil(fresh.message)
        }
    }
}
