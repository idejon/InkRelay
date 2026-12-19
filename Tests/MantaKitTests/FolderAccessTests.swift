import Foundation
import XCTest

@testable import InkRelay

final class FolderAccessTests: XCTestCase {
    @MainActor
    private func fixture(_ body: (UserDefaults, URL) throws -> Void) throws {
        let name = "InkRelay-tests-" + UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        let root = FileManager.default.temporaryDirectory.appending(path: name)
        let folder = root.appending(path: "Supernote/Note", directoryHint: .isDirectory)
        defer {
            preferences.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try body(preferences, folder)
    }

    @MainActor
    func testCancelAndIndividualFilesAvoidContainerAccess() async throws {
        try fixture { prefs, _ in
            let access = FolderAccess(defaults: prefs)
            var prompts = 0
            for choice in [FolderAccess.Choice.cancel, .individualFiles, .useFolder] {
                let result = try access.destination(
                    discover: {
                        XCTFail("Probed container without consent")
                        return nil
                    },
                    ask: {
                        prompts += 1
                        return choice
                    },
                    select: {
                        XCTFail("Unexpected folder picker")
                        return nil
                    })
                XCTAssertEqual(result, prompts == 1 ? .cancel : .individualFiles)
            }
            XCTAssertEqual(prompts, 2)
        }
    }

    @MainActor
    func testDiscoveryOnlyAfterFirstConsent() async throws {
        try fixture { prefs, folder in
            var events = [String]()
            for _ in 0..<2 {
                let access = FolderAccess(defaults: prefs)
                let result = try access.destination(
                    discover: {
                        events.append("discover")
                        return folder
                    },
                    ask: {
                        events.append("ask")
                        return .useFolder
                    },
                    select: {
                        XCTFail("Already discovered")
                        return nil
                    })
                XCTAssertEqual(result, .folder(folder))
            }
            XCTAssertEqual(events, ["ask", "discover", "discover"])
        }
    }

    @MainActor
    func testManualSelectionSurvivesRelaunchUntilForgotten() async throws {
        try fixture { prefs, folder in
            let selected = try FolderAccess(defaults: prefs).destination(
                discover: { nil }, ask: { .useFolder }, select: { folder })
            XCTAssertEqual(selected, .folder(folder))
            let reopened = FolderAccess(defaults: prefs)
            let restored = try reopened.destination(
                discover: {
                    XCTFail("Do not scan with a bookmark")
                    return nil
                },
                ask: {
                    XCTFail("Unexpected prompt")
                    return .cancel
                }, select: { nil })
            guard case .folder(let found) = restored else { return XCTFail("Folder missing") }
            var relationship = FileManager.URLRelationship.other
            try FileManager.default.getRelationship(&relationship, ofDirectoryAt: folder, toItemAt: found)
            XCTAssertEqual(relationship, .same)
            reopened.forget()
            let after = try FolderAccess(defaults: prefs).destination(
                discover: { folder }, ask: { .cancel }, select: { nil })
            XCTAssertEqual(after, .individualFiles)
        }
    }

    @MainActor
    func testDenialDoesNotRepeatedlyAskOrGrantParentAccess() async throws {
        try fixture { prefs, folder in
            let access = FolderAccess(defaults: prefs)
            XCTAssertThrowsError(try access.remember(folder.deletingLastPathComponent()))
            let attempt = try access.destination(discover: { nil }, ask: { .useFolder }, select: { nil })
            XCTAssertEqual(attempt, .cancel)
            let retry = try access.destination(
                discover: {
                    XCTFail("Unexpected probe")
                    return nil
                }, ask: { .cancel }, select: { folder })
            XCTAssertEqual(retry, .individualFiles)
        }
    }
}
