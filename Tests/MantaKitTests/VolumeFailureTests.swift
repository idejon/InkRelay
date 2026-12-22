import Darwin
import Foundation
import XCTest

@testable import InkRelay
@testable import MantaKit

/// A small disk image mounted at a temporary folder. It does not appear in
/// Finder or on the desktop. A test that is stopped early leaves it mounted
/// until the Mac restarts.
final class ScratchVolume {
    let mount: URL
    private let folder: URL
    private let image: URL

    /// On a Mac that cannot create or mount a disk image the test is skipped.
    /// In CI that is a failure, so these tests cannot quietly stop running.
    init(megabytes: Int = 24, format: String = "APFS") throws {
        let manager = FileManager.default
        folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        mount = folder.appendingPathComponent("Volume")
        image = folder.appendingPathComponent("Volume.dmg")
        try manager.createDirectory(at: mount, withIntermediateDirectories: true)
        do {
            try hdiutil([
                "create", "-size", "\(megabytes)m", "-fs", format, "-volname", "InkRelay", image.path,
            ])
            try attach(readOnly: false)
        } catch {
            try? manager.removeItem(at: folder)
            guard ProcessInfo.processInfo.environment["CI"] == nil else { throw error }
            throw XCTSkip("This Mac could not mount a scratch disk image. \(error.localizedDescription)")
        }
    }

    /// The report goes to a file. A pipe would wait for every helper that
    /// `hdiutil` leaves running to close it.
    private func hdiutil(_ arguments: [String]) throws {
        let log = folder.appendingPathComponent("hdiutil.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let report = try FileHandle(forWritingTo: log)
        defer { try? report.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = report
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw NoteError.invalid("hdiutil \(arguments.first ?? ""): " + detail)
        }
    }

    private func attach(readOnly: Bool) throws {
        try hdiutil(
            ["attach"] + (readOnly ? ["-readonly"] : [])
                + ["-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path])
    }

    /// A volume can be busy for a moment after its last file is closed.
    private func detach() throws {
        var failure: Error?
        for _ in 0..<5 {
            do {
                try hdiutil(["detach", mount.path, "-force"])
                return
            } catch { failure = error }
            usleep(200_000)
        }
        throw failure ?? POSIXError(.EBUSY)
    }

    /// Mount the same image again, read-only or writable.
    func remount(readOnly: Bool) throws {
        try detach()
        try attach(readOnly: readOnly)
    }

    /// The free space the volume reports. It is not what the volume accepts.
    var free: Int {
        var info = statfs()
        guard statfs(mount.path, &info) == 0 else { return -1 }
        return Int(info.f_bavail) * Int(info.f_bsize)
    }

    /// Write one file until the volume refuses another 4 KB, with room left
    /// for about `spare` bytes. The refusal is the measure, because a volume
    /// reports more free space than it accepts.
    @discardableResult
    func fill(leaving spare: Int = 0) throws -> URL {
        let reserve = mount.appendingPathComponent("Reserve")
        if spare > 0 { try Data(repeating: 0xA5, count: spare).write(to: reserve) }
        let filler = mount.appendingPathComponent("Filler")
        let descriptor = open(filler.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        for size in [1 << 20, 1 << 16, 1 << 12] {
            let chunk = [UInt8](repeating: 0xA5, count: size)
            while true {
                let written = write(descriptor, chunk, size)
                if written == size { continue }
                if written < 0 && errno == EINTR { continue }
                // A short write is also the volume running out.
                guard written >= 0 || errno == ENOSPC else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                break
            }
        }
        guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if spare > 0 { try FileManager.default.removeItem(at: reserve) }
        return filler
    }

    /// Remove the filler and wait until the volume reports the space again.
    func makeRoom(removing filler: URL, for bytes: Int) throws {
        try FileManager.default.removeItem(at: filler)
        for _ in 0..<100 where free < bytes { usleep(20_000) }
    }

    /// Leave the folder in place if the volume would not unmount. Removing it
    /// would reach into the volume and delete the image under it.
    func eject() {
        do {
            try detach()
            try FileManager.default.removeItem(at: folder)
        } catch {
            print("Scratch volume left at \(folder.path): \(error.localizedDescription)")
        }
    }
}

/// SaveFailureTests injects a failure at a chosen step. Here a real volume
/// refuses the write: one that is full, one that is mounted read-only, and
/// one in a format that cannot give a new file its name. After each refusal
/// the notebook must hold its earlier bytes, with no partial file beside it
/// and no backup left over.
final class VolumeFailureTests: XCTestCase {
    private let manager = FileManager.default

    /// An empty list also stands for a folder that was never created.
    private func names(_ folder: URL) -> [String] {
        ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// ExFAT and FAT volumes keep a file's extended attributes in a companion
    /// named after it, with a dot and an underscore in front. A companion
    /// whose file is gone still counts as a leftover.
    private func visible(_ folder: URL) -> [String] {
        let all = names(folder)
        return all.filter { !($0.hasPrefix("._") && all.contains(String($0.dropFirst(2)))) }
    }

    private func code(_ error: Error) -> POSIXErrorCode? {
        if let error = error as? POSIXError { return error.code }
        let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
        if let underlying, underlying.domain == NSPOSIXErrorDomain {
            return POSIXErrorCode(rawValue: Int32(underlying.code))
        }
        switch (error as? CocoaError)?.code {
        case .fileWriteOutOfSpace: return .ENOSPC
        case .fileWriteVolumeReadOnly: return .EROFS
        default: return nil
        }
    }

    /// A scratch volume, a folder on the startup volume and a notebook of
    /// about 0.85 MB.
    private func withVolume(
        megabytes: Int = 24, format: String = "APFS",
        _ test: (_ volume: ScratchVolume, _ local: URL, _ base: Notebook) throws -> Void
    ) throws {
        let volume = try ScratchVolume(megabytes: megabytes, format: format)
        defer { volume.eject() }
        let local = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: local) }
        try test(volume, local, try Notebook(Fixture.dense(pages: 2)))
    }

    private func store(_ note: Notebook, in folder: URL) throws -> URL {
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Meeting.note")
        try Storage.writeNew(note, to: file)
        return file
    }

    private func folder(_ name: String, in parent: URL) throws -> URL {
        let url = parent.appendingPathComponent(name)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testAFullVolumeLeavesTheNotebookAndNothingElse() throws {
        try withVolume { volume, _, base in
            // The notebook and its backups share the volume, as on a full startup disk.
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = try folder("Backups", in: volume.mount)
            let file = try store(base, in: notes)
            let edited = try base.addingPage()
            let filler = try volume.fill()
            // Autosave retries after each edit, so one failure is never the last.
            for _ in 0..<3 {
                XCTAssertThrowsError(try Storage.save(edited, base: base, to: file, backupFolder: backups)) {
                    XCTAssertEqual(code($0), .ENOSPC, "\($0)")
                }
            }
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])

            // With room again, the same save goes through.
            try volume.makeRoom(removing: filler, for: 3 * base.bytes.count)
            let backup = try Storage.save(edited, base: base, to: file, backupFolder: backups)
            XCTAssertEqual(try Data(contentsOf: backup), base.bytes)
            XCTAssertEqual(try Storage.read(file).bytes, edited.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [backup.lastPathComponent])
        }
    }

    func testRoomForTheBackupButNotTheReplacementLeavesNoBackup() throws {
        try withVolume { volume, _, base in
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = try folder("Backups", in: volume.mount)
            let file = try store(base, in: notes)
            try volume.fill(leaving: base.bytes.count * 3 / 2)
            var copied = false
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { handle, bytes in
                        // The backup is in place before the replacement is written.
                        copied = self.names(backups).contains { !$0.hasPrefix(".") }
                        try handle.write(contentsOf: bytes)
                    })
            ) { XCTAssertEqual(code($0), .ENOSPC, "\($0)") }
            XCTAssertTrue(copied)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testAFullNotebookVolumeRemovesTheBackupTakenOnAnotherVolume() throws {
        try withVolume { volume, local, base in
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = local.appendingPathComponent("Backups")
            let file = try store(base, in: notes)
            try volume.fill()
            var copied = false
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { handle, bytes in
                        copied = self.names(backups).contains { !$0.hasPrefix(".") }
                        try handle.write(contentsOf: bytes)
                    })
            ) { XCTAssertEqual(code($0), .ENOSPC, "\($0)") }
            XCTAssertTrue(copied)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testAFullBackupVolumeStopsTheSaveBeforeTheNotebookIsTouched() throws {
        try withVolume { volume, local, base in
            let notes = local.appendingPathComponent("Notes")
            // The folder is there already, so the copy itself is what fails.
            let backups = try folder("Backups", in: volume.mount)
            let file = try store(base, in: notes)
            var before = stat()
            XCTAssertEqual(lstat(file.path, &before), 0)
            try volume.fill()
            var staged = false
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { handle, bytes in
                        staged = true
                        try handle.write(contentsOf: bytes)
                    })
            ) { XCTAssertEqual(code($0), .ENOSPC, "\($0)") }
            XCTAssertFalse(staged)
            var after = stat()
            XCTAssertEqual(lstat(file.path, &after), 0)
            XCTAssertEqual(after.st_ino, before.st_ino)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testAReadOnlyVolumeRefusesTheSaveAndKeepsNoCopy() throws {
        try withVolume { volume, local, base in
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = local.appendingPathComponent("Backups")
            let file = try store(base, in: notes)
            try volume.remount(readOnly: true)
            let edited = try base.addingPage()
            for _ in 0..<3 {
                var copied = false
                XCTAssertThrowsError(
                    try Storage.save(
                        edited, base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                        write: { try $0.write(contentsOf: $1) },
                        handOff: { descriptor in
                            // The backup is written on the startup disk before the volume refuses.
                            copied = true
                            try Storage.handOff(descriptor)
                        })
                ) { XCTAssertEqual(code($0), .EROFS, "\($0)") }
                XCTAssertTrue(copied)
            }
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])

            // A copy on a writable volume is the way out.
            let copy = local.appendingPathComponent("Copy.note")
            try Storage.export(edited, to: copy)
            XCTAssertEqual(try Storage.read(copy).pageCount, edited.pageCount)
        }
    }

    func testAReadOnlyBackupVolumeStopsTheSaveBeforeTheNotebookIsTouched() throws {
        try withVolume { volume, local, base in
            let file = try store(base, in: local.appendingPathComponent("Notes"))
            // The folder is there already, so the copy itself is what fails.
            let backups = try folder("Backups", in: volume.mount)
            try volume.remount(readOnly: true)
            var staged = false
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { handle, bytes in
                        staged = true
                        try handle.write(contentsOf: bytes)
                    })
            ) { XCTAssertEqual(code($0), .EROFS, "\($0)") }
            XCTAssertFalse(staged)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(file.deletingLastPathComponent()), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testANotebookOnAnExFATVolumeIsSavedWithItsBackupOnTheStartupDisk() throws {
        try withVolume(megabytes: 40, format: "ExFAT") { volume, local, base in
            let notes = try folder("Notes", in: volume.mount)
            let file = notes.appendingPathComponent("Meeting.note")
            // Placed the way a copy in Finder or a sync client would place it.
            try base.bytes.write(to: file)
            let backups = local.appendingPathComponent("Backups")
            var edited = try base.addingPage()
            var backup = try Storage.save(edited, base: base, to: file, backupFolder: backups)
            XCTAssertEqual(try Data(contentsOf: backup), base.bytes)
            XCTAssertEqual(try Storage.read(file).bytes, edited.bytes)
            let previous = edited
            edited = try edited.addingPage()
            backup = try Storage.save(edited, base: previous, to: file, backupFolder: backups)
            XCTAssertEqual(try Data(contentsOf: backup), previous.bytes)
            XCTAssertEqual(try Storage.read(file).bytes, edited.bytes)
            XCTAssertEqual(names(notes).filter { !$0.hasPrefix("._") }, ["Meeting.note"])
            XCTAssertEqual(names(backups).count, 2)
        }
    }

    /// A new notebook takes its name through a rename that refuses a name
    /// already in use. An ExFAT volume cannot do that. There the name is
    /// reserved with an empty file and the finished notebook is moved onto it.
    func testANewNotebookOnAnExFATVolumeTakesAFreeNameAndRefusesOneInUse() throws {
        try newNotebook(onVolumeFormatted: "ExFAT", answers: [ENOTSUP])
    }

    /// A FAT32 volume has no such rename on macOS 27 and has one on macOS 15
    /// and 26. Either way a free name is taken and a name in use is refused.
    func testANewNotebookOnAFAT32VolumeTakesAFreeNameAndRefusesOneInUse() throws {
        try newNotebook(onVolumeFormatted: "MS-DOS FAT32", answers: [0, ENOTSUP])
    }

    /// `answers` lists what the volume itself may say to a rename that must
    /// not replace a file, whatever the names: zero, or the reason it cannot.
    private func newNotebook(onVolumeFormatted format: String, answers: Set<Int32>) throws {
        try withVolume(megabytes: 40, format: format) { volume, local, base in
            let notes = try folder("Notes", in: volume.mount)

            let probe = notes.appendingPathComponent("Probe")
            try Data("probe".utf8).write(to: probe)
            let renamed = notes.appendingPathComponent("Renamed")
            let answer = renamex_np(probe.path, renamed.path, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            XCTAssertTrue(answers.contains(answer), String(cString: strerror(answer)))
            print("VOLUME \(format), a rename that must not replace:", answer == 0 ? "done" : "not supported")
            try manager.removeItem(at: answer == 0 ? renamed : probe)

            let copy = notes.appendingPathComponent("Copy.note")
            try Storage.export(base, to: copy)
            let exported = try Storage.read(copy)
            XCTAssertNotEqual(exported.fileID, base.fileID)
            XCTAssertEqual(exported.pageCount, base.pageCount)
            XCTAssertEqual(visible(notes), ["Copy.note"])

            // A name in use is refused, and the file under it stays as it was.
            XCTAssertThrowsError(try Storage.export(base.addingPage(), to: copy)) {
                XCTAssertEqual(code($0), .EEXIST, "\($0)")
            }
            XCTAssertEqual(try Data(contentsOf: copy), exported.bytes)
            XCTAssertEqual(visible(notes), ["Copy.note"])

            // With its backups on that volume, a save keeps its copy there.
            let file = try store(base, in: local.appendingPathComponent("Notes"))
            let backups = try folder("Backups", in: volume.mount)
            let edited = try base.addingPage()
            let backup = try Storage.save(edited, base: base, to: file, backupFolder: backups)
            XCTAssertEqual(try Data(contentsOf: backup), base.bytes)
            XCTAssertEqual(try Storage.read(file).bytes, edited.bytes)
            XCTAssertEqual(visible(backups), [backup.lastPathComponent])
        }
    }

    /// The app's own save, with its settings kept in memory. `support` holds
    /// the startup file, with the recovery drafts beside it.
    @MainActor
    private func workspace(backups: URL, support: URL) throws -> Workspace {
        try manager.createDirectory(at: support, withIntermediateDirectories: true)
        return Workspace(
            defaults: ScratchDefaults(), backups: backups,
            startupFile: support.appendingPathComponent("Startup.json"))
    }

    @MainActor
    func testTypingSurvivesAFullDiskAndIsSavedOnceThereIsRoom() async throws {
        try withVolume { volume, _, base in
            // Notebook, backups and recovery drafts all on the full volume.
            let notes = volume.mount.appendingPathComponent("Notes")
            let backups = volume.mount.appendingPathComponent("Backups")
            let support = volume.mount.appendingPathComponent("Support")
            let file = try store(base, in: notes)
            let w = try workspace(backups: backups, support: support)
            defer { w.autosave.cancel() }
            w.open(file, addToRecents: false)
            let session = try XCTUnwrap(w.writing)
            let filler = try volume.fill()
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())

            // Autosave retries after each edit.
            for _ in 0..<3 {
                w.autosaveNow()
                XCTAssertNotNil(w.autosaveError)
                XCTAssertNil(w.message, "An autosave must not put up a dialog.")
                XCTAssertFalse(w.safeToClose)
            }
            XCTAssertEqual(w.draft, "Keep this line")
            XCTAssertTrue(w.writing === session)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
            print("VOLUME full, status:", w.saveStatus, "| autosave:", w.autosaveError ?? "")
            // Each failed recovery checkpoint cleans up after itself.
            XCTAssertEqual(names(support.appendingPathComponent("Recovery")), [])

            // A manual save says why it failed and changes nothing.
            w.save()
            print("VOLUME full, manual save:", w.message ?? "")
            XCTAssertNotNil(w.message)
            XCTAssertFalse(w.safeToClose)
            XCTAssertEqual(w.draft, "Keep this line")
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
            w.message = nil

            try volume.makeRoom(removing: filler, for: 3 * base.bytes.count)
            w.autosaveNow()
            XCTAssertNil(w.autosaveError)
            XCTAssertNil(w.message)
            XCTAssertTrue(w.safeToClose)
            XCTAssertTrue(w.status.hasPrefix("Autosaved"))
            XCTAssertEqual(try Storage.read(file).page(w.number).boxes.last?.text, "Keep this line")
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups).count, 1)
        }
    }

    @MainActor
    func testAFullNotebookVolumeLeavesARecoveryDraftOnTheStartupDisk() async throws {
        try withVolume { volume, local, base in
            let file = try store(base, in: volume.mount.appendingPathComponent("Notes"))
            let backups = local.appendingPathComponent("Backups")
            let support = local.appendingPathComponent("Support")
            let w = try workspace(backups: backups, support: support)
            defer { w.autosave.cancel() }
            w.open(file, addToRecents: false)
            let session = try XCTUnwrap(w.writing)
            try volume.fill()
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())
            w.autosaveNow()
            XCTAssertNotNil(w.autosaveError)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(backups), [])

            // A second workspace on the same folders, as the next launch would be.
            let next = try workspace(backups: backups, support: support)
            let draft = try XCTUnwrap(next.recovery?.pending().first)
            try next.restoreCopy(draft, pageIndex: 0)
            XCTAssertEqual(next.draft, "Keep this line")
        }
    }

    @MainActor
    func testAFullRecoveryVolumeDoesNotStopTheSave() async throws {
        try withVolume { volume, local, base in
            let file = try store(base, in: local.appendingPathComponent("Notes"))
            let support = volume.mount.appendingPathComponent("Support")
            let w = try workspace(backups: local.appendingPathComponent("Backups"), support: support)
            defer { w.autosave.cancel() }
            w.open(file, addToRecents: false)
            let session = try XCTUnwrap(w.writing)
            try volume.fill()
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())
            for _ in 0..<3 { w.checkpointDraft() }
            print("VOLUME full recovery, status:", w.saveStatus)
            XCTAssertEqual(names(support.appendingPathComponent("Recovery")), [])
            XCTAssertTrue(w.saveStatus.hasPrefix("Local recovery unavailable"))

            w.autosaveNow()
            XCTAssertNil(w.autosaveError)
            XCTAssertTrue(w.safeToClose)
            XCTAssertTrue(w.saveStatus.hasPrefix("Autosaved"))
            XCTAssertEqual(try Storage.read(file).page(w.number).boxes.last?.text, "Keep this line")
        }
    }

    @MainActor
    func testAReadOnlyNotebookKeepsTheTypingAndCanBeExported() async throws {
        try withVolume { volume, local, base in
            let notes = volume.mount.appendingPathComponent("Notes")
            let file = try store(base, in: notes)
            try volume.remount(readOnly: true)
            let backups = local.appendingPathComponent("Backups")
            let w = try workspace(backups: backups, support: local.appendingPathComponent("Support"))
            defer { w.autosave.cancel() }
            w.open(file, addToRecents: false)
            XCTAssertNil(w.message)
            let session = try XCTUnwrap(w.writing)
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())

            w.autosaveNow()
            print("VOLUME read-only, status:", w.saveStatus)
            XCTAssertNotNil(w.autosaveError)
            XCTAssertNil(w.message, "An autosave must not put up a dialog.")
            w.save()
            print("VOLUME read-only, manual save:", w.message ?? "")
            XCTAssertNotNil(w.message)
            XCTAssertFalse(w.safeToClose)
            XCTAssertEqual(w.draft, "Keep this line")
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])

            // Export Copy puts the typing in a separate notebook on a writable volume.
            XCTAssertTrue(w.finishWriting())
            let copy = local.appendingPathComponent("Copy.note")
            try w.writeExport(to: copy, addToRecents: false)
            let exported = try Storage.read(copy)
            XCTAssertEqual(try exported.page(w.number).boxes.last?.text, "Keep this line")
            XCTAssertNotEqual(exported.fileID, base.fileID)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
        }
    }

    @MainActor
    func testANewMeetingIsSavedAndAutosavedOnAnExFATVolume() async throws {
        try newMeeting(onVolumeFormatted: "ExFAT")
    }

    @MainActor
    func testANewMeetingIsSavedAndAutosavedOnAFAT32Volume() async throws {
        try newMeeting(onVolumeFormatted: "MS-DOS FAT32")
    }

    @MainActor
    private func newMeeting(onVolumeFormatted format: String) throws {
        try withVolume(megabytes: 40, format: format) { volume, local, _ in
            let notes = try folder("Notes", in: volume.mount)
            let backups = local.appendingPathComponent("Backups")
            let w = try workspace(backups: backups, support: local.appendingPathComponent("Support"))
            defer { w.autosave.cancel() }
            w.newMeeting()
            let session = try XCTUnwrap(w.writing)
            session.view.insertText("Keep this line", replacementRange: session.view.selectedRange())
            XCTAssertTrue(w.finishWriting())

            // The first save of a meeting names a new file.
            let saved = notes.appendingPathComponent("Meeting.note")
            try w.writeExport(to: saved, addToRecents: false)
            XCTAssertEqual(w.source, saved)
            XCTAssertFalse(w.meeting)
            XCTAssertTrue(w.safeToClose)
            XCTAssertEqual(visible(notes), ["Meeting.note"])
            XCTAssertEqual(try Storage.read(saved).page(0).boxes.last?.text, "Keep this line")

            // From then on autosave replaces that file and keeps a backup.
            w.addPage()
            XCTAssertFalse(w.safeToClose)
            w.autosaveNow()
            XCTAssertNil(w.autosaveError)
            XCTAssertNil(w.message)
            XCTAssertTrue(w.safeToClose)
            XCTAssertEqual(try Storage.read(saved).pageCount, 2)
            XCTAssertEqual(visible(notes), ["Meeting.note"])
            XCTAssertEqual(names(backups).count, 1)
        }
    }
}
