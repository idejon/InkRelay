import XCTest

@testable import InkRelay
@testable import MantaKit

final class RecoveryTests: XCTestCase {
    @MainActor
    private func fixture(_ run: @MainActor (URL, @MainActor () -> Workspace) async throws -> Void)
        async throws
    {
        let id = UUID().uuidString
        let defaults = ScratchDefaults()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await run(folder) {
            Workspace(
                defaults: defaults, backups: folder.appendingPathComponent("Backups"),
                startupFile: folder.appendingPathComponent("Startup.json"), recoveryDelay: .milliseconds(30))
        }
    }

    @MainActor
    func testRepeatedSavesStayBoundedAndReopen() async throws {
        try await fixture { folder, make in
            let url = folder.appendingPathComponent("Weekly review.note")
            let original = try Fixture.make(ruled: true)
            try original.bytes.write(to: url)
            let editor = make()
            editor.open(url, addToRecents: false)
            let session = try XCTUnwrap(editor.writing)
            var previous = original.bytes
            for _ in 0..<20 {
                previous = try Data(contentsOf: url)
                session.view.insertText("Review ", replacementRange: session.view.selectedRange())
                editor.autosaveNow()
                XCTAssertTrue(editor.safeToClose)
            }
            let saved = try Storage.read(url)
            let single = try original.applying(
                .meeting(box: nil, text: MeetingLayout.render(session.content, at: session.anchor)), to: 0)
            XCTAssertLessThanOrEqual(saved.bytes.count, single.bytes.count + 1024)
            XCTAssertEqual(try saved.page(0).main, try single.page(0).main)
            XCTAssertEqual(try saved.page(0).boxes.first?.text, String(repeating: "Review ", count: 20))
            XCTAssertEqual(try saved.page(1).metadata.bytes, try original.page(1).metadata.bytes)
            XCTAssertTrue(saved.bytes.starts(with: original.bytes))
            let entries = try ArchiveEntry.backups(in: editor.backups)
            XCTAssertEqual(entries.count, 2)
            XCTAssertTrue(entries.allSatisfy { $0.title == "Weekly review" })
            let versions = try entries.map { try Data(contentsOf: $0.file) }
            XCTAssertTrue(versions.contains(previous))
            XCTAssertTrue(versions.contains(original.bytes))
            let entry = try XCTUnwrap(entries.first { (try? Data(contentsOf: $0.file)) == previous })
            try editor.restoreCopy(entry, pageIndex: 0)
            XCTAssertNil(editor.source)
            XCTAssertTrue(editor.changed)
            XCTAssertEqual(editor.snapshot?.note.bytes, previous)
            let copy = folder.appendingPathComponent("Recovered.note")
            try editor.writeExport(to: copy, addToRecents: false)
            XCTAssertNotEqual(try Storage.read(copy).fileID, original.fileID)
            XCTAssertEqual(try Storage.read(url).bytes, saved.bytes)
            XCTAssertEqual(try Storage.read(entry.file).bytes, previous)
        }
    }

    @MainActor
    func testLongMeetingMatchesASingleSave() async throws {
        try await fixture { folder, make in
            let url = folder.appendingPathComponent("Synthetic.note")
            var original = try Notebook.newMeeting()
            for _ in 1..<50 { original = try original.addingPage() }
            try original.bytes.write(to: url)
            let editor = make()
            editor.open(url, addToRecents: false)
            editor.navigate(49)
            let session = try XCTUnwrap(editor.writing)
            let words = ["Agenda ", "actions ", "follow-up ", "planning ", "update ", "review "]
            for index in 0..<120 {
                session.view.insertText(
                    words[index % words.count], replacementRange: session.view.selectedRange())
                editor.autosaveNow()
                guard editor.safeToClose else { return XCTFail(editor.saveStatus) }
            }
            let saved = try Storage.read(url)
            let rendered = try MeetingLayout.render(session.content, at: session.anchor)
            let single = try original.applying(.meeting(box: nil, text: rendered), to: 49)
            XCTAssertEqual(saved.pageCount, 50)
            XCTAssertEqual(try saved.page(49).boxes.first?.text, String(repeating: words.joined(), count: 20))
            XCTAssertEqual(try saved.page(49).main, try single.page(49).main)
            XCTAssertLessThanOrEqual(saved.bytes.count, single.bytes.count + 1024)
            XCTAssertEqual(try ArchiveEntry.backups(in: editor.backups).count, 2)
            print(
                "50 pages, 120 saves. Initial bytes", original.bytes.count, "Final bytes", saved.bytes.count,
                "Single save bytes", single.bytes.count)
        }
    }

    func testCoalescingStopsAtStructuralAndPageBoundaries() throws {
        let source = try Fixture.make(ruled: true)
        let position = try Region(300, 400, 900, 80)
        let first = try source.applying(.insert(position, "One"), to: 0)
        let second = try first.applying(.insert(position, "Two"), to: 1)
        let shortened = try second.applying(.replace(box: 0, text: "B"), to: 1)
        XCTAssertTrue(shortened.bytes.starts(with: first.bytes))
        let changed = try shortened.changingTemplate(on: 1, to: .white)
        let edit = try changed.applying(.replace(box: 0, text: "C"), to: 1)
        XCTAssertTrue(edit.bytes.starts(with: changed.bytes))
        let inserted = try edit.insertingPage(at: 1)
        let next = try inserted.applying(.insert(position, "New"), to: 1)
        XCTAssertTrue(next.bytes.starts(with: inserted.bytes))
        let reopened = try Notebook(next.bytes).applying(.replace(box: 0, text: "D"), to: 1)
        XCTAssertTrue(reopened.bytes.starts(with: next.bytes))
        XCTAssertEqual(try (0..<3).map { try reopened.page($0).boxes[0].text }, ["One", "D", "C"])
        XCTAssertEqual(try reopened.template(on: 2), .white)
    }

    @MainActor
    func testUntitledCrashRecoveryPreservesPageAndStyledDraft() async throws {
        try await fixture { folder, make in
            let first = make()
            first.newMeeting()
            first.addPage()
            let session = try XCTUnwrap(first.writing)
            session.view.insertText("Board meeting", replacementRange: session.view.selectedRange())
            session.view.selectAll(nil)
            session.change { $0.bold = true }
            // The draft is written a moment after the first edit. Wait for the
            // draft and not for a fixed time, which a slow runner can exceed.
            let drafts = DraftStore(root: try XCTUnwrap(first.recovery).root)
            var waits = 0
            while try drafts.pending().isEmpty, waits < 200 {
                try await Task.sleep(for: .milliseconds(25))
                waits += 1
            }
            let second = make()
            second.restoreAtLaunch { nil }
            XCTAssertTrue(second.showingArchive)
            let draft = try XCTUnwrap(second.recovery?.pending().first)
            XCTAssertEqual(draft.draft?.text?.string, "Board meeting")
            XCTAssertTrue(try first.recovery?.pending().isEmpty == true)
            try second.restoreCopy(draft, pageIndex: 0)
            XCTAssertTrue(second.meeting)
            XCTAssertTrue(second.hasDraft)
            XCTAssertEqual(second.number, 1)
            XCTAssertEqual(second.draft, "Board meeting")
            let recovered = try XCTUnwrap(second.writing)
            XCTAssertTrue(TypeRun(recovered.content.attributes(at: 0, effectiveRange: nil)).bold)
            second.checkpointDraft()
            XCTAssertEqual(try make().recovery?.pending().first?.file, draft.file)
            XCTAssertTrue(second.finishWriting())
            let saved = folder.appendingPathComponent("Meeting.note")
            try second.writeExport(to: saved, addToRecents: false)
            XCTAssertEqual(try Storage.read(saved).page(1).boxes.first?.text, "Board meeting")
            XCTAssertTrue(try make().recovery?.pending().isEmpty == true)
        }
    }

    @MainActor
    func testConflictAndRestorationNeverOverwriteRemoteChanges() async throws {
        try await fixture { folder, make in
            let url = folder.appendingPathComponent("Meeting.note")
            let original = try Fixture.make(ink: false)
            try original.bytes.write(to: url)
            let editor = make()
            editor.open(url, addToRecents: false)
            let session = try XCTUnwrap(editor.writing)
            session.view.insertText("Local", replacementRange: session.view.selectedRange())
            let stamp = try XCTUnwrap(
                url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            let remote = try original.addingPage()
            try remote.bytes.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
            editor.observeFile()
            XCTAssertTrue(editor.conflict)
            editor.checkpointDraft()
            let next = make()
            next.restoreAtLaunch { nil }
            XCTAssertEqual(next.count, 3)
            let record = try XCTUnwrap(next.recovery?.pending().first)
            try next.restoreCopy(record, pageIndex: 0)
            XCTAssertEqual(next.count, 2)
            XCTAssertEqual(next.draft, "Local")
            XCTAssertNil(next.source)
            next.autosaveNow()
            XCTAssertEqual(try Data(contentsOf: url), remote.bytes)
            next.clearRecovery()
            XCTAssertTrue(try make().recovery?.pending().isEmpty == true)
        }
    }

    @MainActor
    func testSaveProtectsEditsMadeSinceTheLastCheckpoint() async throws {
        try await fixture { folder, make in
            let url = folder.appendingPathComponent("Review.note")
            let original = try Notebook.newMeeting()
            try original.bytes.write(to: url)
            let editor = make()
            editor.open(url, addToRecents: false)
            let session = try XCTUnwrap(editor.writing)
            let view = session.view
            view.insertText("Initial draft", replacementRange: view.selectedRange())
            editor.checkpointDraft()
            let reader = make()
            let first = try XCTUnwrap(reader.recovery?.pending().first)
            // Block the backup before the next timer tick.
            try Data().write(to: editor.backups)
            for automatic in [false, true] {
                let text = automatic ? "Autosave edit" : "Manual edit"
                view.selectAll(nil)
                view.insertText(text, replacementRange: view.selectedRange())
                if automatic { editor.autosaveNow() } else { editor.save() }
                XCTAssertNotNil(editor.autosaveError)
                let entry = try XCTUnwrap(reader.recovery?.pending().first)
                XCTAssertEqual(entry.file, first.file)
                XCTAssertEqual(entry.draft?.text?.string, text)
                XCTAssertTrue(try Data(contentsOf: url) == original.bytes)
            }
        }
    }

    @MainActor
    func testFailedFirstSaveRecoversWithoutWaitingForTimer() async throws {
        try await fixture { folder, make in
            let editor = make()
            editor.newMeeting()
            let view = try XCTUnwrap(editor.writing?.view)
            view.insertText("Action items", replacementRange: view.selectedRange())
            XCTAssertTrue(editor.finishWriting())
            let destination = folder.appendingPathComponent("Taken.note")
            try Data([7]).write(to: destination)
            XCTAssertThrowsError(try editor.writeExport(to: destination, addToRecents: false))
            XCTAssertEqual(try Data(contentsOf: destination), Data([7]))
            let reader = make()
            let entry = try XCTUnwrap(reader.recovery?.pending().first)
            try reader.restoreCopy(entry, pageIndex: 0)
            XCTAssertNil(reader.source)
            XCTAssertEqual(reader.page?.boxes.first?.text, "Action items")
            reader.clearRecovery()
            XCTAssertTrue(try make().recovery?.pending().isEmpty == true)
        }
    }

    @MainActor
    func testInterruptedCleanupDoesNotOfferAnUnusableDraft() async throws {
        try await fixture { folder, make in
            let editor = make()
            editor.newMeeting()
            let view = try XCTUnwrap(editor.writing?.view)
            view.insertText("Review", replacementRange: view.selectedRange())
            editor.checkpointDraft()
            let reader = make()
            let entry = try XCTUnwrap(reader.recovery?.pending().first)
            let outside = folder.appendingPathComponent("Elsewhere.note")
            try FileManager.default.moveItem(at: entry.file, to: outside)
            XCTAssertTrue(try reader.recovery?.pending().isEmpty == true)
            try FileManager.default.createSymbolicLink(at: entry.file, withDestinationURL: outside)
            reader.restoreAtLaunch { nil }
            XCTAssertFalse(reader.showingArchive)
            XCTAssertThrowsError(try reader.restoreCopy(entry, pageIndex: 0))
            XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        }
    }

    @MainActor
    func testFailedSaveKeepsRecoveryAndSuccessfulSaveClearsIt() async throws {
        try await fixture { folder, make in
            let original = try Notebook.newMeeting()
            let url = folder.appendingPathComponent("Local.note")
            try original.bytes.write(to: url)
            let editor = make()
            editor.open(url, addToRecents: false)
            let session = try XCTUnwrap(editor.writing)
            session.view.insertText("Keep this", replacementRange: session.view.selectedRange())
            editor.checkpointDraft()
            try Data().write(to: editor.backups)
            editor.autosaveNow()
            XCTAssertNotNil(editor.autosaveError)
            XCTAssertEqual(try make().recovery?.pending().count, 1)
            XCTAssertEqual(try Storage.read(url).bytes, original.bytes)
            try FileManager.default.removeItem(at: editor.backups)
            editor.autosaveNow()
            XCTAssertTrue(try make().recovery?.pending().isEmpty == true)
            XCTAssertEqual(try Storage.read(url).page(0).boxes.first?.text, "Keep this")
        }
    }

    @MainActor
    func testInkWarningSurvivesRecoveryAndDiscardOnlyRemovesDraft() async throws {
        try await fixture { folder, make in
            let url = folder.appendingPathComponent("Ink.note")
            let original = try Fixture.make()
            try original.bytes.write(to: url)
            let editor = make()
            editor.open(url, addToRecents: false)
            editor.switchTo(.ink)
            editor.apply(.erase(try Region(100, 100, 130, 130)))
            editor.checkpointDraft()
            let next = make()
            let draft = try XCTUnwrap(next.recovery?.pending().first)
            try next.restoreCopy(draft, pageIndex: 0)
            XCTAssertTrue(next.needsInkConfirmation)
            next.checkpointDraft()
            let store = try XCTUnwrap(make().recovery)
            try store.remove(XCTUnwrap(store.pending().first))
            XCTAssertTrue(try store.pending().isEmpty)
            XCTAssertEqual(try Storage.read(url).bytes, original.bytes)
        }
    }

    @MainActor
    func testFindCommitsTypingAndSelectsOnlyLiveTextAcrossPages() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let first = try XCTUnwrap(editor.writing)
        first.view.insertText("Retired", replacementRange: first.view.selectedRange())
        XCTAssertTrue(editor.finishWriting())
        editor.addPage()
        let second = try XCTUnwrap(editor.writing)
        second.view.insertText("📝 Café meeting", replacementRange: second.view.selectedRange())
        editor.navigate(0)
        let changed = try XCTUnwrap(editor.writing)
        changed.view.selectAll(nil)
        changed.view.insertText("Weekly CAFE", replacementRange: changed.view.selectedRange())
        editor.search()
        let note = try XCTUnwrap(editor.snapshot?.note)
        let retired = try await note.findText("retired")
        XCTAssertTrue(retired.isEmpty)
        let matches = try await note.findText("cafe")
        XCTAssertEqual(matches.map(\.page), [0, 1])
        editor.showMatch(try XCTUnwrap(matches.last))
        XCTAssertFalse(editor.showingSearch)
        XCTAssertEqual(editor.number, 1)
        let view = try XCTUnwrap(editor.writing?.view)
        XCTAssertEqual((view.string as NSString).substring(with: view.selectedRange()), "Café")
    }

    @MainActor
    func testRecoveryRetainsContinuedPagesAndNewDraft() async throws {
        try await fixture { folder, make in
            let editor = make()
            editor.newMeeting()
            let session = try XCTUnwrap(editor.writing)
            let lines = (1...71).map { "• Item \($0)" }.joined(separator: "\n")
            session.view.insertText(lines, replacementRange: session.view.selectedRange())
            XCTAssertTrue(editor.finishWriting())
            XCTAssertGreaterThan(editor.count, 1)
            let active = try XCTUnwrap(editor.writing)
            active.view.insertText(" in progress", replacementRange: active.view.selectedRange())
            editor.checkpointDraft()
            let next = make()
            try next.restoreCopy(try XCTUnwrap(next.recovery?.pending().first), pageIndex: 0)
            XCTAssertEqual(next.number, editor.number)
            XCTAssertEqual(next.draft, editor.draft)
            XCTAssertTrue(next.finishWriting())
            let url = folder.appendingPathComponent("Restored.note")
            try next.writeExport(to: url, addToRecents: false)
            let note = try Storage.read(url)
            let recovered = try (0..<note.pageCount).map { try XCTUnwrap(note.page($0).boxes.first?.text) }
            XCTAssertEqual(recovered.joined(separator: "\n"), lines + " in progress")
        }
    }

    @MainActor
    func testFailedFirstCheckpointLeavesNoSessionFolder() async throws {
        try await fixture { folder, _ in
            let store = DraftStore(root: folder.appendingPathComponent("Recovery"))
            let note = try Notebook.newMeeting()
            // Too large for a draft, so the checkpoint fails once its folder exists.
            let oversized = DraftText(
                string: String(repeating: "a", count: (16 << 20) + 1), styles: nil, boxID: nil, anchor: nil)
            let root = store.root
            func sessions() throws -> [String] {
                try FileManager.default.contentsOfDirectory(atPath: root.path)
            }
            for _ in 0..<3 {
                XCTAssertThrowsError(
                    try store.checkpoint(note, revision: 1, title: "Meeting", page: 0, text: oversized))
            }
            XCTAssertEqual(try sessions(), [])

            // A session that holds a draft keeps it when a later checkpoint fails.
            try store.checkpoint(note, revision: 1, title: "Meeting", page: 0, text: nil)
            XCTAssertThrowsError(
                try store.checkpoint(note, revision: 1, title: "Meeting", page: 0, text: oversized))
            let session = try XCTUnwrap(try sessions().first)
            XCTAssertEqual(try sessions().count, 1)
            XCTAssertEqual(
                try FileManager.default.contentsOfDirectory(
                    atPath: root.appendingPathComponent(session).path
                ).count, 2)
        }
    }

    @MainActor
    func testRecoveryKeepsDraftTooLongToSave() async throws {
        try await fixture { folder, make in
            let editor = make()
            editor.autoContinue = false
            editor.newMeeting()
            let session = try XCTUnwrap(editor.writing)
            let text = String(repeating: "Follow up on this item.\\n", count: 140)
            session.view.insertText(text, replacementRange: session.view.selectedRange())
            XCTAssertTrue(session.overflows)
            editor.checkpointDraft()
            let next = make()
            try next.restoreCopy(try XCTUnwrap(next.recovery?.pending().first), pageIndex: 0)
            XCTAssertEqual(next.draft, text)
            XCTAssertFalse(next.finishWriting())
            XCTAssertEqual(next.draft, text)
            XCTAssertFalse(next.safeToClose)
        }
    }

    /// Record four automatic backups of the same three bytes. `change` runs
    /// on the third one straight after it is recorded, while it is the rolling
    /// backup. Returns the names left in the folder.
    private func backupsLeft(after change: (URL) throws -> Void) throws -> [String] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var tracker = AutomaticBackups()
        let data = Data([1, 2, 3])
        for index in 0..<4 {
            let file = folder.appendingPathComponent(String(index))
            try data.write(to: file)
            tracker.record(file, size: data.count)
            if index == 2 {
                // Longer than the clock step of any file time on a local volume.
                usleep(2_000)
                try change(file)
            }
        }
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    func testSupersededRollingBackupIsRemovedAndTheFirstIsKept() throws {
        // The first is the file from before autosave began. The last is the rollback point.
        XCTAssertEqual(try backupsLeft { _ in }, ["0", "3"])
    }

    func testEditedRollingBackupIsNeverRemoved() throws {
        var kept: Data?
        let left = try backupsLeft { file in
            try Data([4, 5, 6]).write(to: file)
            kept = try Data(contentsOf: file)
        }
        XCTAssertEqual(left, ["0", "2", "3"])
        XCTAssertEqual(kept, Data([4, 5, 6]))
    }

    func testRollingBackupEditedWithItsDateRestoredIsNeverRemoved() throws {
        let left = try backupsLeft { file in
            var before = stat()
            XCTAssertEqual(lstat(file.path, &before), 0)
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data([4, 5, 6]))
            try handle.close()
            // Put back the exact times a program is able to set.
            let times = [before.st_atimespec, before.st_mtimespec]
            XCTAssertEqual(utimensat(AT_FDCWD, file.path, times, 0), 0)
            var after = stat()
            XCTAssertEqual(lstat(file.path, &after), 0)
            XCTAssertEqual(after.st_ino, before.st_ino)
            XCTAssertEqual(after.st_size, before.st_size)
            XCTAssertEqual(after.st_mtimespec.tv_sec, before.st_mtimespec.tv_sec)
            XCTAssertEqual(after.st_mtimespec.tv_nsec, before.st_mtimespec.tv_nsec)
        }
        XCTAssertEqual(left, ["0", "2", "3"])
    }

    func testReplacedRollingBackupIsNeverRemoved() throws {
        // The same bytes under the same name, but a different file.
        XCTAssertEqual(
            try backupsLeft { try Data([1, 2, 3]).write(to: $0, options: .atomic) }, ["0", "2", "3"])
    }

    func testRollingBackupWithNewPermissionsIsNeverRemoved() throws {
        // Nothing was written, so only the change time moved.
        let left = try backupsLeft { file in
            var before = stat()
            XCTAssertEqual(lstat(file.path, &before), 0)
            XCTAssertEqual(chmod(file.path, 0o600), 0)
            var after = stat()
            XCTAssertEqual(lstat(file.path, &after), 0)
            XCTAssertEqual(after.st_mtimespec.tv_sec, before.st_mtimespec.tv_sec)
            XCTAssertEqual(after.st_mtimespec.tv_nsec, before.st_mtimespec.tv_nsec)
        }
        XCTAssertEqual(left, ["0", "2", "3"])
    }

    func testLinkAtTheRollingBackupNameIsLeftAlone() throws {
        let left = try backupsLeft { file in
            let kept = file.deletingLastPathComponent().appendingPathComponent("kept")
            try FileManager.default.moveItem(at: file, to: kept)
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: kept)
        }
        XCTAssertEqual(left, ["0", "2", "3", "kept"])
    }

    func testRenamedRollingBackupIsLeftAlone() throws {
        let left = try backupsLeft { file in
            try FileManager.default.moveItem(
                at: file, to: file.deletingLastPathComponent().appendingPathComponent("moved"))
        }
        XCTAssertEqual(left, ["0", "3", "moved"])
    }

    func testBackupOfAnotherLengthIsNeverTracked() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var tracker = AutomaticBackups()
        for index in 0..<4 {
            let file = folder.appendingPathComponent(String(index))
            try Data([1, 2, 3]).write(to: file)
            // The second copy is not as long as the version it should hold.
            tracker.record(file, size: index == 1 ? 4 : 3)
        }
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["0", "1", "3"])
    }
}
