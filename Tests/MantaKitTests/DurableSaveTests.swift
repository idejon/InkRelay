import Foundation
import XCTest

@testable import MantaKit

/// The replacement must reach the drive before it takes the notebook's name.
/// Power loss itself is not simulated. These tests fix the order of the steps.
final class DurableSaveTests: XCTestCase {
    private func withNotebook(_ test: (_ file: URL, _ backups: URL, _ base: Notebook) throws -> Void) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let notes = root.appendingPathComponent("Note")
        try manager.createDirectory(at: notes, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let base = try Fixture.make()
        let file = notes.appendingPathComponent("Meeting.note")
        try Storage.writeNew(base, to: file)
        try test(file, root.appendingPathComponent("Backups"), base)
    }

    private func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private func size(_ descriptor: Int32) -> Int {
        var info = stat()
        return fstat(descriptor, &info) == 0 ? Int(info.st_size) : -1
    }

    func testBackupIsHandedOverThenReplacementIsFlushedBeforeItTakesTheName() throws {
        try withNotebook { file, backups, base in
            let edited = try base.addingPage()
            var steps = [String]()
            try Storage.save(
                edited, base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                write: { try $0.write(contentsOf: $1) },
                handOff: { descriptor in
                    // The backup is complete, has no name yet, and nothing else has started.
                    steps.append("backup \(self.size(descriptor))")
                    XCTAssertEqual(self.names(backups).filter { !$0.hasPrefix(".inkrelay-") }, [])
                    XCTAssertEqual(self.names(file.deletingLastPathComponent()), ["Meeting.note"])
                },
                flush: { descriptor in
                    // Every byte is written, and the original is still the notebook.
                    steps.append("replacement \(self.size(descriptor))")
                    XCTAssertEqual(try? Data(contentsOf: file), base.bytes)
                    let staged = self.names(file.deletingLastPathComponent()).filter {
                        $0.hasPrefix(".inkrelay-")
                    }
                    XCTAssertEqual(staged.count, 1)
                    // The backup already has its name.
                    let copy = self.names(backups).first.map { backups.appendingPathComponent($0) }
                    XCTAssertEqual(self.names(backups).count, 1)
                    XCTAssertEqual(copy.flatMap { try? Data(contentsOf: $0) }, base.bytes)
                })
            XCTAssertEqual(steps, ["backup \(base.bytes.count)", "replacement \(edited.bytes.count)"])
            XCTAssertEqual(try Storage.read(file).bytes, edited.bytes)
            XCTAssertEqual(names(file.deletingLastPathComponent()), ["Meeting.note"])
            XCTAssertEqual(names(backups).count, 1)
        }
    }

    func testFailedBackupHandOffStopsTheSave() throws {
        try withNotebook { file, backups, base in
            var flushed = 0
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { try $0.write(contentsOf: $1) }, handOff: { _ in throw POSIXError(.ENOSPC) },
                    flush: { _ in flushed += 1 })
            ) { XCTAssertEqual(($0 as? POSIXError)?.code, .ENOSPC) }
            XCTAssertEqual(flushed, 0)
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(file.deletingLastPathComponent()), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testFailedFlushLeavesTheOriginalAndNoCopies() throws {
        try withNotebook { file, backups, base in
            XCTAssertThrowsError(
                try Storage.save(
                    base.addingPage(), base: base, to: file, backupFolder: backups, allowFlattenedInk: false,
                    write: { try $0.write(contentsOf: $1) }, flush: { _ in throw POSIXError(.EIO) })
            ) { XCTAssertEqual(($0 as? POSIXError)?.code, .EIO) }
            XCTAssertEqual(try Storage.read(file).bytes, base.bytes)
            XCTAssertEqual(names(file.deletingLastPathComponent()), ["Meeting.note"])
            XCTAssertEqual(names(backups), [])
        }
    }

    func testExportIsFlushedBeforeItTakesItsName() throws {
        try withNotebook { file, _, base in
            let folder = file.deletingLastPathComponent()
            var flushed = 0
            let copy = folder.appendingPathComponent("Copy.note")
            try Storage.export(base, to: copy) { descriptor in
                flushed += 1
                XCTAssertEqual(self.size(descriptor), try? base.withNewIdentity().bytes.count)
                XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
            }
            XCTAssertEqual(flushed, 1)
            XCTAssertEqual(try Storage.read(copy).pageCount, base.pageCount)

            // A failed flush publishes nothing.
            let second = folder.appendingPathComponent("Second.note")
            XCTAssertThrowsError(try Storage.export(base, to: second) { _ in throw POSIXError(.EIO) })
            XCTAssertEqual(names(folder), ["Copy.note", "Meeting.note"])
        }
    }

    func testFlushReachesARealFileAndReportsABadDescriptor() throws {
        try withNotebook { file, _, _ in
            let descriptor = open(file.path, O_RDWR | O_CLOEXEC)
            XCTAssertGreaterThanOrEqual(descriptor, 0)
            XCTAssertNoThrow(try Storage.flush(descriptor))
            XCTAssertNoThrow(try Storage.handOff(descriptor))
            close(descriptor)
            XCTAssertThrowsError(try Storage.flush(descriptor)) {
                XCTAssertEqual(($0 as? POSIXError)?.code, .EBADF)
            }
            XCTAssertThrowsError(try Storage.handOff(descriptor)) {
                XCTAssertEqual(($0 as? POSIXError)?.code, .EBADF)
            }
        }
    }

    func testADriveErrorIsFinalAndAnUnsupportedFlushFallsBack() throws {
        try withNotebook { file, _, _ in
            let descriptor = open(file.path, O_RDWR | O_CLOEXEC)
            XCTAssertGreaterThanOrEqual(descriptor, 0)
            var asked = [Int32]()
            XCTAssertNoThrow(
                try Storage.flush(descriptor) {
                    asked.append($0)
                    return 0
                })
            XCTAssertEqual(asked, [descriptor])
            // A volume without the drive flush gets fsync, which works on this file.
            XCTAssertNoThrow(try Storage.flush(descriptor) { _ in ENOTSUP })
            XCTAssertNoThrow(try Storage.flush(descriptor) { _ in ENOTTY })
            // The drive reported an error. fsync would succeed here, and must not hide it.
            XCTAssertThrowsError(try Storage.flush(descriptor) { _ in EIO }) {
                XCTAssertEqual(($0 as? POSIXError)?.code, .EIO)
            }
            close(descriptor)
            // The fallback's own failure is reported.
            XCTAssertThrowsError(try Storage.flush(descriptor) { _ in ENOTSUP }) {
                XCTAssertEqual(($0 as? POSIXError)?.code, .EBADF)
            }
        }
    }
}
