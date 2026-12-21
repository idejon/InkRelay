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
}
