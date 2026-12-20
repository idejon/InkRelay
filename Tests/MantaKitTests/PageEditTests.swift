import XCTest

@testable import InkRelay
@testable import MantaKit

final class PageEditTests: XCTestCase {
    func testOptionalDirtyMetadataNeverBlocksPlusOrText() throws {
        let original = try Fixture.make(ink: false)
        for dirty: String? in [nil, "", "false", "4294967295", "18446744073709551615", "21"] {
            var footer = original.footer
            footer.rewrite { key, value in
                if key == "DIRTY" { return dirty.map { (key, $0) } }
                return (key, value)
            }
            var data = original.bytes
            data.finish(footer)
            let opened = try Notebook(data)
            let result = try opened.addingPage().applying(.insert(Region(100, 100, 900, 80), "Review"), to: 2)
            XCTAssertEqual(result.pageCount, 3)
            XCTAssertEqual(result.footer.keys.contains("DIRTY"), dirty != nil)
            XCTAssertEqual(result.footer["DIRTY"], dirty ?? "")
            XCTAssertEqual(try result.page(2).boxes.first?.text, "Review")
            XCTAssertEqual(try result.deletingPage(at: 1).footer["DIRTY"], dirty ?? "")
        }
    }

    func testPageOrderAndStructuralRoundTrip() throws {
        let original = try Fixture.make(ruled: true)
            .applying(.insert(Region(300, 400, 800, 80), "First"), to: 0)
            .applying(.insert(Region(300, 400, 800, 80), "Last"), to: 1)
        let inserted = try original.insertingPage(at: 1)
        XCTAssertEqual(inserted.footer["PAGE1"], original.footer["PAGE1"])
        XCTAssertEqual(inserted.footer["PAGE3"], original.footer["PAGE2"])
        XCTAssertEqual(try inserted.page(0).boxes.first?.text, "First")
        XCTAssertTrue(try inserted.page(1).boxes.isEmpty)
        XCTAssertEqual(try inserted.page(2).boxes.first?.text, "Last")
        XCTAssertEqual(Set(try (0..<3).map { try inserted.page($0).metadata["PAGEID"] }).count, 3)
        let revised = try inserted.deletingPage(at: 0).insertingPage(at: 0).deletingPage(at: 1)
        let reopened = try Notebook(revised.bytes)
        XCTAssertEqual(reopened.pageCount, 2)
        XCTAssertTrue(try reopened.page(0).boxes.isEmpty)
        XCTAssertEqual(try reopened.page(1).boxes.first?.text, "Last")
        XCTAssertEqual(reopened.footer["FUTURETAG"], "preserve")
        XCTAssertEqual(reopened.header["FILE_ID"], original.header["FILE_ID"])
        XCTAssertTrue(reopened.bytes.starts(with: original.bytes))
        if let output = ProcessInfo.processInfo.environment["INKRELAY_PAGES"] {
            try reopened.bytes.write(to: URL(fileURLWithPath: output), options: .withoutOverwriting)
        }
    }

    func testIndexesFollowTheirPagesAndRemovedEntriesStayRemoved() throws {
        let source = try Fixture.make()
        var bytes = source.bytes
        let keyword = bytes.add(Data("<KEYWORDPAGE:2><KEYWORDSEQNO:1>".utf8))
        let sentinel = bytes.add(Data("<KEYWORDPAGE:0>".utf8))
        let entries =
            "<TITLE_0001a:100><KEYWORD_0002x:\(keyword)><KEYWORD_0002x:\(sentinel)><LINKI_0002a:300><LINKO_0002b:400>"
        let directory = try Fields(source.footer.bytes + Data(entries.utf8))
        bytes.finish(directory)
        let shifted = try Notebook(bytes).insertingPage(at: 0)
        XCTAssertEqual(shifted.header["FINALOPERATION_PAGE"], "2")
        XCTAssertEqual(shifted.footer["TITLE_0002a"], "100")
        XCTAssertEqual(shifted.footer["LINKI_0003a"], "300")
        XCTAssertEqual(shifted.footer["LINKO_0003b"], "400")
        var values = [String]()
        var copy = shifted.footer
        try copy.rewrite { key, value in
            if key == "KEYWORD_0003x" {
                let address = try XCTUnwrap(Int(value))
                values.append(try shifted.bytes.fields(at: address)["KEYWORDPAGE"])
            }
            return (key, value)
        }
        XCTAssertEqual(values, ["3", "0"])
        let dropped = try shifted.deletingPage(at: 1)
        XCTAssertEqual(dropped.footer["TITLE_0002a"], "")
        XCTAssertEqual(dropped.footer["LINKO_0002b"], "400")
        let last = try dropped.deletingPage(at: 1)
        XCTAssertFalse(last.footer.keys.contains { $0.hasPrefix("LINK") || $0.hasPrefix("KEYWORD_") })
        XCTAssertEqual(last.header["FINALOPERATION_PAGE"], "1")
    }

    func testBoundsAndInkConfirmation() throws {
        let note = try Notebook.newMeeting()
        XCTAssertThrowsError(try note.deletingPage(at: 0))
        XCTAssertThrowsError(try note.insertingPage(at: -1))
        XCTAssertThrowsError(try note.insertingPage(at: 2))
        XCTAssertTrue(try note.addingPage().deletingPage(at: 1).isMeeting)
        let edited = try Fixture.make().applying(.erase(Region(90, 90, 140, 140)), to: 0)
        XCTAssertThrowsError(try edited.deletingPage(at: 2))
        XCTAssertTrue(try edited.insertingPage(at: 0).deletingPage(at: 2).hasFlattenedInk)
    }

    @MainActor
    func testInsertDeleteAndHistoryFocus() async throws {
        let w = Workspace()
        w.newMeeting()
        w.deletePage(at: 0)
        XCTAssertEqual(w.count, 1)
        let view = try XCTUnwrap(w.writing?.view)
        view.insertText("Keep me", replacementRange: view.selectedRange())
        w.addPage()
        w.addPage()
        w.navigate(0)
        w.insertPage(at: 1)
        XCTAssertEqual(w.number, 1)
        XCTAssertEqual(w.count, 4)
        XCTAssertNotNil(w.writing)
        w.undo()
        XCTAssertEqual(w.number, 0)
        XCTAssertEqual(w.draft, "Keep me")
        w.redo()
        XCTAssertEqual(w.number, 1)
        w.navigate(3)
        let visible = w.page?.metadata["PAGEID"]
        w.deletePage(at: 0)
        XCTAssertEqual(w.count, 3)
        XCTAssertEqual(w.number, 2)
        XCTAssertEqual(w.page?.metadata["PAGEID"], visible)
        w.undo()
        XCTAssertEqual(w.number, 0)
        XCTAssertEqual(w.draft, "Keep me")
        w.redo()
        XCTAssertEqual(w.page?.metadata["PAGEID"], visible)
        w.deletePage(at: 2)
        XCTAssertEqual(w.number, 1)
        w.undo()
        XCTAssertEqual(w.number, 2)
        XCTAssertEqual(w.page?.metadata["PAGEID"], visible)
    }

    @MainActor
    func testAutosaveUndoRedoAndExternalConflict() async throws {
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Test.note")
        let original = try Fixture.make()
        try original.bytes.write(to: url)
        let w = Workspace(
            defaults: try XCTUnwrap(UserDefaults(suiteName: id)), backups: folder.appendingPathComponent("backups"))
        w.open(url, addToRecents: false)
        w.insertPage(at: 1)
        w.autosaveNow()
        XCTAssertEqual(try Storage.read(url).pageCount, 3)
        w.undo()
        w.autosaveNow()
        XCTAssertTrue(w.safeToClose)
        XCTAssertEqual(try Storage.read(url).bytes, original.bytes)
        w.redo()
        w.autosaveNow()
        w.deletePage(at: 0)
        w.autosaveNow()
        XCTAssertEqual(try Storage.read(url).pageCount, 2)
        w.undo()
        w.autosaveNow()
        XCTAssertEqual(try Storage.read(url).pageCount, 3)
        XCTAssertFalse(w.conflict)
        w.redo()
        try original.bytes.write(to: url, options: .atomic)
        w.autosaveNow()
        XCTAssertTrue(w.conflict)
        XCTAssertEqual(try Storage.read(url).bytes, original.bytes)
        XCTAssertThrowsError(
            try Storage.save(try Fixture.make(ink: false), base: original, to: url, backupFolder: w.backups))
    }

    func testLocalPageEditRoundTrip() throws {
        guard let input = ProcessInfo.processInfo.environment["INKRELAY_PAGE_SAMPLE"] else {
            throw XCTSkip("Optional local notebook, read only")
        }
        let original = try Storage.read(URL(fileURLWithPath: input))
        let expanded = try original.addingPage().insertingPage(at: 0)
        let restored = try expanded.deletingPage(at: 0).deletingPage(at: original.pageCount)
        XCTAssertEqual(restored.pageCount, original.pageCount)
        for i in 0..<original.pageCount {
            XCTAssertEqual(try restored.page(i).metadata.bytes, try original.page(i).metadata.bytes)
            XCTAssertEqual(try restored.page(i).main, try original.page(i).main)
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: input)), original.bytes)
    }
}
