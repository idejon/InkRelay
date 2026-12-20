import XCTest

@testable import MantaKit

final class NotebookTests: XCTestCase {
    func testFileComparisonChecksEveryChunkAndRejectsLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Compare.note")
        let seed = try Fixture.make()
        var bytes = seed.bytes
        bytes.add(Data(repeating: 42, count: 700_000))
        bytes.finish(seed.footer)
        let note = try Notebook(bytes)
        try bytes.write(to: file)
        XCTAssertTrue(try Storage.matches(note, at: file))
        for position in [0, 262143, 262144, bytes.count / 2, bytes.count - 1] {
            var other = bytes
            other[position] ^= 1
            try other.write(to: file)
            XCTAssertFalse(try Storage.matches(note, at: file))
        }
        try bytes.dropLast().write(to: file)
        XCTAssertFalse(try Storage.matches(note, at: file))
        try (bytes + Data([0])).write(to: file)
        XCTAssertFalse(try Storage.matches(note, at: file))
        try bytes.write(to: file)
        let link = root.appendingPathComponent("Link.note")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try Storage.matches(note, at: link))
        XCTAssertThrowsError(try Storage.save(note.addingPage(), base: note, to: link, backupFolder: root))
        XCTAssertEqual(try Storage.read(file).bytes, bytes)
    }

    func testFailedWritesNeverPublishAnIncompleteNotebook() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Backup.note")
        let note = try Fixture.make()
        XCTAssertThrowsError(
            try Storage.stage(note, nextTo: url) { handle, bytes in
                try handle.write(contentsOf: bytes.prefix(100))
                throw POSIXError(.ENOSPC)
            }
        ) { XCTAssertEqual(($0 as? POSIXError)?.code, .ENOSPC) }
        XCTAssertThrowsError(
            try Storage.stage(note, nextTo: url) { handle, bytes in
                try handle.write(contentsOf: bytes.dropLast())
            }
        ) { XCTAssertEqual($0 as? NoteError, .verification) }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        try Storage.writeNew(note, to: url)
        XCTAssertThrowsError(try Storage.writeNew(note.addingPage(), to: url))
        XCTAssertEqual(try Storage.read(url).bytes, note.bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["Backup.note"])
    }

    func testRunBoundariesAndEveryTone() throws {
        for n in [1, 2, 127, 128, 129, 255, 256, 257, 16383, 16384, 16385, 32769] {
            let bytes = [UInt8](repeating: 98, count: n) + Array(UInt8.min...UInt8.max)
            XCTAssertEqual(try Canvas.decode(Canvas.encode(bytes), count: bytes.count), bytes)
        }
        XCTAssertEqual(try Canvas.decode(Data([97, 255]), count: 16384).count, 16384)
        XCTAssertEqual(try Canvas.decode(Data([98, 128, 97, 0]), count: 129).last, 97)
    }

    func testRefusesCorruptLengths() throws {
        for data in [Data(), Data([1, 2, 3]), Data([97, 255]), Data([0, 1]), Data([0, 99])] {
            XCTAssertThrowsError(try Canvas.decode(data, count: 10))
        }
        XCTAssertThrowsError(try PathTable(Data([1, 0, 0, 0, 255, 255, 255, 255])))
        XCTAssertThrowsError(try Fields(Data("<BAD:no end".utf8)))
        XCTAssertThrowsError(try Region(Int.max, 0, 1, 1))
        XCTAssertThrowsError(try Region(0, 0, -1, 10))
    }

    func testRejectsBrokenFooterAndOtherVersions() throws {
        let input = try Fixture.make().bytes
        for n in [0, 1, 20, 24, 100, input.count - 1] { XCTAssertThrowsError(try Notebook(input.prefix(n))) }
        var bad = input
        bad.replaceSubrange((bad.count - 4)..<bad.count, with: [255, 255, 255, 255])
        XCTAssertThrowsError(try Notebook(bad))
        bad = input
        bad[23] = 57
        XCTAssertThrowsError(try Notebook(bad))
    }

    func testTextRoundTripPreservesReferences() throws {
        let source = try Fixture.make()
        let region = try Region(350, 180, 1200, 64)
        let inserted = try source.applying(.insert(region, "Draft"), to: 0)
        let revised = try inserted.applying(.replace(box: 0, text: "Review café — 10:30"), to: 0)
        XCTAssertTrue(revised.bytes.starts(with: source.bytes))
        XCTAssertEqual(revised.footer["FUTURETAG"], "preserve")
        XCTAssertEqual(revised.footer["PAGE2"], source.footer["PAGE2"])
        let page = try revised.page(0)
        XCTAssertEqual(page.boxes.first?.text, "Review café — 10:30")
        XCTAssertEqual(page.boxes.first?.region, region)
        XCTAssertNotEqual(try inserted.page(0).main, page.main)
        XCTAssertEqual(page.main[100 * Canvas.width + 100], Canvas.ink)
        XCTAssertEqual(try revised.image(0).width, Canvas.width)
        XCTAssertThrowsError(try revised.applying(.insert(region, "Overlapping"), to: 0))
        XCTAssertThrowsError(try revised.applying(.erase(region), to: 0))
        XCTAssertThrowsError(
            try revised.applying(.replace(box: 0, text: String(repeating: "W", count: 180)), to: 0))
        XCTAssertThrowsError(try revised.applying(.replace(box: 0, text: "bad\nline"), to: 0))
        if let path = ProcessInfo.processInfo.environment["INKRELAY_FIXTURE"] {
            try revised.bytes.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
    }

    func testInkBoundsAndCollisions() throws {
        let doc = try Fixture.make()
        let area = try Region(100, 100, 130, 130)
        let moved = try doc.applying(.transfer(area, x: 400, y: 100, copy: false), to: 0)
        XCTAssertEqual(try moved.page(0).main[100 * Canvas.width + 400], Canvas.ink)
        XCTAssertTrue(try area.isClear(in: moved.page(0).main))
        let duplicate = try doc.applying(.transfer(area, x: 400, y: 100, copy: true), to: 0)
        XCTAssertFalse(try area.isClear(in: duplicate.page(0).main))
        XCTAssertThrowsError(try duplicate.applying(.transfer(area, x: 400, y: 100, copy: true), to: 0))
        XCTAssertThrowsError(try doc.applying(.transfer(area, x: 1900, y: 0, copy: false), to: 0))
        XCTAssertTrue(try area.isClear(in: doc.applying(.erase(area), to: 0).page(0).main))
    }

    func testExternalChangeAndBackup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("test.note")
        let backups = dir.appendingPathComponent("backups")
        let original = try Fixture.make()
        try original.bytes.write(to: url)
        let experimental = try original.applying(.insert(Region(500, 500, 500, 64), "First"), to: 1)
        let ink = try original.applying(.erase(Region(100, 100, 130, 130)), to: 0)
        XCTAssertThrowsError(try Storage.save(ink, base: original, to: url, backupFolder: backups))
        try Storage.save(experimental, base: original, to: url, backupFolder: backups)
        let base = try Notebook(experimental.bytes)
        try base.bytes.write(to: url)
        let changed = try base.applying(.replace(box: 0, text: "Second"), to: 1)
        let backup = try Storage.save(changed, base: base, to: url, backupFolder: backups)
        XCTAssertEqual(try Data(contentsOf: backup), base.bytes)
        XCTAssertEqual(try Data(contentsOf: url), changed.bytes)
        XCTAssertThrowsError(try Storage.save(base, base: base, to: url, backupFolder: backups))
        XCTAssertThrowsError(try Storage.export(base, to: url))
        let copy = dir.appendingPathComponent("copy.note")
        try Storage.export(changed, to: copy)
        XCTAssertNotEqual(try Storage.read(copy).header["FILE_ID"], base.header["FILE_ID"])
        XCTAssertEqual(try Data(contentsOf: url), changed.bytes)
    }

    func testHistoricalBoxDoesNotWin() throws {
        let source = try Fixture.make(ink: false)
        let rect = try Region(320, 540, 900, 64)
        let note = try source.applying(.insert(rect, "Current"), to: 0)
        let page = try note.page(0)
        var history = page.paths
        let stale = try TextBox.make("Stale", region: rect, sequence: 0)
        history.records.insert(stale, at: 0)
        var bytes = note.bytes
        var metadata = page.metadata
        var footer = note.footer
        metadata["TOTALPATH"] = String(bytes.add(history.bytes))
        footer["PAGE1"] = String(bytes.add(metadata.bytes))
        bytes.finish(footer)
        let restored = try Notebook(bytes)
        XCTAssertEqual(try restored.page(0).boxes.first?.text, "Current")
        XCTAssertThrowsError(try restored.applying(.replace(box: 0, text: "Old"), to: 0))
        let edited = try restored.applying(.replace(box: 1, text: "New"), to: 0)
        XCTAssertEqual(try edited.page(0).paths.records.first, stale)
        XCTAssertEqual(try edited.page(0).boxes.first?.text, "New")
    }

    func testMalformedAndTruncatedPathsDoNotCrash() throws {
        let record = try TextBox.make("Valid", region: Region(100, 200, 800, 64), sequence: 0)
        for n in stride(from: 0, to: 483, by: 11) {
            XCTAssertNil(TextBox(record: record.prefix(n), index: 0))
        }
        var truncated = record
        truncated.replaceSubrange(479..<483, with: [255, 255, 255, 255])
        XCTAssertNil(TextBox(record: truncated, index: 0))
        let held = try Canvas.decode(Data([97, 128, 97, 255]), count: 384)
        XCTAssertEqual(held, [UInt8](repeating: 97, count: 384))
    }

    // Private integration check. The file is read only and no text is logged.
    func testLocalNotebook() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["INKRELAY_SAMPLE"] else { throw XCTSkip("Optional device fixture") }
        let note = try Storage.read(URL(fileURLWithPath: path))
        for i in 0..<note.pageCount {
            _ = try note.image(i)
            let guide = try note.writingGuide(for: note.page(i))
            if let start = guide.start { XCTAssertTrue(start.isClear(in: try note.page(i).main)) }
        }
        let page = try note.page(1)
        let box = try XCTUnwrap(page.boxes.first)
        XCTAssertEqual(box.id, Int(env["INKRELAY_BOX"] ?? "219"))
        let changed = try note.applying(.replace(box: box.id, text: "Mac revision"), to: 1)
        let updated = try changed.page(1)
        XCTAssertEqual(updated.boxes.first?.text, "Mac revision")
        for i in page.paths.records.indices where i != box.id {
            XCTAssertTrue(page.paths.records[i] == updated.paths.records[i])
        }
        if let output = env["INKRELAY_OUTPUT"] {
            try changed.bytes.write(to: URL(fileURLWithPath: output), options: .withoutOverwriting)
        }
    }
}
