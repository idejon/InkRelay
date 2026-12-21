import Foundation
import XCTest

@testable import MantaKit

/// Each documented limit accepts its last allowed value and refuses the next,
/// with the error the editor reports for it.
final class ParserLimitTests: XCTestCase {
    private func assertInvalid<T>(
        _ expression: @autoclosure () throws -> T, _ message: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try expression(), message, file: file, line: line) { error in
            guard case .invalid = error as? NoteError else {
                return XCTFail("Expected an invalid file, got \(error). \(message)", file: file, line: line)
            }
        }
    }

    private func assertUnsupported<T>(
        _ expression: @autoclosure () throws -> T, _ message: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try expression(), message, file: file, line: line) { error in
            guard case .unsupported = error as? NoteError else {
                return XCTFail(
                    "Expected an unsupported file, got \(error). \(message)", file: file, line: line)
            }
        }
    }

    /// The fixture with another page directory. Every entry may share one page.
    private func notebook(directory: String) throws -> Notebook {
        let source = try Fixture.make()
        var data = source.bytes
        data.finish(try Fields(Data(directory.utf8)))
        return try Notebook(data)
    }

    private func pages(_ numbers: some Sequence<Int>, of source: Notebook) -> String {
        numbers.map { "<PAGE\($0):\(source.footer["PAGE1"])>" }.joined()
            + "<FILE_FEATURE:\(source.footer["FILE_FEATURE"])>"
    }

    /// Rewrites page 1 with a replacement metadata block, layer block or footer
    /// entries, then reopens the notebook. Nothing else changes.
    private func reopenPage1(
        _ source: Notebook, metadata: Fields? = nil, layer: Fields? = nil,
        footer extra: [String: String] = [:]
    ) throws -> Notebook {
        var data = source.bytes
        var footer = source.footer
        var meta = try metadata ?? source.page(0).metadata
        if let layer { meta["MAINLAYER"] = String(data.add(layer.bytes)) }
        footer["PAGE1"] = String(data.add(meta.bytes))
        for (key, value) in extra { footer[key] = value }
        data.finish(footer)
        return try Notebook(data)
    }

    func testPageDirectoryHoldsFiveThousandPages() throws {
        let source = try Fixture.make()
        let full = try notebook(directory: pages(1...5000, of: source))
        XCTAssertEqual(full.pageCount, 5000)
        XCTAssertEqual(try full.page(4999).main.count, Canvas.count)
        assertInvalid(try full.addingPage())
        assertInvalid(try full.insertingPage(at: 0))
        XCTAssertEqual(try full.deletingPage(at: 0).pageCount, 4999)
        assertInvalid(try notebook(directory: pages(1...5001, of: source)))
    }

    func testPageDirectoryMustBeCompleteAndUnambiguous() throws {
        let source = try Fixture.make()
        XCTAssertEqual(try notebook(directory: pages([2, 1], of: source)).pageCount, 2)
        assertInvalid(try notebook(directory: pages([], of: source)), "no pages")
        assertInvalid(try notebook(directory: pages([1, 1], of: source)), "repeated page")
        assertInvalid(try notebook(directory: pages([1, 3], of: source)), "missing page")
        assertInvalid(try notebook(directory: pages([0, 1], of: source)), "page zero")
        let page = source.footer["PAGE1"]
        let header = source.footer["FILE_FEATURE"]
        // Int("01") and Int("+1") both parse as 1, so the reader counts these keys as pages.
        // The directory check still refuses them, because the key set must be exactly PAGE1.
        assertInvalid(try notebook(directory: "<PAGE01:\(page)><FILE_FEATURE:\(header)>"))
        assertInvalid(try notebook(directory: "<PAGE+1:\(page)><FILE_FEATURE:\(header)>"))
        // Two headers, no header, and addresses that cannot be offsets.
        assertInvalid(
            try notebook(directory: "<PAGE1:\(page)><FILE_FEATURE:\(header)><FILE_FEATURE:\(header)>"))
        assertInvalid(try notebook(directory: "<PAGE1:\(page)>"))
        for address in ["0", "-24", "4294967296", "99999999999999999999", "24x", ""] {
            assertInvalid(try notebook(directory: "<PAGE1:\(page)><FILE_FEATURE:\(address)>"), address)
        }
        // A bad page address is found when that page is read. Others stay readable.
        // page(2) and page(-1) are refused by the index range check in Notebook.page,
        // not by any address. Only page(1) reaches the bad PAGE2 address.
        let mixed = try notebook(directory: "<PAGE1:\(page)><PAGE2:0><FILE_FEATURE:\(header)>")
        XCTAssertEqual(try mixed.page(0).main.count, Canvas.count)
        assertInvalid(try mixed.page(1))
        assertInvalid(try mixed.page(2))
        assertInvalid(try mixed.page(-1))
    }

    func testAmbiguousLayerReferencesAreRefused() throws {
        let source = try Fixture.make()
        let page = try source.page(0)
        func reopen(adding tags: String) throws -> Notebook {
            var data = source.bytes
            var footer = source.footer
            footer["PAGE1"] = String(data.add(page.metadata.bytes + Data(tags.utf8)))
            data.finish(footer)
            return try Notebook(data)
        }
        XCTAssertTrue(
            try reopen(adding: "<FUTURE:1>").page(0).main == page.main, "an unknown tag changed the raster")
        assertInvalid(try reopen(adding: "<MAINLAYER:\(page.metadata["MAINLAYER"])>").page(0))
        assertInvalid(try reopen(adding: "<TOTALPATH:\(page.metadata["MAINLAYER"])>").page(0))
        // The second page still opens beside the damaged one.
        XCTAssertEqual(try reopen(adding: "<MAINLAYER:1>").page(1).main.count, Canvas.count)
    }

    func testMissingAndDuplicateLayerBitmapAreRefused() throws {
        let source = try Fixture.make()
        let page = try source.page(0)
        let bitmap = page.layer["LAYERBITMAP"]
        // Every tag of the layer except LAYERBITMAP.
        let withoutBitmap = try Fields(
            Data(
                page.layer.keys.filter { $0 != "LAYERBITMAP" }.map { "<\($0):\(page.layer[$0])>" }.joined()
                    .utf8))
        assertInvalid(try reopenPage1(source, layer: withoutBitmap).page(0), "missing LAYERBITMAP")
        let twice = try Fields(page.layer.bytes + Data("<LAYERBITMAP:\(bitmap)>".utf8))
        assertInvalid(try reopenPage1(source, layer: twice).page(0), "duplicate LAYERBITMAP")
        XCTAssertEqual(try reopenPage1(source, layer: page.layer).page(0).main.count, Canvas.count)
    }

    func testSizeLimitInMemoryAndOnDisk() throws {
        func padded(_ count: Int) -> Data {
            var data = Data(count: count)
            data.replaceSubrange(0..<Notebook.signature.count, with: Notebook.signature)
            data.replaceSubrange((count - 8)..<(count - 4), with: Data("tail".utf8))
            return data
        }
        // At the limit the size is accepted. The footer pointer is zero, so the reader
        // takes the signature bytes as a block length and refuses the file.
        assertInvalid(try Notebook(padded(Notebook.limit)))
        assertUnsupported(try Notebook(padded(Notebook.limit + 1)))

        // A sparse file is refused by its size before any of it is read.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Large.note")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Notebook.signature))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(Notebook.limit + 1))
        try handle.close()
        assertUnsupported(try Storage.read(url))
        assertUnsupported(try Storage.read(folder), "a folder is not a notebook")
    }

    func testSizeLimitIsAcceptedByStorageAtExactlyTheLimit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Limit.note")
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Notebook.signature))
        // Sparse zeros up to exactly the limit, with the "tail" marker and a zero footer pointer.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(Notebook.limit))
        try handle.seek(toOffset: UInt64(Notebook.limit - 8))
        try handle.write(contentsOf: Data("tail".utf8) + Data(count: 4))
        try handle.close()
        // The size guard passes, so the refusal is about content (.invalid), not size (.unsupported).
        assertInvalid(try Storage.read(url), "exactly the size limit is a size pass")
    }

    func testPathTableLimit() throws {
        var table = Data()
        table.put(150_000)
        table.append(Data(count: 150_000 * 4))
        XCTAssertEqual(try PathTable(table).records.count, 150_000)
        assertInvalid(try PathTable(table + Data([0])), "trailing byte")
        assertInvalid(try PathTable(table.dropLast(4)), "missing record")

        var over = Data()
        over.put(150_001)
        over.append(Data(count: 150_001 * 4))
        assertUnsupported(try PathTable(over))

        // Through a notebook the page is refused and the other page still opens.
        let source = try Fixture.make()
        var data = source.bytes
        var metadata = try source.page(0).metadata
        var footer = source.footer
        metadata["TOTALPATH"] = String(data.add(over))
        footer["PAGE1"] = String(data.add(metadata.bytes))
        data.finish(footer)
        let note = try Notebook(data)
        assertUnsupported(try note.page(0))
        XCTAssertEqual(try note.page(1).main.count, Canvas.count)
    }

    func testTagAndBlockLimits() throws {
        let pairs = String(repeating: "<A:1>", count: 50_000)
        XCTAssertEqual(try Fields(Data(pairs.utf8)).keys.count, 50_000)
        assertInvalid(try Fields(Data((pairs + "<A:1>").utf8)))
        for text in ["<:1>", "<A>", "A:1>", "<A:1", "<A:1>x", "<A:1><"] {
            assertInvalid(try Fields(Data(text.utf8)), text)
        }
        assertInvalid(try Fields(Data([0x3C, 0x41, 0x3A, 0xFF, 0x3E])), "not UTF-8")

        // A metadata block may hold exactly 2 MiB, and fields(at:) reads it as tags.
        // One byte more is refused by the same call, although the tags are valid.
        func metadata(_ size: Int) -> Data {
            Data(("<A:" + String(repeating: "x", count: size - 4) + ">").utf8)
        }
        var exact = Data()
        exact.add(metadata(2 << 20))
        XCTAssertEqual(try exact.fields(at: 0)["A"].count, (2 << 20) - 4)
        var over = Data()
        over.add(metadata((2 << 20) + 1))
        assertInvalid(try over.fields(at: 0), "one byte over the metadata limit")

        // A raw block may hold 64 MiB, and the default block(_:) enforces that.
        var raw = Data()
        raw.add(Data(count: 64 << 20))
        XCTAssertEqual(try raw.block(0).count, 64 << 20)
        var rawOver = Data()
        rawOver.add(Data(count: (64 << 20) + 1))
        assertInvalid(try rawOver.block(0), "one byte over the raw block limit")

        // Explicit limits: the given value is accepted and one less refuses the same block.
        var data = Data()
        data.add(Data(count: 2 << 20))
        XCTAssertEqual(try data.block(0).count, 2 << 20)
        XCTAssertNoThrow(try data.block(0, limit: 2 << 20))
        assertInvalid(try data.block(0, limit: (2 << 20) - 1))

        // A length that runs past the end, and one with its top bit set.
        var short = Data()
        short.put(5)
        short.append(Data(count: 4))
        assertInvalid(try short.block(0))
        assertInvalid(try Data([0xFF, 0xFF, 0xFF, 0xFF, 0]).block(0))
        assertInvalid(try Data([1, 0, 0]).number(at: 0))
        assertInvalid(try Data([1, 0, 0, 0]).number(at: -1))
    }

    /// A text record's payload is read with a 65,536-byte limit. A larger payload
    /// drops the text box silently, so the boundary is checked on TextBox directly.
    func testTextPayloadLimit() throws {
        let region = try Region(64, 2300, 600, 64)
        func payload(padding: Int) -> Data {
            var fields = Array(repeating: "0", count: 20)
            fields[0] = String(repeating: "x", count: padding)
            fields[4] = Data(region.tag.utf8).base64EncodedString()
            fields[10] = Data("40".utf8).base64EncodedString()
            fields[12] = Data("Hi".utf8).base64EncodedString()
            fields[19] = ""
            return Data(fields.joined(separator: ",").utf8)
        }
        func record(padding: Int) -> Data {
            var header = Data(count: 479)
            func set(_ offset: Int, _ value: Int) {
                var word = Data()
                word.put(value)
                header.replaceSubrange(offset..<(offset + 4), with: word)
            }
            set(8, 100)
            set(381, 5)
            var data = header
            data.add(payload(padding: padding))
            return data
        }
        let fit = 65_536 - payload(padding: 0).count
        XCTAssertEqual(
            try record(padding: fit).number(at: 479), 65_536, "payload length of the fitting record")
        XCTAssertNotNil(TextBox(record: record(padding: fit), index: 0), "a 65,536-byte payload")
        XCTAssertNil(TextBox(record: record(padding: fit + 1), index: 0), "a 65,537-byte payload")
    }

    func testRasterLimits() throws {
        // One run more than the page holds, one short, and an odd byte count.
        let blank = Canvas.encode([UInt8](repeating: Canvas.clear, count: Canvas.count))
        XCTAssertEqual(try Canvas.decode(blank).count, Canvas.count)
        assertInvalid(try Canvas.decode(blank + Data([Canvas.clear, 0])), "overflow")
        assertInvalid(try Canvas.decode(blank.dropLast(2)), "incomplete")
        assertInvalid(try Canvas.decode(blank + Data([0])), "odd length")
        assertInvalid(try Canvas.decode(Data(count: Canvas.count * 2 + 2)), "too long")
    }

    /// Layer order lists each of the five known layers at most once and must
    /// include the main layer. A sixth entry can only be a repeat or an unknown
    /// name, so the count of five never decides on its own.
    func testLayerOrderRules() throws {
        let source = try Fixture.make()
        var metadata = try source.page(0).metadata
        metadata["LAYERSEQ"] = "MAINLAYER,BGLAYER,LAYER1,LAYER2,LAYER3"
        XCTAssertEqual(try Page.visibleLayers(in: metadata), ["MAINLAYER", "BGLAYER"])
        for (order, reason) in [
            ("LAYER1,LAYER2,LAYER3,BGLAYER,MAINLAYER,LAYER1", "a repeated sixth entry"),
            ("MAINLAYER,MAINLAYER", "a repeated layer"),
            ("MAINLAYER,LAYER4", "an unknown layer"),
            ("BGLAYER,LAYER1", "no main layer"),
            ("", "no layers"),
        ] {
            metadata["LAYERSEQ"] = order
            assertInvalid(try Page.visibleLayers(in: metadata), reason)
        }
    }

    /// A template style name may be up to 96 bytes. The background reference is
    /// rebuilt so that only the name's length decides the outcome.
    func testTemplateNameLimit() throws {
        let source = try Fixture.make()
        let paper = source.footer["STYLE_style_white"]
        func name(_ length: Int) -> String {
            "style_" + String(repeating: "a", count: length - 11) + "_a5x2"
        }
        for length in [96, 97] {
            let style = name(length)
            var metadata = try source.page(0).metadata
            metadata["PAGESTYLE"] = style
            let styleKey = "STYLE_" + style
            let note = try reopenPage1(source, metadata: metadata, footer: [styleKey: paper])
            if length == 96 {
                XCTAssertEqual(try note.templateID(on: 0), style, "a 96-byte style name")
            } else {
                assertUnsupported(try note.templateID(on: 0), "a 97-byte style name")
            }
        }
    }
}
