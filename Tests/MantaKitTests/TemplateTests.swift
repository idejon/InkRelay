import AppKit
import XCTest

@testable import InkRelay
@testable import MantaKit

final class TemplateTests: XCTestCase {
    func testTemplateRoundTrip() throws {
        let original = try Fixture.make(ruled: true)
            .applying(.insert(Region(300, 400, 800, 80), "Decisions"), to: 0)
        let ruled = try original.template(on: 0)
        XCTAssertEqual(ruled.title, "9 mm Ruled Line")
        XCTAssertEqual(original.embeddedTemplates(), [ruled])
        XCTAssertEqual(try original.changingTemplate(on: 0, to: ruled).bytes, original.bytes)
        let revised = try original.changingTemplate(on: 0, to: .white)
        let reopened = try Notebook(revised.bytes)
        let before = try original.page(0)
        let after = try reopened.page(0)
        XCTAssertEqual(after.title, "White")
        XCTAssertEqual(after.main, before.main)
        XCTAssertEqual(after.paths.records, before.paths.records)
        XCTAssertEqual(after.boxes.first?.text, "Decisions")
        for key in before.metadata.keys where !["BGLAYER", "PAGESTYLE"].contains(key) {
            XCTAssertEqual(before.metadata[key], after.metadata[key], key)
        }
        XCTAssertTrue(reopened.bytes.starts(with: original.bytes))
        XCTAssertEqual(reopened.footer["PAGE2"], original.footer["PAGE2"])
        XCTAssertEqual(reopened.footer["FUTURETAG"], "preserve")
        XCTAssertEqual(try reopened.template(on: 1), ruled)
        XCTAssertNil(try reopened.writingGuide(for: after).spacing)
        let expanded = try reopened.insertingPage(at: 1, template: ruled)
        let inserted = try expanded.page(1)
        XCTAssertEqual(try expanded.writingGuide(for: inserted).spacing, 106)
        XCTAssertTrue(inserted.main.allSatisfy { $0 == Canvas.clear })
        XCTAssertTrue(inserted.boxes.isEmpty)
        let key = "STYLE_" + ruled.id
        XCTAssertEqual(expanded.footer[key], original.footer[key])
        XCTAssertEqual(expanded.footer.keys.filter { $0 == key }.count, 1)
        let restored = try expanded.changingTemplate(on: 0, to: ruled)
        XCTAssertEqual(try restored.template(on: 0), ruled)
        XCTAssertEqual(try restored.page(0).main, before.main)
        if let output = ProcessInfo.processInfo.environment["INKRELAY_TEMPLATE"] {
            try expanded.bytes.write(to: URL(fileURLWithPath: output), options: .withoutOverwriting)
        }
    }

    func testDonorOnlyContributesPaper() throws {
        let donor = try Fixture.make(ruled: true).applying(
            .insert(Region(300, 400, 800, 80), "Private"), to: 0)
        let paper = try XCTUnwrap(donor.embeddedTemplates().first)
        let original = try Notebook.newMeeting()
        let updated = try original.changingTemplate(on: 0, to: paper).addingPage(template: paper)
        XCTAssertTrue(updated.isMeeting)
        XCTAssertEqual(updated.header["FILE_ID"], original.header["FILE_ID"])
        XCTAssertFalse(updated.footer.keys.contains("FUTURETAG"))
        XCTAssertEqual(try updated.template(on: 0), paper)
        XCTAssertEqual(try updated.template(on: 1), paper)
        for i in 0...1 {
            let page = try updated.page(i)
            XCTAssertTrue(page.main.allSatisfy { $0 == Canvas.clear })
            XCTAssertTrue(page.paths.records.isEmpty)
        }
        XCTAssertThrowsError(try updated.changingTemplate(on: -1, to: paper))
        XCTAssertThrowsError(try updated.changingTemplate(on: 2, to: paper))
    }

    func testUnsupportedBackgroundIsNeverReplacedOrBorrowed() throws {
        let original = try Fixture.make(ruled: true)
        for (key, value) in [
            ("PAGESTYLE", "user_custom"), ("PAGESTYLEMD5", "abc"), ("BGLAYER", "0"),
            ("LAYERSEQ", "MAINLAYER"), ("BGLAYER", try original.page(0).metadata["MAINLAYER"]),
        ] {
            var bytes = original.bytes
            var meta = try original.page(0).metadata
            var footer = original.footer
            meta[key] = value
            let page = bytes.add(meta.bytes)
            footer["PAGE1"] = String(page)
            footer["PAGE2"] = String(page)
            bytes.finish(footer)
            let unsupported = try Notebook(bytes)
            XCTAssertTrue(unsupported.embeddedTemplates().isEmpty, key)
            XCTAssertThrowsError(try unsupported.changingTemplate(on: 0, to: .white), key)
        }
    }

    func testAliasedInkAndAmbiguousReferencesStayPrivate() throws {
        let source = try Fixture.make(ruled: true)
        let page = try source.page(0)
        let style = "STYLE_" + page.metadata["PAGESTYLE"]
        var bytes = source.bytes
        var footer = source.footer
        var meta = page.metadata
        var layer = try bytes.fields(at: meta.address("BGLAYER"))
        layer["LAYERBITMAP"] = page.layer["LAYERBITMAP"]
        meta["BGLAYER"] = String(bytes.add(layer.bytes))
        footer[style] = page.layer["LAYERBITMAP"]
        footer["PAGE1"] = String(bytes.add(meta.bytes))
        bytes.finish(footer)
        let aliased = try Notebook(bytes)
        XCTAssertTrue(aliased.embeddedTemplates().isEmpty)
        XCTAssertThrowsError(try aliased.changingTemplate(on: 0, to: .white))
        var repeated = source.bytes
        repeated.finish(try Fields(source.footer.bytes + Data("<\(style):\(source.footer[style])>".utf8)))
        let duplicate = try Notebook(repeated)
        XCTAssertTrue(duplicate.embeddedTemplates().isEmpty)
        XCTAssertThrowsError(try duplicate.changingTemplate(on: 0, to: .white))
    }

    func testSharedStyleCollisionAndCorruptionAreRejected() throws {
        let donor = try Fixture.make(ruled: true)
        let paper = try donor.template(on: 0)
        let original = try Notebook.newMeeting()
        for block in [Data([0x62]), Canvas.encode([UInt8](repeating: Canvas.clear, count: Canvas.count))] {
            var bytes = original.bytes
            var footer = original.footer
            footer["STYLE_" + paper.id] = String(bytes.add(block))
            bytes.finish(footer)
            let conflicting = try Notebook(bytes)
            XCTAssertThrowsError(try conflicting.addingPage(template: paper))
            XCTAssertThrowsError(try conflicting.changingTemplate(on: 0, to: paper))
            XCTAssertEqual(conflicting.bytes, bytes)
        }
    }

    @MainActor
    func testTemplatePickerDraftHistoryAndAutosave() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Current.note")
        let source = folder.appendingPathComponent("Sampler.note")
        let original = try Fixture.make(ink: false)
        let donor = try Fixture.make(ruled: true)
        try original.bytes.write(to: url)
        try donor.bytes.write(to: source)
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let editor = Workspace(defaults: defaults, backups: folder.appendingPathComponent("Backups"))
        defer {
            editor.autosave.cancel()
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }
        editor.open(url, addToRecents: false)
        XCTAssertEqual(try editor.loadTemplates(from: source), 1)
        XCTAssertEqual(try editor.loadTemplates(from: source), 0)
        let ruled = try donor.template(on: 0)
        editor.newPageTemplate = ruled
        XCTAssertFalse(editor.changed)
        XCTAssertEqual(editor.source, url)
        let session = try XCTUnwrap(editor.writing)
        session.view.insertText("Agenda", replacementRange: session.view.selectedRange())
        editor.changeTemplate(on: 0, to: ruled)
        editor.autosaveNow()
        let saved = try Storage.read(url)
        XCTAssertEqual(try saved.template(on: 0), ruled)
        XCTAssertEqual(try saved.page(0).boxes.first?.text, "Agenda")
        XCTAssertNotNil(try saved.page(0).styles(for: 0))
        editor.undo()
        editor.autosaveNow()
        let undone = try Storage.read(url)
        XCTAssertEqual(try undone.template(on: 0), .white)
        XCTAssertEqual(try undone.page(0).typography.values, try saved.page(0).typography.values)
        editor.redo()
        XCTAssertEqual(editor.snapshot?.note.bytes, saved.bytes)
        editor.changeTemplate(on: 1, to: ruled)
        XCTAssertEqual(editor.number, 1)
        editor.addPage()
        XCTAssertEqual(editor.number, 2)
        XCTAssertEqual(editor.page?.title, ruled.title)
        editor.insertPage(at: 0, template: .white)
        XCTAssertEqual(editor.page?.title, "White")
        XCTAssertEqual(editor.newPageTemplate, ruled)
        editor.autosaveNow()
        XCTAssertEqual(try Data(contentsOf: source), donor.bytes)
        editor.newMeeting()
        XCTAssertEqual(editor.templates, [.white])
        XCTAssertEqual(editor.newPageTemplate, .white)
    }

    @MainActor
    func testSharedPaperAfterInsertionDeletionAndSave() async throws {
        let env = ProcessInfo.processInfo.environment
        let choices =
            try env["INKRELAY_PAGE_SAMPLE"].map {
                try Storage.read(URL(fileURLWithPath: $0)).embeddedTemplates()
            } ?? []
        let lines = choices.first { $0.id == "style_9mm_ruled_line_a5x2" }
        let ruled = try lines ?? Fixture.make(ruled: true).template(on: 0)
        let calendar = choices.first { $0.id == "style_weekly_calendar_a5x2" }
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let w = Workspace(
            defaults: defaults, backups: folder.appendingPathComponent("Backups"),
            startupFile: folder.appendingPathComponent("Startup.json"))
        defer {
            w.autosave.cancel()
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = folder.appendingPathComponent("Paper.note")
        let initial = try Notebook.newMeeting().changingTemplate(on: 0, to: ruled)
            .addingPage().addingPage(template: ruled)
        try initial.bytes.write(to: file)
        w.open(file, addToRecents: false)
        let first = try XCTUnwrap(w.writing?.view)
        let middle = calendar == nil ? "ruled lines" : "a weekly calendar"
        first.insertText(
            "Paper check\n1. This page should have ruled lines.\n2. The next page should show \(middle).\n3. The last page should have a white background.",
            replacementRange: first.selectedRange())
        w.save()
        let original = try Storage.read(file)
        let untouched = try original.page(0)
        w.changeTemplate(on: 2, to: .white)
        w.insertPage(at: 1, template: calendar ?? ruled)
        w.deletePage(at: 2)
        w.navigate(2)
        let last = try XCTUnwrap(w.writing?.view)
        let instructions =
            "Pen check\nDraw two separate horizontal lines below.\nLift the pen between lines. Leave both in place.\nSync this notebook back to the Mac."
        last.insertText(instructions, replacementRange: last.selectedRange())
        w.autosaveNow()
        XCTAssertTrue(w.safeToClose, w.autosaveError ?? "")
        let saved = try Storage.read(file)
        XCTAssertEqual(saved.fileID, original.fileID)
        XCTAssertEqual(saved.pageCount, 3)
        XCTAssertEqual(try saved.template(on: 0), ruled)
        XCTAssertEqual(try saved.template(on: 1), calendar ?? ruled)
        XCTAssertEqual(try saved.template(on: 2), .white)
        XCTAssertEqual(try saved.page(0).metadata.bytes, untouched.metadata.bytes)
        XCTAssertTrue(try saved.page(0).main == untouched.main)
        XCTAssertEqual(try saved.page(0).paths.records, untouched.paths.records)
        XCTAssertEqual(try saved.page(2).metadata["PAGEID"], try original.page(2).metadata["PAGEID"])
        XCTAssertEqual(try saved.page(2).boxes.map(\.text), [instructions])
        XCTAssertTrue(try saved.page(1).main.allSatisfy { $0 == Canvas.clear })
        let ids = try (0...2).map { try saved.page($0).metadata["PAGEID"] }
        XCTAssertEqual(Set(ids).count, 3)
        XCTAssertFalse(ids.contains(try original.page(1).metadata["PAGEID"]))
        if let path = env["INKRELAY_TEMPLATE_CHECK"] {
            guard lines != nil, calendar != nil
            else { return XCTFail("Choose a Manta sampler with weekly calendar and 9 mm ruled paper.") }
            try Storage.writeNew(saved, to: URL(fileURLWithPath: path))
        }
    }

    func testLocalBackgroundRoundTrip() throws {
        guard let path = ProcessInfo.processInfo.environment["INKRELAY_PAGE_SAMPLE"] else {
            throw XCTSkip("Optional read-only device notebook with two built-in templates")
        }
        let url = URL(fileURLWithPath: path)
        let note = try Storage.read(url)
        let choices = note.embeddedTemplates()
        XCTAssertGreaterThanOrEqual(choices.count, 2)
        let first = try note.template(on: 0)
        let other = try XCTUnwrap(choices.first { $0 != first })
        let updated = try note.changingTemplate(on: 0, to: other).addingPage(template: first)
        let restored = try Notebook(updated.bytes).changingTemplate(on: 0, to: first)
        XCTAssertEqual(try restored.page(0).main, try note.page(0).main)
        XCTAssertEqual(try restored.page(0).paths.records, try note.page(0).paths.records)
        XCTAssertEqual(try restored.template(on: 0), first)
        XCTAssertEqual(try restored.template(on: note.pageCount), first)
        // Exercise every live background on pages that already contain real ink.
        for index in 0..<note.pageCount {
            let before = try note.page(index)
            let paper = try note.template(on: index)
            let alternative = try XCTUnwrap(choices.first { $0 != paper })
            let revised = try note.changingTemplate(on: index, to: alternative)
                .insertingPage(at: index, template: paper).deletingPage(at: index)
            let reopened = try Notebook(revised.bytes)
            let after = try reopened.page(index)
            XCTAssertEqual(after.metadata["PAGEID"], before.metadata["PAGEID"])
            XCTAssertTrue(after.main == before.main)
            XCTAssertTrue(after.paths.records == before.paths.records)
            XCTAssertEqual(try reopened.template(on: index), alternative)
            for other in 0..<note.pageCount where other != index {
                let key = "PAGE\(other + 1)"
                XCTAssertEqual(reopened.footer[key], note.footer[key])
            }
        }
        XCTAssertTrue(try Data(contentsOf: url) == note.bytes)
    }
}
