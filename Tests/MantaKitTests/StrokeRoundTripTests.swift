import Foundation
import XCTest

@testable import MantaKit

/// Compare the exact notebook sent to the tablet with the file returned by Partner.
/// The device operator must still confirm the selected eraser and the visible result.
final class StrokeRoundTripTests: XCTestCase {
    private enum Result: Equatable {
        case differentNotebook, unchanged, changedPages, changedText, missingInk, missingEraseOrMark
        case unchangedPaths, editedInk
    }

    private func nonTextPaths(_ page: Page) -> [Data] {
        page.paths.records.enumerated().compactMap { index, record in
            TextBox(record: record, index: index) == nil ? record : nil
        }
    }

    private func compare(_ sent: Notebook, _ returned: Notebook) throws -> Result {
        guard sent.fileID == returned.fileID else { return .differentNotebook }
        guard sent.bytes != returned.bytes else { return .unchanged }
        guard sent.pageCount == returned.pageCount else { return .changedPages }
        for index in 0..<sent.pageCount {
            let a = try sent.page(index)
            let b = try returned.page(index)
            guard a.metadata["PAGEID"] == b.metadata["PAGEID"],
                try sent.template(on: index) == returned.template(on: index)
            else { return .changedPages }
            guard a.boxes.map(\.text) == b.boxes.map(\.text) else { return .changedText }
            let before = nonTextPaths(a)
            let after = nonTextPaths(b)
            if index != sent.pageCount - 1 {
                guard a.main == b.main, before == after else { return .changedPages }
                continue
            }
            guard !a.boxes.isEmpty, !before.isEmpty, !after.isEmpty else { return .missingInk }
            guard before != after else { return .unchangedPaths }
            // Ignore text reflow in either rendition. Count only changes to blank paper.
            var left = a.main
            var right = b.main
            for box in a.boxes + b.boxes {
                box.region.clear(&left)
                box.region.clear(&right)
            }
            let erased = left.indices.contains { left[$0] != Canvas.clear && right[$0] == Canvas.clear }
            let added = left.indices.contains { left[$0] == Canvas.clear && right[$0] != Canvas.clear }
            guard erased && added else { return .missingEraseOrMark }
        }
        return .editedInk
    }

    func testLocalStrokeRoundTrip() throws {
        let env = ProcessInfo.processInfo.environment
        guard let sent = env["INKRELAY_SENT"], let returned = env["INKRELAY_RETURNED"] else {
            throw XCTSkip("Optional local before and after copies of an erase-and-mark test")
        }
        let result = try compare(
            Storage.read(URL(fileURLWithPath: sent)), Storage.read(URL(fileURLWithPath: returned)))
        XCTAssertEqual(result, .editedInk, "Check the notebook identity, sync status and final page.")
    }

    func testRejectsStaleCopyAndWrongNotebook() throws {
        let sent = try Fixture.make()
        XCTAssertEqual(try compare(sent, sent), .unchanged)
        XCTAssertEqual(try compare(sent, sent.withNewIdentity()), .differentNotebook)
    }

    func testRequiresChangedPathsAndBothPixelChanges() throws {
        let note = try Fixture.make().applying(.insert(Region(112, 300, 1200, 100), "Agenda"), to: 1)
        let page = try note.page(1)
        func rewrite(_ record: UInt8, erase: Bool = false, add: Bool = false) throws -> Notebook {
            var data = note.bytes
            var pixels = page.main
            if erase { pixels[100 * Canvas.width + 100] = Canvas.clear }
            if add { pixels[100 * Canvas.width + 150] = Canvas.ink }
            var layer = page.layer
            layer["LAYERBITMAP"] = String(data.add(Canvas.encode(pixels)))
            var paths = page.paths
            paths.records.append(Data([record]))
            var meta = page.metadata
            meta["MAINLAYER"] = String(data.add(layer.bytes))
            meta["TOTALPATH"] = String(data.add(paths.bytes))
            var footer = note.footer
            footer["PAGE2"] = String(data.add(meta.bytes))
            data.finish(footer)
            return try Notebook(data)
        }
        let sent = try rewrite(1)
        XCTAssertEqual(try compare(sent, note), .missingInk)
        let renamed = try sent.applying(.replace(box: 0, text: "Recap"), to: 1)
        XCTAssertEqual(try compare(sent, renamed), .changedText)
        let earlierEdit = try sent.applying(.erase(Region(90, 90, 40, 40)), to: 0)
        XCTAssertEqual(try compare(sent, earlierEdit), .changedPages)
        XCTAssertEqual(try compare(sent, rewrite(2, add: true)), .missingEraseOrMark)
        XCTAssertEqual(try compare(sent, rewrite(2, erase: true)), .missingEraseOrMark)
        XCTAssertEqual(try compare(sent, rewrite(1, erase: true, add: true)), .unchangedPaths)
        XCTAssertEqual(try compare(sent, rewrite(2, erase: true, add: true)), .editedInk)
    }
}
