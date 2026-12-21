import Foundation
import XCTest

@testable import MantaKit

/// A damaged or hostile file must be refused or read safely. Nothing here may
/// trap. A file that still opens must keep the promises the editor relies on.
///
/// The sample is not byte-identical between runs: the page identifier and the
/// text-box timestamps differ. Offsets and lengths are stable, so a round and
/// its kind select the same structures every time. Every assertion names its
/// round and kind. Set INKRELAY_MUTATION_KEEP to a directory to keep the damaged
/// bytes of the current round as `mutation.note` and `mutation.txt` before they
/// are read, so a trap in the reader leaves its input behind.
final class ParserMutationTests: XCTestCase {
    /// SplitMix64. A fixed seed makes every run try the same files.
    private struct Generator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(max(1, bound))) }
        mutating func pick<T>(_ values: [T]) -> T? { values.isEmpty ? nil : values[below(values.count)] }
    }

    /// The nine ways `mutate` can damage a file. The raw value is the case number
    /// in the comments and in failure messages.
    private enum Kind: Int, CaseIterable {
        case bitFlip, limitWord, retarget, overflow, truncatedTail, removedSlice, syntax, footerPage,
            multiFault

        var name: String {
            switch self {
            case .bitFlip: "one flipped bit"
            case .limitWord: "a 32-bit word at a limit"
            case .retarget: "a tag rewritten to another address"
            case .overflow: "a footer number above UInt32.max"
            case .truncatedTail: "a cut with a forged tail"
            case .removedSlice: "a removed slice"
            case .syntax: "a tag delimiter in the wrong place"
            case .footerPage: "a footer entry rewritten to a block"
            case .multiFault: "several random bytes"
            }
        }
    }

    private struct Stats {
        var rounds = 0
        var opened = 0
        var refused = 0
        var unchanged = 0
    }

    private struct Outcome {
        var opened = false
        var pages = 0
        var edits = 0
        var secondEdits = 0
    }

    /// The unmutated notebook and what the mutations can reference.
    private struct Sample {
        let bytes: Data
        /// Value ranges of every `:digits>` tag in the file.
        let tags: [Range<Int>]
        /// Tag values that are plausible block offsets.
        let blocks: [Int]
        /// Offset of the footer's length prefix. The footer is the last block.
        let footerStart: Int
        let footer: Fields
    }

    /// Two pages with ink, a native text record, a styled meeting block and a
    /// third page added by the writer, reopened as a device file would be.
    private func sample() throws -> Notebook {
        var note = try Fixture.make()
        note = try note.applying(.insert(Region(350, 180, 1200, 64), "Agenda"), to: 0)
        let region = try Region(200, 600, 400, 80)
        var tones = [UInt8](repeating: 255, count: region.width * region.height)
        for x in 0..<region.width { tones[40 * region.width + x] = 0 }
        let styles = Data(#"[{"location":0,"length":6,"bold":true}]"#.utf8)
        let text = try MeetingText(
            region: region, string: "• Review\n• Decide", fontSize: 40, tones: tones, typography: styles)
        note = try note.applying(.meeting(box: nil, text: text), to: 1)
        note = try note.addingPage()
        return try Notebook(note.bytes)
    }

    /// Decimal values of tags such as `<MAINLAYER:1234>`. Most are block addresses.
    private func addresses(in data: Data) -> [Range<Int>] {
        var result = [Range<Int>]()
        var i = 0
        while i < data.count {
            guard data[i] == UInt8(ascii: ":") else {
                i += 1
                continue
            }
            var end = i + 1
            while end < data.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(data[end]) { end += 1 }
            if end > i + 1, end < data.count, data[end] == UInt8(ascii: ">") { result.append((i + 1)..<end) }
            i = end
        }
        return result
    }

    /// Returns the kind chosen and the damaged bytes. Data equal to the source
    /// means the mutation changed nothing, which the caller counts separately.
    private func mutate(_ s: Sample, _ random: inout Generator) -> (Kind, Data) {
        let source = s.bytes
        var data = source
        let kind = Kind.allCases[random.below(Kind.allCases.count)]
        func unchanged() -> (Kind, Data) { (kind, source) }
        func word(_ value: UInt32) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
        switch kind {
        case .bitFlip:
            // Mostly raster or record bytes. Those usually still open.
            data[random.below(data.count)] ^= 1 << UInt8(random.below(8))
        case .limitWord:
            // A length or count at one of its limits. Half the rounds write over a random
            // four bytes, which usually land in raster or record data and open. The other
            // half write over the footer's length prefix, which the reader always reads, so they are refused.
            let size = UInt32(source.count)
            guard
                let value = random.pick([
                    0, 1, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, size, size - 1, size - 4,
                ])
            else { return unchanged() }
            let at = random.below(2) == 0 ? s.footerStart : random.below(data.count - 4)
            data.replaceSubrange(at..<(at + 4), with: word(value))
        case .retarget:
            // A tag value rewritten to another plausible block, or to any offset. A
            // quarter of the rounds rewrite a footer tag, since those are the ones the
            // reader refuses at open. The value keeps the tag's width so the rest of
            // the file does not move, and an unchanged value is replaced by its neighbour.
            let footerTags = s.tags.filter { $0.lowerBound > s.footerStart }
            guard let range = random.below(4) == 0 ? random.pick(footerTags) : random.pick(s.tags)
            else { return unchanged() }
            var cap = 1
            for _ in 0..<range.count { cap = min(cap * 10, source.count) }
            let fitting = s.blocks.filter { $0 < cap }
            var target = (random.below(3) == 0 ? nil : random.pick(fitting)) ?? random.below(cap)
            if Int(String(decoding: source[range], as: UTF8.self)) == target { target = (target + 1) % cap }
            let digits = String(target)
            let padded = String(repeating: "0", count: range.count - digits.count) + digits
            data.replaceSubrange(range, with: Array(padded.utf8))
        case .overflow:
            // A footer value that is a valid number in the file but does not fit a
            // 32-bit offset, or an Int at all. Only the footer is widened. It is the
            // last block, so only the trailing "tail" and pointer move, and they are rewritten.
            var footer = s.footer
            let numeric = footer.keys.filter { Int(footer[$0]) != nil }
            guard let key = random.pick(numeric) else { return unchanged() }
            footer[key] =
                random.below(2) == 0
                ? String(4_294_967_296 + random.below(1 << 30)) : "99999999999999999999"
            data = Data(source.prefix(s.footerStart))
            data.finish(footer)
        case .truncatedTail:
            // A cut that keeps a "tail" ending with a random pointer. It is refused
            // unless the pointer happens to name the real footer, which is almost never.
            let length = 24 + random.below(source.count - 24)
            data = source.prefix(length) + Data("tail".utf8) + Data(word(UInt32(random.below(length))))
        case .removedSlice:
            // A missing slice. Every later stored address is now wrong, so this is refused almost always.
            let start = 24 + random.below(source.count - 32)
            data.removeSubrange(start..<min(source.count - 8, start + 1 + random.below(64)))
        case .syntax:
            // Tag delimiters and digits written where they do not belong.
            guard let byte = random.pick(Array("<>:,|#0-".utf8)) else { return unchanged() }
            data[random.below(data.count)] = byte
        case .footerPage:
            // A footer PAGEn or FILE_FEATURE entry naming another block. The reader
            // checks page addresses only when a page is read, so PAGEn entries
            // usually open and FILE_FEATURE is always refused.
            var footer = s.footer
            let pages = footer.keys.filter { $0.hasPrefix("PAGE") }
            guard let target = random.pick(s.blocks),
                let key = random.below(4) == 0 ? "FILE_FEATURE" : random.pick(pages)
            else { return unchanged() }
            footer[key] = String(target)
            data = Data(source.prefix(s.footerStart))
            data.finish(footer)
        case .multiFault:
            // Several faults at once.
            for _ in 0..<(2 + random.below(6)) { data[random.below(data.count)] = UInt8(random.below(256)) }
        }
        return (kind, data)
    }

    /// Records the damaged bytes of one round where INKRELAY_MUTATION_KEEP names a directory.
    private func keep(_ data: Data, round: Int, kind: Kind) throws {
        guard let path = ProcessInfo.processInfo.environment["INKRELAY_MUTATION_KEEP"], !path.isEmpty else {
            return
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try data.write(to: folder.appendingPathComponent("mutation.note"))
        try "round \(round)\nkind \(kind.rawValue) \(kind.name)\n".write(
            to: folder.appendingPathComponent("mutation.txt"), atomically: true, encoding: .utf8)
    }

    /// Opens the damaged file and reads what the editor reads. Assertions carry `context`.
    private func exercise(_ data: Data, thoroughly: Bool, _ context: String) throws -> Outcome {
        var outcome = Outcome()
        guard let note = try? Notebook(data) else { return outcome }
        outcome.opened = true
        XCTAssertTrue((1...5000).contains(note.pageCount), "page count \(note.pageCount), \(context)")
        XCTAssertFalse(note.fileID.isEmpty, context)
        let canvas = CGRect(x: 0, y: 0, width: Canvas.width, height: Canvas.height)
        let target = try Region(64, 2300, 600, 64)
        let second = try Region(64, 2420, 600, 64)
        for index in 0..<min(note.pageCount, 4) {
            _ = try? note.templateID(on: index)
            guard let page = try? note.page(index) else { continue }
            outcome.pages += 1
            XCTAssertEqual(page.main.count, Canvas.count, context)
            for box in page.boxes { XCTAssertTrue(canvas.contains(box.region.rect), context) }
            guard thoroughly else { continue }
            if let image = try? note.image(index) { XCTAssertEqual(image.width, Canvas.width, context) }
            // An accepted edit only appends, and the result opens again.
            guard let edited = try? note.applying(.insert(target, "Mutated"), to: index) else { continue }
            outcome.edits += 1
            XCTAssertTrue(edited.bytes.starts(with: data), "first edit changed device data, \(context)")
            guard let reopened = try? Notebook(edited.bytes) else {
                XCTFail("accepted edit does not reopen, \(context)")
                continue
            }
            XCTAssertEqual(reopened.pageCount, note.pageCount, context)
            XCTAssertTrue(
                (try? reopened.page(index))?.boxes.contains { $0.text == "Mutated" } ?? false,
                "edited text is missing, \(context)")
            // A second edit on the same page rewinds to the first edit's offset. That offset
            // must stay at or after the device data, so the damaged bytes remain a prefix.
            guard let again = try? edited.applying(.insert(second, "Again"), to: index) else { continue }
            outcome.secondEdits += 1
            XCTAssertTrue(again.bytes.starts(with: data), "second edit rewound below device data, \(context)")
        }
        if let longer = try? note.insertingPage(at: 0) {
            XCTAssertEqual(longer.pageCount, note.pageCount + 1, context)
        }
        if let shorter = try? note.deletingPage(at: 0) {
            XCTAssertEqual(shorter.pageCount, note.pageCount - 1, context)
        }
        if let copy = try? note.withNewIdentity() { XCTAssertNotEqual(copy.fileID, note.fileID, context) }
        _ = note.embeddedTemplates()
        return outcome
    }

    func testDamagedNotebooksAreRefusedOrReadSafely() async throws {
        let note = try sample()
        let source = note.bytes
        let footerStart = try source.number(at: source.count - 4)
        let tags = addresses(in: source)
        let blocks = tags.compactMap { Int(String(decoding: source[$0], as: UTF8.self)) }
            .filter { $0 > 0 && $0 < source.count }
        guard tags.count > 20, blocks.count > 20 else {
            return XCTFail(
                "Harness precondition: the sample has \(tags.count) tags and \(blocks.count) usable references. Expected more than 20 of each."
            )
        }
        let sample = Sample(
            bytes: source, tags: tags, blocks: blocks, footerStart: footerStart, footer: note.footer)

        // Positive control. The unmutated sample must open, decode and accept edits on every page.
        let control = try exercise(source, thoroughly: true, "unmutated sample")
        XCTAssertTrue(control.opened, "the unmutated sample did not open")
        XCTAssertEqual(control.pages, note.pageCount, "unmutated sample: pages that decoded")
        XCTAssertEqual(control.edits, note.pageCount, "unmutated sample: edits accepted")
        XCTAssertEqual(control.secondEdits, note.pageCount, "unmutated sample: second edits accepted")

        var random = Generator(state: 0x1A2B_3C4D_5E6F_7081)
        // Raise the count to search further, for example INKRELAY_MUTATIONS=20000.
        let rounds = max(100, Int(ProcessInfo.processInfo.environment["INKRELAY_MUTATIONS"] ?? "") ?? 400)
        var stats = Array(repeating: Stats(), count: Kind.allCases.count)
        var pages = 0
        var edits = 0
        var secondEdits = 0
        var thoroughOpened = 0
        for round in 0..<rounds {
            let (kind, data) = mutate(sample, &random)
            let context = "round \(round), kind \(kind.rawValue) (\(kind.name))"
            try keep(data, round: round, kind: kind)
            let thorough = round.isMultiple(of: 6)
            let outcome = try exercise(data, thoroughly: thorough, context)
            stats[kind.rawValue].rounds += 1
            if data == source {
                stats[kind.rawValue].unchanged += 1
            } else if outcome.opened {
                stats[kind.rawValue].opened += 1
            } else {
                stats[kind.rawValue].refused += 1
            }
            if outcome.opened {
                _ = try await Notebook(data).findText("e")
                if thorough { thoroughOpened += 1 }
            }
            pages += outcome.pages
            edits += outcome.edits
            secondEdits += outcome.secondEdits
        }

        print("Mutation rounds: \(rounds)")
        print("kind  name                                    rounds  opened  refused  unchanged")
        for kind in Kind.allCases {
            let s = stats[kind.rawValue]
            print(
                "\(kind.rawValue)     \(kind.name.padding(toLength: 40, withPad: " ", startingAt: 0))\(s.rounds)\t\(s.opened)\t\(s.refused)\t\(s.unchanged)"
            )
        }
        print(
            "pages decoded \(pages), edits accepted \(edits), second edits accepted \(secondEdits), thorough rounds that opened \(thoroughOpened)"
        )

        let opened = stats.reduce(0) { $0 + $1.opened }
        let refused = stats.reduce(0) { $0 + $1.refused }
        // The test only means something if both outcomes happen often.
        XCTAssertGreaterThan(opened, rounds / 5, "opened rounds")
        XCTAssertGreaterThan(refused, rounds / 5, "refused rounds")
        // Kinds that can produce an accepted but damaged file must produce both outcomes.
        for kind in [Kind.limitWord, .retarget, .overflow] {
            let s = stats[kind.rawValue]
            XCTAssertGreaterThan(s.opened, 0, "kind \(kind.rawValue) (\(kind.name)) never opened")
            XCTAssertGreaterThan(s.refused, 0, "kind \(kind.rawValue) (\(kind.name)) was never refused")
        }
        // Minimums derived from the round count, so the deep path cannot quietly stop running.
        XCTAssertGreaterThan(thoroughOpened, rounds / 12, "thorough rounds that opened")
        XCTAssertGreaterThan(pages, opened, "pages decoded")
        XCTAssertGreaterThan(edits, thoroughOpened / 4, "edits accepted")
        XCTAssertGreaterThan(secondEdits, thoroughOpened / 8, "second edits accepted")
    }

    /// Every cut is refused by the first guard in `Notebook.init`. A cut removes
    /// the trailing "tail" and pointer, so the signature and "tail" checks fail.
    /// The cuts sample the middle of the file, so this is a no-trap check with
    /// little to say about the structures inside.
    func testSampledTruncationsAreRefused() throws {
        let source = try sample().bytes
        // Every cut near the structures at both ends, then a sample of the middle.
        let cuts =
            Array(0..<64) + Array(stride(from: 64, to: source.count - 64, by: 97))
            + Array((source.count - 64)..<source.count)
        for length in cuts {
            XCTAssertThrowsError(try Notebook(source.prefix(length)), "length \(length)") { error in
                XCTAssertEqual(
                    error as? NoteError,
                    .unsupported("Open a Manta .note file with format 20260016, up to 256 MiB."),
                    "length \(length)")
            }
        }
    }
}
