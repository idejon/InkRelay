import XCTest

@testable import InkRelay
@testable import MantaKit

final class LaunchTests: XCTestCase {
    @MainActor
    private func fixture(_ run: (UserDefaults, URL, URL, Notebook) throws -> Void) throws {
        let name = "InkRelay-launch-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("First meeting.note")
        let note = try Notebook.newMeeting().addingPage().addingPage()
        try note.bytes.write(to: url)
        try run(defaults, folder.appendingPathComponent("InkRelay/Startup.json"), url, note)
    }

    @MainActor
    func testRelaunchReadsLatestAutosaveAndPageWithoutWriting() async throws {
        try fixture { defaults, startup, url, original in
            let backups = url.deletingLastPathComponent().appendingPathComponent("Backups")
            let first = Workspace(defaults: defaults, backups: backups, startupFile: startup)
            XCTAssertTrue(first.reopenLastNote)
            first.open(url, addToRecents: false)
            first.navigate(2)
            let session = try XCTUnwrap(first.writing)
            session.view.insertText("Status review", replacementRange: session.view.selectedRange())
            first.autosaveNow()
            XCTAssertTrue(first.safeToClose)
            let saved = try Storage.read(url)
            XCTAssertNotEqual(saved.bytes, original.bytes)
            let next = Workspace(defaults: defaults, backups: backups, startupFile: startup)
            next.restoreAtLaunch {
                XCTFail("Unexpected recent document lookup")
                return nil
            }
            XCTAssertEqual(next.number, 2)
            XCTAssertEqual(next.source?.resolvingSymlinksInPath().path, url.resolvingSymlinksInPath().path)
            XCTAssertEqual(next.page?.boxes.first?.text, "Status review")
            XCTAssertTrue(next.safeToClose)
            XCTAssertFalse(next.canUndo)
            next.autosaveNow()
            XCTAssertEqual(try Storage.read(url).bytes, saved.bytes)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backups.path).count, 1)
        }
    }

    @MainActor
    func testSyncCanShortenNotebookWhileClosed() async throws {
        try fixture { defaults, startup, url, original in
            let first = Workspace(defaults: defaults, startupFile: startup)
            first.open(url, addToRecents: false)
            first.navigate(2)
            let shorter = try original.deletingPage(at: 2)
            try shorter.bytes.write(to: url, options: .atomic)
            let next = Workspace(defaults: defaults, startupFile: startup)
            next.restoreAtLaunch { nil }
            XCTAssertEqual(next.count, 2)
            XCTAssertEqual(next.number, 1)
            XCTAssertEqual(next.snapshot?.note.bytes, shorter.bytes)
        }
    }

    @MainActor
    func testMissingCorruptAndReplacedFilesDoNotOpenOrLoop() async throws {
        try fixture { defaults, startup, url, original in
            for data: Data? in [nil, Data("damaged".utf8), try original.withNewIdentity().bytes] {
                try original.bytes.write(to: url)
                Workspace(defaults: defaults, startupFile: startup).open(url, addToRecents: false)
                try FileManager.default.removeItem(at: url)
                try data?.write(to: url)
                let next = Workspace(defaults: defaults, startupFile: startup)
                next.restoreAtLaunch {
                    XCTFail("Should not open another file")
                    return url
                }
                XCTAssertTrue(next.restoreFailed)
                XCTAssertNil(next.source)
                XCTAssertNil(next.snapshot)
                XCTAssertNil(next.message)
                XCTAssertEqual(try? Data(contentsOf: url), data)
                let again = Workspace(defaults: defaults, startupFile: startup)
                again.restoreAtLaunch {
                    XCTFail("Must not retry after failure")
                    return url
                }
                XCTAssertFalse(again.restoreFailed)
                XCTAssertNil(again.source)
            }
        }
    }

    @MainActor
    func testExplicitOpenAndNewMeetingWinOverRestoration() async throws {
        try fixture { defaults, startup, url, original in
            let other = url.deletingLastPathComponent().appendingPathComponent("Other.note")
            try Storage.export(original, to: other)
            let first = Workspace(defaults: defaults, startupFile: startup)
            first.open(url, addToRecents: false)
            let finder = Workspace(defaults: defaults, startupFile: startup)
            finder.open(other, addToRecents: false)
            finder.restoreAtLaunch { url }
            XCTAssertEqual(finder.source, other)
            let fresh = Workspace(defaults: defaults, startupFile: startup)
            fresh.newMeeting()
            fresh.restoreAtLaunch { url }
            XCTAssertNil(fresh.source)
            XCTAssertTrue(fresh.meeting)
            let failed = Workspace(defaults: defaults, startupFile: startup)
            failed.open(other.appendingPathExtension("missing"), addToRecents: false)
            failed.restoreAtLaunch { url }
            XCTAssertNil(failed.source)
            XCTAssertNotNil(failed.message)
            let next = Workspace(defaults: defaults, startupFile: startup)
            next.restoreAtLaunch { nil }
            XCTAssertEqual(next.source?.resolvingSymlinksInPath().path, other.resolvingSymlinksInPath().path)
        }
    }

    @MainActor
    func testSaveFirstMeetingAndExportCopyHaveDifferentLaunchBehavior() async throws {
        try fixture { defaults, startup, url, _ in
            let first = Workspace(defaults: defaults, startupFile: startup)
            first.open(url, addToRecents: false)
            first.newMeeting()
            first.addPage()
            let destination = url.deletingLastPathComponent().appendingPathComponent("New.note")
            let copy = url.deletingLastPathComponent().appendingPathComponent("Copy.note")
            try first.writeExport(to: destination, addToRecents: false)
            try first.writeExport(to: copy, addToRecents: false)
            let next = Workspace(defaults: defaults, startupFile: startup)
            next.restoreAtLaunch { copy }
            XCTAssertEqual(
                next.source?.resolvingSymlinksInPath().path, destination.resolvingSymlinksInPath().path)
            XCTAssertEqual(next.number, 1)
            XCTAssertEqual(next.snapshot?.note.fileID, try Storage.read(destination).fileID)
            XCTAssertNotEqual(next.snapshot?.note.fileID, try Storage.read(copy).fileID)
        }
    }

    @MainActor
    func testUpgradeUsesRecentOnlyOnceAndOptOutClearsLocation() async throws {
        try fixture { defaults, startup, url, _ in
            let first = Workspace(defaults: defaults, startupFile: startup)
            first.restoreAtLaunch { url }
            XCTAssertEqual(first.source, url)
            first.reopenLastNote = false
            first.navigate(2)
            let second = Workspace(defaults: defaults, startupFile: startup)
            XCTAssertFalse(second.reopenLastNote)
            second.restoreAtLaunch {
                XCTFail("Disabled")
                return url
            }
            XCTAssertNil(second.source)
            second.reopenLastNote = true
            let third = Workspace(defaults: defaults, startupFile: startup)
            third.restoreAtLaunch {
                XCTFail("Do not resurrect cleared history")
                return url
            }
            XCTAssertNil(third.source)
            third.open(url, addToRecents: false)
            third.forgetNoteFolder()
            third.navigate(2)
            let last = Workspace(defaults: defaults, startupFile: startup)
            last.restoreAtLaunch { url }
            XCTAssertNil(last.source)
        }
    }

    @MainActor
    func testInvalidHistoryCannotExposeAnotherNotebook() async throws {
        try fixture { defaults, startup, url, _ in
            try FileManager.default.createDirectory(
                at: startup.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("broken".utf8).write(to: startup)
            let editor = Workspace(defaults: defaults, startupFile: startup)
            editor.restoreAtLaunch {
                XCTFail("Damaged settings must fail closed")
                return url
            }
            XCTAssertNil(editor.source)
            XCTAssertFalse(editor.reopenLastNote)
            editor.open(url, addToRecents: false)
            editor.reopenLastNote = true
            let next = Workspace(defaults: defaults, startupFile: startup)
            next.restoreAtLaunch { nil }
            XCTAssertEqual(next.source?.resolvingSymlinksInPath().path, url.resolvingSymlinksInPath().path)
        }
    }

    @MainActor
    func testLaunchHistoryWriteFailureLeavesDocumentOpen() async throws {
        try fixture { defaults, startup, url, original in
            let editor = Workspace(defaults: defaults, startupFile: startup)
            try Data().write(to: startup.deletingLastPathComponent())
            editor.open(url, addToRecents: false)
            XCTAssertNotNil(editor.message)
            XCTAssertEqual(editor.snapshot?.note.bytes, original.bytes)
            XCTAssertTrue(editor.safeToClose)
            XCTAssertEqual(try Data(contentsOf: url), original.bytes)
        }
    }
}
