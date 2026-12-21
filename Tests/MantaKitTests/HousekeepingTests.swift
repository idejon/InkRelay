import AppKit
import XCTest

@testable import InkRelay
@testable import MantaKit

/// Cleanup removes only what InkRelay wrote, only when it is old, and never
/// a copy the user could still want.
final class HousekeepingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let manager = FileManager.default

    private func scratch() throws -> URL {
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    @discardableResult
    private func file(
        _ name: String, in folder: URL, days: Double, contents: Data = Data("copy".utf8)
    ) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try contents.write(to: url)
        try age(url, days: days)
        return url
    }

    /// One backup of `note` for each age, keyed by that age.
    private func copies(
        of note: Notebook, in folder: URL, days: [Double], name: () -> String
    ) throws -> [Double: URL] {
        var urls = [Double: URL]()
        for age in days { urls[age] = try file(name(), in: folder, days: age, contents: note.bytes) }
        return urls
    }

    private func age(_ url: URL, days: Double) throws {
        try manager.setAttributes(
            [.modificationDate: now.addingTimeInterval(-days * 86_400)], ofItemAtPath: url.path)
    }

    private func backup(_ title: String) -> String { "\(title) – \(UUID().uuidString).note" }

    private func names(_ folder: URL) -> [String] {
        ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func testOldBackupsExpireButTheNewestFiveOfEachNotebookStay() throws {
        let folder = try scratch()
        let first = try Fixture.make()
        let weekly = try copies(of: first, in: folder, days: [1, 10, 40, 50, 60, 70, 80, 95]) {
            backup("Weekly")
        }
        try copies(of: try first.withNewIdentity(), in: folder, days: [100, 200, 300]) { backup("Budget") }
        // Another notebook with the same name, from another folder. It has its own five.
        let namesake = try copies(
            of: try first.withNewIdentity(), in: folder, days: [110, 111, 112, 113, 114, 115]
        ) { backup("Weekly") }
        // Copies from before backups carried a name: two notebooks, three copies each.
        for days in [[400.0, 401, 402], [403, 404, 405]] {
            try copies(of: try first.withNewIdentity(), in: folder, days: days) {
                UUID().uuidString + ".note"
            }
        }
        // A duplicate made to experiment on has the original's ID and another name.
        try copies(of: first, in: folder, days: [150, 151, 152]) { backup("Weekly copy") }
        // A clock that ran ahead for a while. Copies dated in the future stay and take
        // none of the five places, so the real newest copies are not pushed out.
        let ahead = try copies(
            of: try first.withNewIdentity(), in: folder, days: [-9, -8, -7, -6, -5, 40, 41, 42, 43, 44, 45]
        ) { backup("Ahead") }
        // Copies that do not open as notebooks are never chosen, however many and however old.
        for days in [500.0, 501, 502, 503, 504, 505, 506] {
            try file(backup("Damaged"), in: folder, days: days)
        }
        // Never candidates: other files, a folder, and links to a notebook elsewhere.
        try file("notes.txt", in: folder, days: 500)
        let outside = try file(
            "Outside.note", in: try scratch(), days: 500, contents: try first.withNewIdentity().bytes)
        try manager.createDirectory(
            at: folder.appendingPathComponent(backup("Folder")), withIntermediateDirectories: true)
        for _ in 0..<6 {
            try manager.createSymbolicLink(
                at: folder.appendingPathComponent(backup("Linked")), withDestinationURL: outside)
        }

        // The temporary folder has two spellings, so compare names.
        func expired(_ days: Int) -> Set<String> {
            Set(Housekeeping.expiredBackups(in: folder, days: days, now: now).map(\.lastPathComponent))
        }
        func named(_ urls: URL?...) -> Set<String> { Set(urls.compactMap { $0?.lastPathComponent }) }
        XCTAssertEqual(expired(30), named(weekly[70], weekly[80], weekly[95], namesake[115], ahead[45]))
        XCTAssertEqual(expired(30).count, 5)
        XCTAssertEqual(expired(90), named(weekly[95], namesake[115]))
        XCTAssertEqual(expired(90).count, 2)
        XCTAssertEqual(expired(365), [])
        XCTAssertEqual(Housekeeping.expiredBackups(in: folder, days: 0, now: now), [])
        XCTAssertEqual(Housekeeping.expiredBackups(in: folder, days: -1, now: now), [])
        XCTAssertEqual(
            Housekeeping.expiredBackups(in: folder.appendingPathComponent("Missing"), days: 30, now: now), [])
        XCTAssertEqual(
            Housekeeping.periods.map(Housekeeping.label), ["Forever", "30 days", "90 days", "1 year"])

        XCTAssertEqual(Housekeeping.notebook(of: try XCTUnwrap(weekly[1])), first.fileID)
        XCTAssertNotEqual(Housekeeping.notebook(of: try XCTUnwrap(namesake[110])), first.fileID)
        XCTAssertNil(Housekeeping.notebook(of: folder.appendingPathComponent("notes.txt")))
        XCTAssertNil(Housekeeping.notebook(of: folder.appendingPathComponent("Missing.note")))
    }

    func testStagingFilesAreRemovedOnlyWhenAbandoned() throws {
        let folder = try scratch()
        let old = try file(".inkrelay-" + UUID().uuidString, in: folder, days: 2)
        let running = try file(".inkrelay-" + UUID().uuidString, in: folder, days: 0.5)
        let other = try file(".inkrelay-notes", in: folder, days: 30)
        let hidden = try file(".DS_Store", in: folder, days: 30)
        let note = try file("Meeting.note", in: folder, days: 30)
        let outside = try file("Elsewhere.note", in: try scratch(), days: 30)
        let link = folder.appendingPathComponent(".inkrelay-" + UUID().uuidString)
        try manager.createSymbolicLink(at: link, withDestinationURL: outside)
        let directory = folder.appendingPathComponent(".inkrelay-" + UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try age(directory, days: 30)

        XCTAssertEqual(
            Housekeeping.abandonedStagingFiles(in: folder, now: now).map(\.lastPathComponent),
            [old.lastPathComponent])
        XCTAssertEqual(Housekeeping.removeAbandonedStagingFiles(in: folder, now: now), 1)
        XCTAssertFalse(manager.fileExists(atPath: old.path))
        for kept in [running, other, hidden, note, outside, directory] {
            XCTAssertTrue(manager.fileExists(atPath: kept.path), kept.lastPathComponent)
        }
        XCTAssertNotNil(try? manager.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertEqual(Housekeeping.removeAbandonedStagingFiles(in: folder, now: now), 0)
    }

    @MainActor
    func testRecoverySweepKeepsEveryDraftTheBrowserOffers() async throws {
        let root = try scratch()
        func session() throws -> URL {
            let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        func manifest(_ id: UUID, in folder: URL) throws {
            let record = DraftRecord(notebook: id, title: "Review", page: 0, text: nil, flattened: false)
            try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("draft.json"))
        }

        // A draft the browser offers, with an old stray notebook and a recent one beside it.
        let offered = try session()
        let baseline = UUID()
        try manifest(baseline, in: offered)
        let kept = try file(baseline.uuidString + ".note", in: offered, days: 90)
        let stray = try file(UUID().uuidString + ".note", in: offered, days: 90)
        let recent = try file(UUID().uuidString + ".note", in: offered, days: 0.5)

        // The same, with the baseline's name in lower case. It is still the one the manifest names.
        let lowercase = try session()
        let second = UUID()
        try manifest(second, in: lowercase)
        let keptToo = try file(second.uuidString.lowercased() + ".note", in: lowercase, days: 90)

        // A checkpoint that stopped before its manifest was written.
        let interrupted = try session()
        try file(UUID().uuidString + ".note", in: interrupted, days: 3)
        try file(".inkrelay-" + UUID().uuidString, in: interrupted, days: 3)

        // A manifest that cannot be read. Leave everything for a person to inspect.
        let unreadable = try session()
        try file("draft.json", in: unreadable, days: 90, contents: Data("not json".utf8))
        let unknown = try file(UUID().uuidString + ".note", in: unreadable, days: 90)
        let unknownStaging = try file(".inkrelay-" + UUID().uuidString, in: unreadable, days: 90)

        // A manifest that is a link, here to nothing. The same applies.
        let linked = try session()
        try manager.createSymbolicLink(
            at: linked.appendingPathComponent("draft.json"),
            withDestinationURL: root.appendingPathComponent("gone.json"))
        let behindLink = try file(UUID().uuidString + ".note", in: linked, days: 90)

        // An empty session folder: another copy of the app may have made it a moment ago.
        let fresh = try session()
        let forgotten = try session()

        // Not InkRelay's: another folder name, and a user file inside a session.
        let foreign = root.appendingPathComponent("Other", isDirectory: true)
        try manager.createDirectory(at: foreign, withIntermediateDirectories: true)
        let theirs = try file(UUID().uuidString + ".note", in: foreign, days: 90)
        let userFile = try file("Notes.note", in: offered, days: 90)

        // Adding a file changes its folder's date, so set those last.
        for folder in [offered, lowercase, interrupted, unreadable, linked, forgotten] {
            try age(folder, days: 3)
        }
        try age(fresh, days: 0.5)

        // The session in use, even when its files look old.
        let store = DraftStore(root: root)
        try store.checkpoint(try Fixture.make(), revision: 1, title: "Live", page: 0, text: nil)
        let live = try XCTUnwrap(
            names(root).map { root.appendingPathComponent($0) }.first { store.isActive($0) })
        let liveStray = try file(UUID().uuidString + ".note", in: live, days: 90)
        for name in names(live) { try age(live.appendingPathComponent(name), days: 90) }
        try age(live, days: 90)

        store.sweep(now: now)

        for url in [stray, interrupted, forgotten] {
            XCTAssertFalse(manager.fileExists(atPath: url.path), url.lastPathComponent)
        }
        for url in [
            kept, recent, keptToo, unknown, unknownStaging, behindLink, fresh, theirs, userFile, liveStray,
        ] {
            XCTAssertTrue(manager.fileExists(atPath: url.path), url.lastPathComponent)
        }
        XCTAssertEqual(names(lowercase), [keptToo.lastPathComponent, "draft.json"].sorted())
        XCTAssertEqual(names(unreadable).count, 3)
        XCTAssertEqual(names(linked).count, 2)
        XCTAssertEqual(names(live).count, 3)
        let pending = try store.pending()
        XCTAssertTrue(pending.contains { $0.id.lastPathComponent == offered.lastPathComponent })
        XCTAssertEqual(
            pending.first { $0.id.lastPathComponent == offered.lastPathComponent }?.file.lastPathComponent,
            kept.lastPathComponent)
        XCTAssertFalse(pending.contains { $0.id.lastPathComponent == unreadable.lastPathComponent })

        // A second pass finds nothing more to do.
        let before = names(root).flatMap { names(root.appendingPathComponent($0)) }
        store.sweep(now: now)
        XCTAssertEqual(names(root).flatMap { names(root.appendingPathComponent($0)) }, before)
        XCTAssertTrue(manager.fileExists(atPath: fresh.path))
    }

    @MainActor
    func testTidyRetiresOldBackupsThroughItsHandlerAndFollowsThePreference() async throws {
        let folder = try scratch()
        let backups = folder.appendingPathComponent("Backups", isDirectory: true)
        try manager.createDirectory(at: backups, withIntermediateDirectories: true)
        let note = try Fixture.make()
        var copies = [URL]()
        for days in [40.0, 50, 60, 70, 80, 90, 100] {
            copies.append(try file(backup("Weekly"), in: backups, days: days, contents: note.bytes))
        }
        let staging = try file(".inkrelay-" + UUID().uuidString, in: backups, days: 2)
        let defaults = ScratchDefaults()
        let w = Workspace(
            defaults: defaults, backups: backups, startupFile: folder.appendingPathComponent("Startup.json"))
        XCTAssertEqual(w.backupDays, 30)
        var retired = [URL]()
        w.retire = { retired.append($0) }

        w.tidy(now: now)
        XCTAssertEqual(
            Set(retired.map(\.lastPathComponent)), Set(copies.suffix(2).map(\.lastPathComponent)))
        XCTAssertEqual(retired.count, 2)
        XCTAssertFalse(manager.fileExists(atPath: staging.path))
        // The handler decides what happens to a backup. Nothing else removes one.
        XCTAssertEqual(names(backups).count, 7)

        retired = []
        w.backupDays = 0
        w.tidy(now: now)
        XCTAssertEqual(retired, [])
        XCTAssertEqual(Workspace(defaults: defaults, backups: backups).backupDays, 0)
        defaults.set(17, forKey: "backups.keepDays")
        XCTAssertEqual(Workspace(defaults: defaults, backups: backups).backupDays, 30)

        // A handler that fails does not stop the pass. Each backup is still offered once.
        w.backupDays = 30
        var offered = 0
        w.retire = { _ in
            offered += 1
            throw CocoaError(.fileWriteNoPermission)
        }
        w.tidy(now: now)
        XCTAssertEqual(offered, 2)
        XCTAssertEqual(names(backups).count, 7)
    }

    @MainActor
    func testOpeningANotebookRemovesAbandonedStagingFilesBesideIt() async throws {
        let folder = try scratch()
        let url = folder.appendingPathComponent("Meeting.note")
        let note = try Fixture.make()
        try note.bytes.write(to: url)
        let old = try file(".inkrelay-" + UUID().uuidString, in: folder, days: 2)
        // Ages are measured against the real clock here.
        try manager.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-2 * 86_400)], ofItemAtPath: old.path)
        let running = folder.appendingPathComponent(".inkrelay-" + UUID().uuidString)
        try Data("writing".utf8).write(to: running)

        let w = Workspace(defaults: ScratchDefaults(), backups: folder.appendingPathComponent("Backups"))
        w.open(url, addToRecents: false)
        XCTAssertEqual(w.count, 2)
        XCTAssertEqual(names(folder), [running.lastPathComponent, "Meeting.note"].sorted())
        XCTAssertEqual(try Data(contentsOf: url), note.bytes)
    }
}
