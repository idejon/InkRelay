import Foundation
import XCTest

@testable import MantaKit

/// A save that cannot finish must leave the notebook folder and the backup
/// folder as it found them, unless the file changed and the copy is all that
/// remains of the earlier version.
final class SaveFailureTests: XCTestCase {
    private struct Folders {
        let root: URL
        let notes: URL
        let backups: URL
        let file: URL
    }

    private func withFolders(_ test: (Folders, Notebook) throws -> Void) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let notes = root.appendingPathComponent("Note")
        try manager.createDirectory(at: notes, withIntermediateDirectories: true)
        defer {
            try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notes.path)
            try? manager.removeItem(at: root)
        }
        let base = try Fixture.make()
        let file = notes.appendingPathComponent("Meeting.note")
        try Storage.writeNew(base, to: file)
        try test(
            Folders(root: root, notes: notes, backups: root.appendingPathComponent("Backups"), file: file),
            base)
    }

    private func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func testRepeatedFailedSavesLeaveNoBackups() throws {
        try XCTSkipIf(getuid() == 0, "Root can write to a read-only folder.")
        try withFolders { folders, base in
            let edited = try base.addingPage()
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o555], ofItemAtPath: folders.notes.path)
            // Autosave retries after each edit, so one failure is never the last.
            for _ in 0..<5 {
                XCTAssertThrowsError(
                    try Storage.save(edited, base: base, to: folders.file, backupFolder: folders.backups)
                ) { XCTAssertEqual(($0 as? POSIXError)?.code, .EACCES) }
            }
            XCTAssertEqual(names(folders.backups), [])
            XCTAssertEqual(names(folders.notes), ["Meeting.note"])
            XCTAssertEqual(try Storage.read(folders.file).bytes, base.bytes)
        }
    }

    func testInterruptedReplacementRemovesItsBackupAndStagingFile() throws {
        try withFolders { folders, base in
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: folders.file, backupFolder: folders.backups,
                    allowFlattenedInk: false
                ) { handle, bytes in
                    try handle.write(contentsOf: bytes.prefix(100))
                    throw POSIXError(.ENOSPC)
                }
            ) { XCTAssertEqual(($0 as? POSIXError)?.code, .ENOSPC) }
            XCTAssertEqual(names(folders.backups), [])
            XCTAssertEqual(names(folders.notes), ["Meeting.note"])
            XCTAssertEqual(try Storage.read(folders.file).bytes, base.bytes)
        }
    }

    func testBackupSurvivesWhenTheFileChangesDuringTheSave() throws {
        try withFolders { folders, base in
            let incoming = try Fixture.make(ink: false)
            XCTAssertNotEqual(incoming.bytes, base.bytes)
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: folders.file, backupFolder: folders.backups,
                    allowFlattenedInk: false
                ) { handle, bytes in
                    try handle.write(contentsOf: bytes)
                    // Another writer replaces the notebook after the backup was taken.
                    try incoming.bytes.write(to: folders.file, options: .atomic)
                }
            ) { XCTAssertEqual($0 as? NoteError, .conflict) }
            // The earlier version now exists only in the backup. Keep both.
            let kept = names(folders.backups)
            XCTAssertEqual(kept.count, 1)
            XCTAssertEqual(
                try Data(contentsOf: folders.backups.appendingPathComponent(try XCTUnwrap(kept.first))),
                base.bytes)
            XCTAssertEqual(try Data(contentsOf: folders.file), incoming.bytes)
            XCTAssertEqual(names(folders.notes), ["Meeting.note"])
        }
    }

    func testBackupSurvivesWhenTheOriginalDisappears() throws {
        try withFolders { folders, base in
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: folders.file, backupFolder: folders.backups,
                    allowFlattenedInk: false
                ) { handle, bytes in
                    try handle.write(contentsOf: bytes)
                    try FileManager.default.removeItem(at: folders.file)
                })
            let kept = names(folders.backups)
            XCTAssertEqual(kept.count, 1)
            XCTAssertEqual(
                try Data(contentsOf: folders.backups.appendingPathComponent(try XCTUnwrap(kept.first))),
                base.bytes)
            XCTAssertEqual(names(folders.notes), [])
        }
    }

    func testSuccessfulSaveKeepsExactlyOneBackup() throws {
        try withFolders { folders, base in
            let edited = try base.addingPage()
            let backup = try Storage.save(edited, base: base, to: folders.file, backupFolder: folders.backups)
            XCTAssertEqual(names(folders.backups), [backup.lastPathComponent])
            XCTAssertEqual(try Data(contentsOf: backup), base.bytes)
            XCTAssertEqual(try Storage.read(folders.file).bytes, edited.bytes)
            XCTAssertEqual(names(folders.notes), ["Meeting.note"])
        }
    }

    /// What an ExFAT or FAT volume answers to a rename that must not replace
    /// a file: it cannot do that. The name is then reserved with an empty
    /// file, and the finished notebook is moved onto it.
    private static func unsupported(_: String, _: String) -> Int32 { ENOTSUP }
    private var unsupported: (String, String) -> Int32 { Self.unsupported }

    private func code(_ error: Error) -> POSIXErrorCode? { (error as? POSIXError)?.code }

    func testANewFileTakesAFreeNameWithoutAnExclusiveRename() throws {
        try withFolders { folders, base in
            let copy = folders.notes.appendingPathComponent("Copy.note")
            var reserved: Int?
            try Storage.writeNew(
                base, to: copy, rename: unsupported,
                claimed: { reserved = (try? Data(contentsOf: copy))?.count })
            XCTAssertEqual(reserved, 0, "The name is held by an empty file until the notebook arrives.")
            XCTAssertEqual(try Data(contentsOf: copy), base.bytes)
            XCTAssertEqual(names(folders.notes), ["Copy.note", "Meeting.note"])
        }
    }

    func testANameInUseIsRefusedWithoutAnExclusiveRename() throws {
        try withFolders { folders, base in
            let manager = FileManager.default
            let edited = try base.addingPage()
            let link = folders.notes.appendingPathComponent("Link.note")
            let missing = folders.notes.appendingPathComponent("Missing.note")
            try manager.createSymbolicLink(at: link, withDestinationURL: missing)
            let folder = folders.notes.appendingPathComponent("Folder.note")
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            var claimed = false
            for taken in [folders.file, link, folder] {
                XCTAssertThrowsError(
                    try Storage.writeNew(edited, to: taken, rename: unsupported, claimed: { claimed = true })
                ) { XCTAssertEqual(code($0), .EEXIST, "\($0)") }
            }
            XCTAssertFalse(claimed)
            XCTAssertEqual(try Data(contentsOf: folders.file), base.bytes)
            XCTAssertFalse(manager.fileExists(atPath: missing.path), "A link must not be followed.")
            XCTAssertEqual(names(folder), [])
            XCTAssertEqual(names(folders.notes), ["Folder.note", "Link.note", "Meeting.note"])
        }
    }

    func testAFileThatArrivesUnderTheReservedNameIsLeftAlone() throws {
        try withFolders { folders, base in
            let copy = folders.notes.appendingPathComponent("Copy.note")
            let theirs = Data("another notebook".utf8)

            // A sync client finishes a download and moves it into place.
            XCTAssertThrowsError(
                try Storage.writeNew(
                    base, to: copy, rename: unsupported,
                    claimed: {
                        let arriving = folders.root.appendingPathComponent("Arriving")
                        XCTAssertNotNil(try? theirs.write(to: arriving))
                        XCTAssertEqual(rename(arriving.path, copy.path), 0)
                    })
            ) { XCTAssertEqual(code($0), .EEXIST, "\($0)") }
            XCTAssertEqual(try Data(contentsOf: copy), theirs)
            XCTAssertEqual(names(folders.notes), ["Copy.note", "Meeting.note"])

            // Another writer fills the reserved file itself.
            let other = folders.notes.appendingPathComponent("Other.note")
            XCTAssertThrowsError(
                try Storage.writeNew(
                    base, to: other, rename: unsupported,
                    claimed: {
                        let handle = FileHandle(forWritingAtPath: other.path)
                        XCTAssertNotNil(handle)
                        handle?.write(theirs)
                        try? handle?.close()
                    })
            ) { XCTAssertEqual(code($0), .EEXIST, "\($0)") }
            XCTAssertEqual(try Data(contentsOf: other), theirs)
            XCTAssertEqual(names(folders.notes), ["Copy.note", "Meeting.note", "Other.note"])
        }
    }

    /// The check must tell its own empty file from another one.
    func testAnotherEmptyFileUnderTheReservedNameIsLeftAlone() throws {
        try withFolders { folders, base in
            let copy = folders.notes.appendingPathComponent("Copy.note")
            XCTAssertThrowsError(
                try Storage.writeNew(
                    base, to: copy, rename: unsupported,
                    claimed: {
                        let arriving = folders.root.appendingPathComponent("Arriving")
                        XCTAssertNotNil(try? Data().write(to: arriving))
                        XCTAssertEqual(rename(arriving.path, copy.path), 0)
                    })
            ) { XCTAssertEqual(code($0), .EEXIST, "\($0)") }
            XCTAssertEqual(try Data(contentsOf: copy), Data())
            XCTAssertEqual(names(folders.notes), ["Copy.note", "Meeting.note"])
        }
    }

    func testAReservedNameThatBecomesALinkAFolderOrNothingIsRefused() throws {
        try withFolders { folders, base in
            let manager = FileManager.default
            let missing = folders.notes.appendingPathComponent("Missing.note")
            let link = folders.notes.appendingPathComponent("Link.note")
            XCTAssertThrowsError(
                try Storage.writeNew(
                    base, to: link, rename: unsupported,
                    claimed: {
                        XCTAssertEqual(unlink(link.path), 0)
                        XCTAssertEqual(symlink(missing.path, link.path), 0)
                    })
            ) { XCTAssertEqual(code($0), .EEXIST, "\($0)") }
            XCTAssertFalse(manager.fileExists(atPath: missing.path), "A link must not be followed.")
            XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: link.path), missing.path)

            let folder = folders.notes.appendingPathComponent("Folder.note")
            XCTAssertThrowsError(
                try Storage.writeNew(
                    base, to: folder, rename: unsupported,
                    claimed: {
                        XCTAssertEqual(unlink(folder.path), 0)
                        XCTAssertEqual(mkdir(folder.path, 0o755), 0)
                    })
            ) { XCTAssertEqual(code($0), .EEXIST, "\($0)") }
            XCTAssertEqual(names(folder), [])

            let gone = folders.notes.appendingPathComponent("Gone.note")
            XCTAssertThrowsError(
                try Storage.writeNew(
                    base, to: gone, rename: unsupported,
                    claimed: { XCTAssertEqual(unlink(gone.path), 0) })
            ) { XCTAssertNotNil(code($0), "\($0)") }
            XCTAssertEqual(names(folders.notes), ["Folder.note", "Link.note", "Meeting.note"])
        }
    }

    func testANameThatCannotBeReservedLeavesNothing() throws {
        try withFolders { folders, base in
            let long = folders.notes.appendingPathComponent(String(repeating: "n", count: 300) + ".note")
            var claimed = false
            XCTAssertThrowsError(
                try Storage.writeNew(base, to: long, rename: unsupported, claimed: { claimed = true })
            ) { XCTAssertEqual(code($0), .ENAMETOOLONG, "\($0)") }
            XCTAssertFalse(claimed)
            XCTAssertEqual(names(folders.notes), ["Meeting.note"])
        }
    }

    func testAFailedMoveLeavesAFileThatArrivedMeanwhile() throws {
        try withFolders { folders, base in
            let copy = folders.notes.appendingPathComponent("Copy.note")
            let theirs = Data("another notebook".utf8)
            XCTAssertThrowsError(
                try Storage.writeNew(
                    base, to: copy, rename: unsupported,
                    move: { _, _ in
                        let arriving = folders.root.appendingPathComponent("Arriving")
                        XCTAssertNotNil(try? theirs.write(to: arriving))
                        XCTAssertEqual(rename(arriving.path, copy.path), 0)
                        return EIO
                    })
            ) { XCTAssertEqual(code($0), .EIO, "\($0)") }
            XCTAssertEqual(try Data(contentsOf: copy), theirs)
            XCTAssertEqual(names(folders.notes), ["Copy.note", "Meeting.note"])

            // With nothing in the way, the same failure removes the empty file.
            let other = folders.notes.appendingPathComponent("Other.note")
            XCTAssertThrowsError(
                try Storage.writeNew(base, to: other, rename: unsupported, move: { _, _ in EIO })
            ) { XCTAssertEqual(code($0), .EIO, "\($0)") }
            XCTAssertEqual(names(folders.notes), ["Copy.note", "Meeting.note"])
        }
    }

    func testAFailedMoveOntoTheReservedNameRemovesTheEmptyFile() throws {
        try withFolders { folders, base in
            let copy = folders.notes.appendingPathComponent("Copy.note")
            XCTAssertThrowsError(
                try Storage.writeNew(
                    base, to: copy, rename: unsupported,
                    claimed: {
                        // The finished file disappears before it can be moved.
                        for name in self.names(folders.notes) where name.hasPrefix(".inkrelay-") {
                            unlink(folders.notes.appendingPathComponent(name).path)
                        }
                    })
            ) { XCTAssertEqual(code($0), .ENOENT, "\($0)") }
            XCTAssertEqual(names(folders.notes), ["Meeting.note"])
        }
    }

    func testAnyOtherRenameFailureIsReportedAndReservesNothing() throws {
        try withFolders { folders, base in
            let copy = folders.notes.appendingPathComponent("Copy.note")
            var claimed = false
            for reason in [EIO, EEXIST, EROFS] {
                XCTAssertThrowsError(
                    try Storage.writeNew(
                        base, to: copy, rename: { _, _ in reason }, claimed: { claimed = true })
                ) { XCTAssertEqual(code($0)?.rawValue, reason, "\($0)") }
            }
            XCTAssertFalse(claimed)
            XCTAssertEqual(names(folders.notes), ["Meeting.note"])
        }
    }
}
