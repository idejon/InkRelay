import Foundation
import XCTest

@testable import InkRelay

final class NotebookDirectoryTests: XCTestCase {
    private func temporaryHome(_ body: (URL, URL) throws -> Void) throws {
        let home = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString + "/Test User", directoryHint: .isDirectory)
        let partner = home.appending(
            path:
                "Library/Containers/com.ratta.supernote/Data/Library/Application Support/com.ratta.supernote",
            directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }
        try body(home, partner)
    }

    func testFindsNoteWithAnArbitraryHomeAndAccount() throws {
        try temporaryHome { home, partner in
            let notes = partner.appending(path: "54321/Supernote/Note", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(
                at: partner.appending(path: "12345/Supernote/Document"), withIntermediateDirectories: true)
            // /var and /private/var are aliases on macOS. Compare the actual directories.
            let found = try XCTUnwrap(NotebookDirectory.resolve(home: home))
            var relationship = FileManager.URLRelationship.other
            try FileManager.default.getRelationship(&relationship, ofDirectoryAt: notes, toItemAt: found)
            XCTAssertEqual(relationship, .same)
        }
    }

    func testMissingOrInvalidDirectoryLeavesPanelDefaultAlone() throws {
        try temporaryHome { home, partner in
            XCTAssertNil(NotebookDirectory.resolve(home: home))
            XCTAssertFalse(FileManager.default.fileExists(atPath: partner.path))
            let folder = partner.appending(path: "12345/Supernote")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appending(path: "Note"))
            XCTAssertNil(NotebookDirectory.resolve(home: home))
        }
    }

    func testPrefersTheOpenNotebooksAccountWithoutGuessing() throws {
        try temporaryHome { home, partner in
            let notes = partner.appending(path: "12345/Supernote/Note")
            for path in [notes.appending(path: "Projects"), partner.appending(path: "67890/Supernote/Note")] {
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            }
            XCTAssertNil(NotebookDirectory.resolve(home: home))
            let open = notes.appending(path: "Projects/Sketch.note")
            XCTAssertEqual(NotebookDirectory.resolve(for: open, home: home)?.path, notes.path)
        }
    }

    func testRecognizesManuallySelectedCustomRoot() throws {
        try temporaryHome { home, _ in
            let notes = home.appending(path: "Custom Sync/Supernote/Note")
            try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            let open = notes.appending(path: "Example.note")
            XCTAssertEqual(NotebookDirectory.resolve(for: open, home: home)?.path, notes.path)
        }
    }
}
