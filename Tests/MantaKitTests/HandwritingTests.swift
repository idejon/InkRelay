import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import InkRelay
@testable import MantaKit

/// Handwriting inside a text block's rectangle has to survive every edit of
/// the block. The pages here are built the way the tablet leaves them: pen
/// pixels in pen codes, a path record with bounds for each stroke, and no
/// InkRelay index once the tablet has rewritten the page.
final class HandwritingTests: XCTestCase {
    private let home = try! Region(200, 300, 800, 120)

    // MARK: Building pages

    /// Stand-in for typed text: rows of upright strokes, eight pixels wide
    /// with soft edges, one every 40 pixels.
    private func block(
        _ region: Region, rows: [Int] = [10, 60], shift: Int = 0, string: String = "Agenda\nDecisions"
    ) throws -> MeetingText {
        var tones = [UInt8](repeating: 255, count: region.width * region.height)
        for top in rows {
            for y in top..<(top + 24) {
                for x in 40..<(region.width - 40) where (x + shift) % 40 < 8 {
                    let side = (x + shift) % 40
                    let edge = y == top || y == top + 23 || side == 0 || side == 7
                    tones[y * region.width + x] = edge ? UInt8(40 + (x * 7 + y * 13) % 180) : 0
                }
            }
        }
        return try MeetingText(
            region: region, string: string, fontSize: 56, tones: tones, typography: Data("[]".utf8))
    }

    private func typed(_ region: Region) throws -> Notebook {
        try Fixture.make(ink: false).applying(.meeting(box: nil, text: block(region)), to: 0)
    }

    /// What the tablet does when it changes a page: new pixels, new path
    /// records, and InkRelay's private index is no longer in front of them.
    private func tablet(_ note: Notebook, strokes: [Data] = [], _ change: (inout [UInt8]) -> Void = { _ in })
        throws -> Notebook
    {
        let page = try note.page(0)
        var data = note.bytes
        var pixels = page.main
        change(&pixels)
        var layer = page.layer
        layer["LAYERBITMAP"] = String(data.add(Canvas.encode(pixels)))
        var paths = page.paths
        paths.records.append(contentsOf: strokes)
        var meta = page.metadata
        meta["MAINLAYER"] = String(data.add(layer.bytes))
        meta["TOTALPATH"] = String(data.add(paths.bytes))
        var footer = note.footer
        footer["PAGE1"] = String(data.add(meta.bytes))
        data.finish(footer)
        let result = try Notebook(data)
        XCTAssertTrue(try result.page(0).typography.values.isEmpty)
        return result
    }

    /// A stroke record with two points. `changes` overrides header fields.
    private func stroke(
        _ left: Int, _ top: Int, _ right: Int, _ bottom: Int, weight: Int = 900, _ changes: [Int: Int] = [:]
    ) -> Data {
        var record = Data(count: 300)
        let fields = [
            0: 15, 8: weight, 12: 10, 40: 5000, 100: left, 104: top, 108: (left + right) / 2,
            112: (top + bottom) / 2, 116: right, 120: bottom, 124: 26, 212: 2,
        ]
        for (offset, value) in fields.merging(changes, uniquingKeysWith: { $1 }) {
            var word = Data()
            word.put(value)
            record.replaceSubrange(offset..<(offset + 4), with: word)
        }
        return record
    }

    /// A pen line as the tablet draws it: black inside, soft edges in codes
    /// ending in F, the darker pixel showing where it crosses something.
    private func pen(_ pixels: inout [UInt8], _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Data {
        let steps = max(abs(x1 - x0), abs(y1 - y0), 1)
        for step in 0...steps {
            let x = x0 + (x1 - x0) * step / steps
            let y = y0 + (y1 - y0) * step / steps
            for dy in -2...2 {
                for dx in -2...2 {
                    let i = (y + dy) * Canvas.width + x + dx
                    if abs(dx) < 2, abs(dy) < 2 {
                        pixels[i] = Canvas.ink
                    } else {
                        let code = UInt8(((x + dx) * 3 + (y + dy) * 5) % 15) * 16 + 15
                        if pixels[i] == Canvas.clear || Canvas.tones[Int(pixels[i])] > code {
                            pixels[i] = code
                        }
                    }
                }
            }
        }
        return stroke(min(x0, x1) - 1, min(y0, y1) - 1, max(x0, x1) + 1, max(y0, y1) + 1)
    }

    /// The tablet redraws a block in its own greys: 0x61 inside the letters
    /// and any code at their edges. As on a real page, the straight side of
    /// some letters lands on a single code ending in F, and a few other edge
    /// pixels end in F or in B by chance.
    private func redrawnByTablet(_ pixels: inout [UInt8], in region: Region) {
        recode(&pixels, in: region) { code, x, y in
            if code == 0x0B { return Canvas.ink }
            if x % 160 == 0 { return 0xCF }
            if (x + y) % 17 == 0 { return code | 0x0F }
            return (x + 2 * y) % 14 == 0 ? code : (code & 0xF0) | 0x0C
        }
    }

    /// Text as InkRelay drew it before 0.7.0, in the same codes as a pen.
    private func drawnBeforeOwnCodes(_ pixels: inout [UInt8], in region: Region) {
        recode(&pixels, in: region) { code, _, _ in code == 0x0B ? Canvas.ink : min(239, code | 0x0F) }
    }

    private func recode(_ pixels: inout [UInt8], in region: Region, _ map: (UInt8, Int, Int) -> UInt8) {
        for y in 0..<region.height {
            for x in 0..<region.width {
                let i = (region.y + y) * Canvas.width + region.x + x
                if Canvas.isText(pixels[i]) { pixels[i] = map(pixels[i], x, y) }
            }
        }
    }

    /// Three marks that touch no letter: a tick between two letters, a line
    /// under the second row, and a line that leaves the rectangle.
    private func loneMarks(_ pixels: inout [UInt8]) -> [Data] {
        [
            pen(&pixels, 265, 345, 270, 352), pen(&pixels, 270, 352, 275, 338),
            pen(&pixels, 230, 394, 700, 396), pen(&pixels, 190, 330, 215, 348),
        ]
    }

    /// The handwriting on a page: every pixel the pen changed.
    private func ink(on marked: Notebook, since before: Notebook) throws -> [UInt8] {
        let old = try before.page(0).main
        var layer = try marked.page(0).main
        for i in layer.indices where layer[i] == old[i] { layer[i] = Canvas.clear }
        XCTAssertTrue(layer.allSatisfy { $0 == Canvas.clear || Canvas.isPen($0) })
        XCTAssertGreaterThan(layer.filter { $0 != Canvas.clear }.count, 300)
        return layer
    }

    private func nonText(_ page: Page) -> [Data] {
        page.paths.records.enumerated().compactMap { TextBox(record: $1, index: $0) == nil ? $1 : nil }
    }

    // MARK: What every edit must leave true

    private struct Outcome: Equatable {
        /// Handwriting pixels that are blank, lighter, or no longer in a pen code.
        var lost = 0
        /// Handwriting pixels that changed although no new text is drawn on them.
        var altered = 0
        /// Pixels of the old text still on the page.
        var leftover = 0
        /// New text pixels on blank paper that were not drawn in InkRelay's codes.
        var undrawn = 0
        /// Changes outside both rectangles.
        var outside = 0
    }

    private func outcome(_ after: Notebook, from before: Notebook, ink: [UInt8], new block: MeetingText?)
        throws
        -> Outcome
    {
        let was = try before.page(0)
        let now = try after.page(0)
        XCTAssertEqual(nonText(now), nonText(was), "Stroke records must be untouched.")
        let old = try XCTUnwrap(was.boxes.first).region
        var result = Outcome()
        for i in now.main.indices {
            let x = i % Canvas.width
            let y = i / Canvas.width
            var tone: UInt8 = 255
            if let r = block?.region, x >= r.x, x < r.x + r.width, y >= r.y, y < r.y + r.height {
                tone = block!.tones[(y - r.y) * r.width + x - r.x]
            }
            let inOld = x >= old.x && x < old.x + old.width && y >= old.y && y < old.y + old.height
            let pixel = now.main[i]
            if ink[i] != Canvas.clear {
                if !Canvas.isPen(pixel) || Canvas.tones[Int(pixel)] > Canvas.tones[Int(ink[i])] {
                    result.lost += 1
                } else if tone >= 248, pixel != ink[i] {
                    result.altered += 1
                }
            } else if tone < 248 {
                if pixel != Canvas.text(tone) { result.undrawn += 1 }
            } else if inOld {
                if pixel != Canvas.clear { result.leftover += 1 }
            } else if pixel != was.main[i] {
                result.outside += 1
            }
        }
        return result
    }

    // MARK: Codes, records and the stored layer

    func testTextCodesAndPenCodesNeverMeet() {
        for tone in UInt8.min...UInt8.max {
            let text = Canvas.text(tone)
            XCTAssertEqual(text == Canvas.clear, tone >= 248)
            if tone < 248 {
                XCTAssertTrue(Canvas.isText(text))
                XCTAssertFalse(Canvas.isPen(text))
                XCTAssertLessThan(abs(Int(Canvas.tones[Int(text)]) - Int(tone)), 16)
            }
            let pen = Canvas.pen(tone)
            XCTAssertTrue(Canvas.isPen(pen))
            XCTAssertFalse(Canvas.isText(pen))
            XCTAssertNotEqual(pen, Canvas.clear)
        }
        XCTAssertFalse(Canvas.isPen(Canvas.clear))
        XCTAssertFalse(Canvas.isText(Canvas.clear))
    }

    func testTextOverHandwritingNeverLightensIt() throws {
        // One row for each pen code, one column for each text tone.
        let pens = (UInt8.min...UInt8.max).filter { Canvas.isPen($0) }
        XCTAssertTrue(pens.contains(0x66))
        let region = try Region(0, 0, 256, pens.count)
        var pixels = [UInt8](repeating: Canvas.clear, count: Canvas.count)
        for (y, code) in pens.enumerated() {
            for x in 0..<256 { pixels[y * Canvas.width + x] = code }
        }
        let tones = pens.flatMap { _ in (UInt8.min...UInt8.max).map { $0 } }
        tones.withUnsafeBufferPointer { region.draw(text: $0, on: &pixels) }
        var lighter = 0
        var notPen = 0
        var hidden = 0
        var white = 0
        for (y, code) in pens.enumerated() {
            let under = Int(Canvas.tones[Int(code)])
            for tone in 0..<256 {
                let now = pixels[y * Canvas.width + tone]
                let shown = Int(Canvas.tones[Int(now)])
                if !Canvas.isPen(now) { notPen += 1 }
                if shown > under { lighter += 1 }
                if code == Canvas.white {
                    if now != code { white += 1 }
                } else if under - tone >= 16, abs(shown - tone) >= 16 {
                    hidden += 1
                }
            }
        }
        XCTAssertEqual([lighter, notPen, hidden, white], [0, 0, 0, 0])
    }

    func testPathRecordKinds() throws {
        XCTAssertEqual(
            PathKind(stroke(153, 196, 710, 214)),
            .stroke(StrokeBounds(left: 153, top: 196, right: 710, bottom: 214, reach: 9)))
        XCTAssertEqual(
            PathKind(stroke(10, 10, 20, 20, weight: 20_000)),
            .stroke(StrokeBounds(left: 10, top: 10, right: 20, bottom: 20, reach: 64)))
        XCTAssertEqual(
            PathKind(try TextBox.make("Agenda", region: Region(112, 300, 1200, 100), sequence: 1)), .rectangle
        )
        XCTAssertEqual(PathKind(Data([1])), .unknown)
        XCTAssertEqual(PathKind(stroke(700, 10, 20, 20)), .unknown)
        XCTAssertEqual(PathKind(stroke(10, 10, 5000, 20)), .unknown)
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, [44: 7])), .unknown)
        // Too short to say whether it was erased, or it says something else.
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20).prefix(215)), .unknown)
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20).prefix(269)), .unknown)
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, [212: -1])), .unknown)
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, [212: 0x7FFF_FFFF])), .unknown)
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, [212: 5])), .unknown)
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, [266: 1])), .unknown)
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, [266: -98])), .unknown)
        // Erased by the tablet: the number after the two points' data is -99.
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, [266: -99])), .elsewhere)
        XCTAssertEqual(
            PathKind(stroke(10, 10, 20, 20, [212: 3, 266: -99])), PathKind(stroke(10, 10, 20, 20)))
        // The two erasers, and a stroke on the first extra layer.
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, weight: 400, [0: 3, 40: -2])), .elsewhere)
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, weight: 200, [0: 4, 40: -5])), .elsewhere)
        XCTAssertEqual(PathKind(stroke(10, 10, 20, 20, [44: 1])), .elsewhere)

        let note = try tablet(typed(home), strokes: [stroke(1, 2, 3, 4)])
        XCTAssertEqual(try note.page(0).strokes()?.count, 1)
        XCTAssertNil(try tablet(note, strokes: [Data([1])]).page(0).strokes())
    }

    func testStoredHandwritingIsUsedOnlyWhileTheRectangleIsUnchanged() throws {
        let region = try Region(100, 200, 900, 700)
        var pixels = [UInt8](repeating: Canvas.clear, count: Canvas.count)
        var layer = [UInt8](repeating: Canvas.clear, count: region.width * region.height)
        for i in stride(from: 5000, to: 400_000, by: 37) { layer[i] = UInt8(i % 15) * 16 + 15 }
        for i in 500_000..<520_000 { layer[i] = Canvas.ink }
        region.put(layer, into: &pixels)
        XCTAssertEqual(region.cut(from: pixels), layer)

        var index = TypographyIndex(Data(), before: 0)
        index.keep(layer, for: 3, in: region, of: pixels)
        XCTAssertEqual(index.values.keys.sorted(), [-4])
        XCTAssertEqual(index.ink(for: 3, in: region, of: pixels), layer)
        XCTAssertNil(index.ink(for: 2, in: region, of: pixels))
        XCTAssertNil(index.ink(for: 3, in: try Region(100, 200, 900, 699), of: pixels))
        var changed = pixels
        changed[region.row(5).lowerBound + 5] = Canvas.ink
        XCTAssertNil(index.ink(for: 3, in: region, of: changed))
        var outside = pixels
        outside[0] = Canvas.ink
        XCTAssertEqual(index.ink(for: 3, in: region, of: outside), layer)

        // The index survives the file format and an older build's lookups.
        var data = Data(count: 64)
        try index.append(to: &data)
        XCTAssertEqual(TypographyIndex(data, before: data.count).ink(for: 3, in: region, of: pixels), layer)
        index.keep([UInt8](repeating: Canvas.clear, count: layer.count), for: 3, in: region, of: pixels)
        XCTAssertTrue(index.values.isEmpty)
    }

    func testTheStoredLayerGivesWayToTheSizeLimits() throws {
        // Noise does not pack. Past its own limit the layer is not stored.
        func noise(_ region: Region) -> [UInt8] {
            (0..<(region.width * region.height)).map { UInt8($0 % 15) * 16 + 15 }
        }
        var pixels = [UInt8](repeating: Canvas.clear, count: Canvas.count)
        let large = try Region(100, 200, 900, 700)
        large.put(noise(large), into: &pixels)
        var index = TypographyIndex(Data(), before: 0)
        index.keep(noise(large), for: 3, in: large, of: pixels)
        XCTAssertTrue(index.values.isEmpty)

        // A smaller one fits, until the block's typography needs the room.
        let small = try Region(100, 200, 400, 450)
        let layer = noise(small)
        XCTAssertTrue((200_000...512 * 1024).contains(Canvas.encode(layer).count))
        small.put(layer, into: &pixels)
        index.keep(layer, for: 3, in: small, of: pixels)
        XCTAssertEqual(index.ink(for: 3, in: small, of: pixels), layer)
        index.values[3] = Data(count: 600_000)
        index.keep(layer, for: 3, in: small, of: pixels)
        XCTAssertEqual(index.values.keys.sorted(), [3])
        var data = Data(count: 64)
        XCTAssertNoThrow(try index.append(to: &data))
        XCTAssertEqual(TypographyIndex(data, before: data.count).values[3]?.count, 600_000)
    }

    // MARK: Text typed here, marked on the tablet

    func testMarksOnTextTypedHereSurviveEdits() throws {
        let sent = try typed(home)
        var strokes = [Data]()
        let marked = try tablet(sent) { pixels in
            strokes = self.loneMarks(&pixels)
            // A line struck through the first row, across every letter.
            strokes.append(self.pen(&pixels, 215, 322, 960, 324))
        }
        let returned = try tablet(marked, strokes: strokes)
        let ink = try ink(on: returned, since: sent)

        // The text moves down and the block grows. Nothing of the pen may go.
        let moved = try block(Region(200, 300, 800, 170), rows: [34, 130])
        let once = try returned.applying(.meeting(box: 0, text: moved), to: 0)
        XCTAssertEqual(try outcome(once, from: returned, ink: ink, new: moved), Outcome())
        XCTAssertFalse(try once.page(0).typography.values.keys.filter { $0 < 0 }.isEmpty)

        // Letters now lie on parts of the struck line that were between
        // letters before. Where a letter is darker, the darker pixel shows.
        let across = try block(home, shift: 20)
        let twice = try once.applying(.meeting(box: 0, text: across), to: 0)
        XCTAssertEqual(try outcome(twice, from: once, ink: ink, new: across), Outcome())
        let shown = try twice.page(0).main
        XCTAssertGreaterThan(
            ink.indices.filter { ink[$0] != Canvas.clear && shown[$0] != ink[$0] }.count, 100)

        // The letters move away again. The marks are exactly as drawn.
        let thrice = try twice.applying(.meeting(box: 0, text: moved), to: 0)
        XCTAssertEqual(try outcome(thrice, from: twice, ink: ink, new: moved), Outcome())

        // The tablet rewrites the page while letters lie on the line, without
        // redrawing them. The stored layer is gone. The marks are still told
        // from the text by their codes, and none of their pixels is lost:
        // those that were under darker letters keep the darker tone.
        let again = try tablet(twice)
        let last = try again.applying(.meeting(box: 0, text: moved), to: 0)
        var kept = try outcome(last, from: again, ink: ink, new: moved)
        XCTAssertGreaterThan(kept.altered, 100)
        kept.altered = 0
        XCTAssertEqual(kept, Outcome())
    }

    // MARK: Text redrawn by the tablet

    func testMarksOnTextRedrawnByTheTabletSurviveEdits() throws {
        let sent = try tablet(typed(home)) { self.redrawnByTablet(&$0, in: self.home) }
        var strokes = [Data]()
        let marked = try tablet(sent) { strokes = self.loneMarks(&$0) }
        let returned = try tablet(marked, strokes: strokes)
        let ink = try ink(on: returned, since: sent)
        XCTAssertNil(try returned.page(0).styles(for: 0))

        let taller = try Region(200, 300, 800, 170)
        let moved = try block(taller, rows: [34, 130])
        let once = try returned.applying(.meeting(box: 0, text: moved), to: 0)
        XCTAssertEqual(try outcome(once, from: returned, ink: ink, new: moved), Outcome())
        let back = try block(home)
        let twice = try once.applying(.meeting(box: 0, text: back), to: 0)
        XCTAssertEqual(try outcome(twice, from: once, ink: ink, new: back), Outcome())
    }

    func testAMarkAcrossTabletTextKeepsWhatShowsOfIt() throws {
        let sent = try tablet(typed(home)) { self.redrawnByTablet(&$0, in: self.home) }
        var strokes = [Data]()
        let marked = try tablet(sent) { strokes = [self.pen(&$0, 215, 322, 960, 324)] }
        let returned = try tablet(marked, strokes: strokes)
        let ink = try ink(on: returned, since: sent)
        let visible = ink.filter { $0 != Canvas.clear }.count

        // All new text is below the old, so whatever stays is easy to count.
        let lower = try block(Region(200, 300, 800, 220), rows: [150, 190])
        let edited = try returned.applying(.meeting(box: 0, text: lower), to: 0)
        let result = try outcome(edited, from: returned, ink: ink, new: lower)
        XCTAssertEqual(result.undrawn, 0)
        XCTAssertEqual(result.outside, 0)
        XCTAssertEqual(result.altered, 0)
        // The line is one mark with every letter it crosses. None of what
        // showed of it is lost. Where it ran through a letter, the part of
        // the letter right beside it stays with it: less than a third here.
        XCTAssertGreaterThan(visible, 3000)
        XCTAssertEqual(result.lost, 0)
        let crossed = try Region(200, 310, 800, 24).cut(from: sent.page(0).main).filter { $0 != Canvas.clear }
            .count
        XCTAssertLessThan(result.leftover * 3, crossed, "\(result.leftover) of \(crossed) text pixels left")
        XCTAssertTrue(try Region(200, 360, 800, 24).isClear(in: edited.page(0).main))
    }

    // MARK: Text drawn before InkRelay had codes of its own

    func testMarksOnTextFromAnOlderInkRelaySurviveEdits() throws {
        let sent = try tablet(typed(home)) { self.drawnBeforeOwnCodes(&$0, in: self.home) }
        XCTAssertTrue(try sent.page(0).main.allSatisfy { $0 == Canvas.clear || Canvas.isPen($0) })
        var strokes = [Data]()
        let marked = try tablet(sent) { strokes = self.loneMarks(&$0) }
        let returned = try tablet(marked, strokes: strokes)
        let ink = try ink(on: returned, since: sent)

        let moved = try block(Region(200, 300, 800, 170), rows: [34, 130])
        let once = try returned.applying(.meeting(box: 0, text: moved), to: 0)
        XCTAssertEqual(try outcome(once, from: returned, ink: ink, new: moved), Outcome())

        // A stroke through the letters cannot be told from them. Nothing of it
        // is lost. The letters outside its bounds are redrawn as usual.
        var crossing = [Data]()
        let struck = try tablet(sent) { crossing = [self.pen(&$0, 215, 322, 960, 324)] }
        let through = try tablet(struck, strokes: crossing)
        let line = try self.ink(on: through, since: sent)
        let lower = try block(Region(200, 300, 800, 220), rows: [150, 190])
        let edited = try through.applying(.meeting(box: 0, text: lower), to: 0)
        let result = try outcome(edited, from: through, ink: line, new: lower)
        XCTAssertEqual(result.lost, 0)
        XCTAssertEqual(result.altered, 0)
        XCTAssertEqual(result.undrawn, 0)
        let secondRow = try Region(200, 360, 800, 24)
        XCTAssertTrue(secondRow.isClear(in: try edited.page(0).main))
    }

    func testWithoutStrokesInTheBlockItIsRedrawnWhole() throws {
        let blank = [UInt8](repeating: Canvas.clear, count: Canvas.count)
        let moved = try block(Region(200, 300, 800, 170), rows: [34, 130])
        let renderings: [(inout [UInt8], Region) -> Void] = [redrawnByTablet, drawnBeforeOwnCodes]
        for redraw in renderings {
            // No stroke records at all.
            let plain = try tablet(typed(home)) { redraw(&$0, self.home) }
            let edited = try plain.applying(.meeting(box: 0, text: moved), to: 0)
            XCTAssertEqual(try outcome(edited, from: plain, ink: blank, new: moved), Outcome())

            // A drawing elsewhere on the page.
            var strokes = [Data]()
            let drawn = try tablet(plain) { strokes = [self.pen(&$0, 300, 900, 700, 1200)] }
            let returned = try tablet(drawn, strokes: strokes)
            let after = try returned.applying(.meeting(box: 0, text: moved), to: 0)
            XCTAssertEqual(try outcome(after, from: returned, ink: blank, new: moved), Outcome())
            XCTAssertEqual(
                try after.page(0).main[1000 * Canvas.width + 433],
                try returned.page(0).main[1000 * Canvas.width + 433])
        }
    }

    func testRecordsWithoutInkOnTheMainLayerHoldNoTextInPlace() throws {
        // All three lie right over the first row of letters.
        let stale = [
            stroke(215, 315, 960, 330, [266: -99]), stroke(215, 315, 960, 330, weight: 400, [0: 3, 40: -2]),
            stroke(215, 315, 960, 330, [44: 1]),
        ]
        let blank = [UInt8](repeating: Canvas.clear, count: Canvas.count)
        let moved = try block(Region(200, 300, 800, 170), rows: [34, 130])
        let renderings: [(inout [UInt8], Region) -> Void] = [redrawnByTablet, drawnBeforeOwnCodes]
        for redraw in renderings {
            let page = try tablet(typed(home), strokes: stale) { redraw(&$0, self.home) }
            XCTAssertEqual(try page.page(0).strokes(), [])
            let edited = try page.applying(.meeting(box: 0, text: moved), to: 0)
            XCTAssertEqual(try outcome(edited, from: page, ink: blank, new: moved), Outcome())
        }
    }

    func testAnUnreadablePathRecordKeepsEverythingDrawn() throws {
        let old = try tablet(typed(home), strokes: [Data([7])]) {
            self.drawnBeforeOwnCodes(&$0, in: self.home)
        }
        let lower = try block(Region(200, 300, 800, 220), rows: [150, 190])
        let edited = try old.applying(.meeting(box: 0, text: lower), to: 0)
        let before = try old.page(0).main
        let after = try edited.page(0).main
        XCTAssertFalse(before.indices.contains { before[$0] != Canvas.clear && after[$0] != before[$0] })

        // Text in InkRelay's own codes needs no record to be told from ink.
        let new = try tablet(typed(home), strokes: [Data([7])])
        let redone = try new.applying(.meeting(box: 0, text: lower), to: 0)
        let blank = [UInt8](repeating: Canvas.clear, count: Canvas.count)
        XCTAssertEqual(try outcome(redone, from: new, ink: blank, new: lower), Outcome())
    }

    func testTracingStrokesHasABudget() throws {
        // A frame around the page, and text from an older InkRelay inside it.
        let sent = try tablet(typed(home)) { self.drawnBeforeOwnCodes(&$0, in: self.home) }
        let framed = try tablet(sent) {
            for (x0, y0, x1, y1) in [
                (100, 100, 1800, 100), (1800, 100, 1800, 2400), (1800, 2400, 100, 2400),
                (100, 2400, 100, 100),
            ] {
                _ = self.pen(&$0, x0, y0, x1, y1)
            }
        }
        let ink = try ink(on: framed, since: sent)
        let lower = try block(Region(200, 300, 800, 220), rows: [150, 190])
        func records(_ count: Int) -> [Data] {
            (0..<count).map { stroke(100 + $0 % 6, 100 + $0 / 6, 1800, 2400) }
        }
        XCTAssertGreaterThan(42 * 1700 * 2300, InkMask.budget)
        XCTAssertLessThan(30 * 1720 * 2320, InkMask.budget)

        // Thirty strokes with their own bounds are traced. The frame fills
        // each of them, so the text inside is redrawn. Records that repeat
        // one of them cost nothing more.
        let traced = try tablet(framed, strokes: records(30) + Array(repeating: records(1)[0], count: 2000))
        let edited = try traced.applying(.meeting(box: 0, text: lower), to: 0)
        XCTAssertEqual(try outcome(edited, from: traced, ink: ink, new: lower), Outcome())

        // Forty-two are too many to trace. Everything drawn is kept.
        let many = try tablet(framed, strokes: records(42))
        let kept = try outcome(
            many.applying(.meeting(box: 0, text: lower), to: 0), from: many, ink: ink, new: lower)
        XCTAssertEqual(kept.lost, 0)
        XCTAssertEqual(kept.outside, 0)
        XCTAssertGreaterThan(kept.leftover, 1000)
    }

    // MARK: The other ways a block changes

    func testReplacingOneLineKeepsMarks() throws {
        let line = try Region(112, 300, 1200, 100)
        let sent = try Fixture.make(ink: false).applying(.insert(line, "Agenda"), to: 0)
        var strokes = [Data]()
        let marked = try tablet(sent) {
            strokes = [self.pen(&$0, 1000, 340, 1010, 360), self.pen(&$0, 1010, 360, 1040, 320)]
        }
        let returned = try tablet(marked, strokes: strokes)
        let ink = try ink(on: returned, since: sent)
        var note = returned
        for text in ["Recap", "Minutes", "Done"] {
            let next = try note.applying(.replace(box: 0, text: text), to: 0)
            let page = try next.page(0)
            XCTAssertEqual(page.boxes.first?.text, text)
            XCTAssertEqual(nonText(page), strokes)
            XCTAssertFalse(ink.indices.contains { ink[$0] != Canvas.clear && page.main[$0] != ink[$0] })
            let drawn = line.cut(from: page.main).filter { Canvas.isText($0) }.count
            XCTAssertGreaterThan(drawn, 300)
            XCTAssertNotEqual(page.main, try note.page(0).main)
            note = next
        }
    }

    func testRemovingABlockAndMovingItLeaveMarksInPlace() throws {
        let sent = try typed(home)
        var strokes = [Data]()
        let marked = try tablet(sent) { strokes = self.loneMarks(&$0) }
        let returned = try tablet(marked, strokes: strokes)
        let ink = try ink(on: returned, since: sent)
        let edited = try returned.applying(.meeting(box: 0, text: block(home, rows: [20, 70])), to: 0)

        let removed = try edited.applying(.removeMeeting(box: 0), to: 0)
        XCTAssertEqual(try removed.page(0).main, ink)
        XCTAssertTrue(try removed.page(0).boxes.isEmpty)
        XCTAssertTrue(try removed.page(0).typography.values.isEmpty)
        XCTAssertEqual(nonText(try removed.page(0)), strokes)

        let elsewhere = try block(Region(200, 900, 800, 120))
        try edited.page(0).validatePlacement(elsewhere.region, replacing: 0)
        let moved = try edited.applying(.meeting(box: 0, text: elsewhere), to: 0)
        XCTAssertEqual(try outcome(moved, from: edited, ink: ink, new: elsewhere), Outcome())
        XCTAssertTrue(try moved.page(0).typography.values.keys.allSatisfy { $0 >= 0 })

        // A moved block and a new one still need blank paper.
        let onInk = try block(Region(180, 320, 400, 120))
        for box in [0, nil] {
            XCTAssertThrowsError(try moved.applying(.meeting(box: box, text: onInk), to: 0)) {
                XCTAssertEqual($0 as? NoteError, .textOverlap)
            }
        }
    }

    func testABlockMovedAcrossItsOwnMarksKeepsThem() throws {
        let sent = try typed(home)
        var strokes = [Data]()
        let marked = try tablet(sent) { strokes = self.loneMarks(&$0) }
        let returned = try tablet(marked, strokes: strokes)
        let ink = try ink(on: returned, since: sent)

        // Sixty pixels down. The new rectangle still holds the line that was
        // drawn under the second row, and a row of text lands on it.
        let lower = try block(Region(200, 360, 800, 120), rows: [24, 70])
        XCTAssertFalse(
            try lower.region.isClear(in: returned.page(0).main.map { Canvas.isText($0) ? Canvas.clear : $0 }))
        try returned.page(0).validatePlacement(lower.region, replacing: 0)
        let moved = try returned.applying(.meeting(box: 0, text: lower), to: 0)
        XCTAssertEqual(try outcome(moved, from: returned, ink: ink, new: lower), Outcome())
        // The tick is above the block now, on paper the block has left.
        // Moving back onto it is refused, as for any other handwriting.
        XCTAssertThrowsError(try moved.applying(.meeting(box: 0, text: block(home)), to: 0)) {
            XCTAssertEqual($0 as? NoteError, .textOverlap)
        }
    }

    func testABlockGrowsBackOverMarksItLeftBehind() throws {
        let sent = try typed(home)
        var strokes = [Data]()
        let marked = try tablet(sent) { strokes = self.loneMarks(&$0) }
        let returned = try tablet(marked, strokes: strokes)
        let ink = try ink(on: returned, since: sent)

        // The second row is deleted. The line drawn under it is now below the block.
        let short = try block(Region(200, 300, 800, 60), rows: [10], string: "Agenda")
        let shrunk = try returned.applying(.meeting(box: 0, text: short), to: 0)
        XCTAssertEqual(try outcome(shrunk, from: returned, ink: ink, new: short), Outcome())
        XCTAssertFalse(try Region(200, 380, 800, 40).isClear(in: shrunk.page(0).main))

        // Typing the row again grows the block over that line, and one more
        // row lands right on it. The line is kept under the text.
        let tall = try block(
            Region(200, 300, 800, 130), rows: [10, 60, 84], string: "Agenda\nDecisions\nActions")
        try shrunk.page(0).validatePlacement(tall.region, replacing: 0)
        let grown = try shrunk.applying(.meeting(box: 0, text: tall), to: 0)
        XCTAssertEqual(try outcome(grown, from: shrunk, ink: ink, new: tall), Outcome())
        let covered = try grown.page(0).main
        XCTAssertGreaterThan(
            ink.indices.filter { ink[$0] != Canvas.clear && covered[$0] != ink[$0] }.count, 20)
        let again = try grown.applying(.meeting(box: 0, text: short), to: 0)
        XCTAssertEqual(try outcome(again, from: grown, ink: ink, new: short), Outcome())

        // It may not grow into another block.
        let other = try again.applying(
            .meeting(box: nil, text: block(Region(200, 500, 800, 60), rows: [10])), to: 0)
        let reaching = try block(Region(200, 300, 800, 230), rows: [10, 190])
        XCTAssertThrowsError(try other.applying(.meeting(box: 0, text: reaching), to: 0)) {
            XCTAssertEqual($0 as? NoteError, .textOverlap)
        }
    }

    func testTheEditorPaperShowsMarksButNotTheOpenBlock() throws {
        let renderings: [((inout [UInt8], Region) -> Void)?] = [nil, redrawnByTablet, drawnBeforeOwnCodes]
        for redraw in renderings {
            let sent = try tablet(typed(home)) { redraw?(&$0, self.home) }
            var strokes = [Data]()
            let marked = try tablet(sent) { strokes = self.loneMarks(&$0) }
            let returned = try tablet(marked, strokes: strokes)
            let ink = try ink(on: returned, since: sent)
            let paper = try returned.image(0, hidingText: 0)
            let shown = try XCTUnwrap(paper.dataProvider?.data) as Data
            XCTAssertFalse(
                ink.indices.contains {
                    shown[$0] != (ink[$0] == Canvas.clear ? 255 : Canvas.tones[Int(ink[$0])])
                })
        }
    }

    // MARK: Through the editor

    @MainActor
    func testTypingInABlockWithMarksKeepsThem() async throws {
        let line = try Region(170, 420, 1450, 82)
        let sent = try Fixture.make(ink: false, ruled: true).applying(
            .insert(line, "Publish the notes"), to: 0)
        var strokes = [Data]()
        let marked = try tablet(sent) {
            self.redrawnByTablet(&$0, in: line)
            strokes = [
                self.pen(&$0, 1400, 440, 1420, 480), self.pen(&$0, 1420, 480, 1500, 430),
                self.pen(&$0, 150, 455, 176, 470),
            ]
        }
        let returned = try tablet(marked, strokes: strokes)
        var redrawn = try sent.page(0).main
        redrawnByTablet(&redrawn, in: line)
        var ink = try returned.page(0).main
        for i in ink.indices where ink[i] == redrawn[i] { ink[i] = Canvas.clear }
        XCTAssertGreaterThan(ink.filter { $0 != Canvas.clear }.count, 500)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Marked.note")
        try returned.bytes.write(to: url)
        let editor = Workspace(defaults: ScratchDefaults(), backups: folder.appendingPathComponent("Backups"))
        editor.open(url, addToRecents: false)
        let click = CGPoint(x: 300, y: 445)
        editor.select(start: click, end: click)
        let session = try XCTUnwrap(editor.writing)
        XCTAssertEqual(editor.draft, "Publish the notes")

        // While the block is open its text is hidden and the marks are not.
        let paper = try XCTUnwrap(editor.writingPaper?.dataProvider?.data) as Data
        let blank = try XCTUnwrap(Fixture.make(ink: false, ruled: true).image(0).dataProvider?.data) as Data
        XCTAssertFalse(
            ink.indices.contains {
                paper[$0] != (ink[$0] == Canvas.clear ? blank[$0] : Canvas.tones[Int(ink[$0])])
            })

        session.view.insertText(
            "\nSend them out", replacementRange: NSRange(location: session.content.length, length: 0))
        XCTAssertTrue(editor.finishWriting(), editor.message ?? "")
        let page = try XCTUnwrap(editor.snapshot?.note).page(0)
        XCTAssertEqual(page.boxes.first?.text, "Publish the notes\nSend them out")
        XCTAssertEqual(nonText(page), strokes)
        XCTAssertFalse(
            ink.indices.contains {
                ink[$0] != Canvas.clear
                    && (!Canvas.isPen(page.main[$0])
                        || Canvas.tones[Int(page.main[$0])] > Canvas.tones[Int(ink[$0])])
            })
        // Nothing of the tablet's rendering is left: only pen codes and InkRelay's own.
        XCTAssertTrue(page.main.allSatisfy { $0 == Canvas.clear || Canvas.isPen($0) || Canvas.isText($0) })

        // Typing again changes the text only.
        editor.select(start: click, end: click)
        let second = try XCTUnwrap(editor.writing)
        second.view.insertText("!", replacementRange: NSRange(location: second.content.length, length: 0))
        XCTAssertTrue(editor.finishWriting(), editor.message ?? "")
        let later = try XCTUnwrap(editor.snapshot?.note).page(0)
        XCTAssertEqual(later.boxes.first?.text, "Publish the notes\nSend them out!")
        XCTAssertEqual(nonText(later), strokes)
        let first = page.handwriting(in: try XCTUnwrap(page.boxes.first))
        XCTAssertEqual(later.handwriting(in: try XCTUnwrap(later.boxes.first)), first)
        XCTAssertEqual(try Storage.read(url).bytes, returned.bytes)
    }

    // MARK: A real notebook, kept off the repository

    /// For a notebook that came back from the tablet with pen marks on its
    /// text. Types one more line into every block through the editor, twice,
    /// and checks what has to hold on any page. Set INKRELAY_MARKED to the
    /// file. INKRELAY_MARKED_OUT names a folder for pictures and the edited copy.
    @MainActor
    func testLocalMarkedNotebook() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["INKRELAY_MARKED"] else {
            throw XCTSkip("Optional local copy of a notebook that was marked on the tablet")
        }
        let source = try Storage.read(URL(fileURLWithPath: path))
        let out = env["INKRELAY_MARKED_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Marked.note")
        try source.bytes.write(to: url)
        let editor = Workspace(defaults: ScratchDefaults(), backups: folder.appendingPathComponent("Backups"))
        editor.open(url, addToRecents: false)
        var pages = 0
        // A block that fills its page continues on a new one. Later pages then sit further on.
        var added = 0
        for original in 0..<source.pageCount {
            let before = try source.page(original)
            let index = original + added
            defer { added = editor.count - source.pageCount }
            guard before.boxes.count == 1, let box = before.boxes.first else { continue }
            let old = box.region
            var marks = InkMask(old.cut(from: before.main), width: old.width)
            let foreign = marks.codes.contains { $0 != Canvas.clear && !Canvas.isPen($0) }
            // Without text in other codes there is nothing here to compare the marks with.
            if foreign { marks.markPenOnly() }
            let strokes = before.strokes()?.count ?? -1
            if index != editor.number { editor.navigate(index) }
            let click = CGPoint(x: old.x + 5, y: old.y + 5)
            editor.select(start: click, end: click)
            guard let session = editor.writing, editor.draft == box.text else {
                XCTFail("Page \(index + 1): the block did not open.")
                continue
            }
            let paper = editor.writingPaper
            session.view.insertText(
                "\nEdited on the Mac", replacementRange: NSRange(location: session.content.length, length: 0))
            guard editor.finishWriting() else {
                print("MARKED page \(index + 1): refused: \(editor.message ?? "no message")")
                editor.message = nil
                editor.clear()
                continue
            }
            pages += 1
            let once = try XCTUnwrap(editor.snapshot?.note).page(index)
            let new = try XCTUnwrap(once.boxes.first).region
            XCTAssertEqual(nonText(once), nonText(before), "Page \(index + 1): stroke records changed.")
            var lost = 0
            var outside = 0
            var tablet = 0
            for i in once.main.indices {
                let x = i % Canvas.width
                let y = i / Canvas.width
                let pixel = once.main[i]
                let inOld = x >= old.x && x < old.x + old.width && y >= old.y && y < old.y + old.height
                let inNew = x >= new.x && x < new.x + new.width && y >= new.y && y < new.y + new.height
                if inOld, marks.kept[(y - old.y) * old.width + x - old.x],
                    !Canvas.isPen(pixel) || Canvas.tones[Int(pixel)] > Canvas.tones[Int(before.main[i])]
                {
                    lost += 1
                }
                if inNew, pixel != Canvas.clear, !Canvas.isPen(pixel), !Canvas.isText(pixel) { tablet += 1 }
                if !inOld, !inNew, pixel != before.main[i] { outside += 1 }
            }
            XCTAssertEqual(lost, 0, "Page \(index + 1): pen pixels lost.")
            XCTAssertEqual(outside, 0, "Page \(index + 1): pixels changed outside the block.")
            XCTAssertEqual(tablet, 0, "Page \(index + 1): old text left in the block.")

            editor.select(start: click, end: click)
            let second = try XCTUnwrap(editor.writing)
            second.view.insertText("!", replacementRange: NSRange(location: second.content.length, length: 0))
            XCTAssertTrue(editor.finishWriting(), editor.message ?? "")
            let twice = try XCTUnwrap(editor.snapshot?.note).page(index)
            let first = once.handwriting(in: try XCTUnwrap(once.boxes.first))
            let kept = first.filter { $0 != Canvas.clear }.count
            XCTAssertEqual(twice.handwriting(in: try XCTUnwrap(twice.boxes.first)), first)
            XCTAssertEqual(nonText(twice), nonText(before))
            print(
                "MARKED page \(index + 1): strokes \(strokes), block \(old.tag) -> \(new.tag), mark pixels checked "
                    + "\(marks.kept.filter { $0 }.count), handwriting kept in block \(kept), lost \(lost), "
                    + "old text left \(tablet), changed outside \(outside)")
            if let out {
                try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                try png(
                    source.image(original), out.appendingPathComponent("\(name)-p\(index + 1)-before.png"))
                if let paper {
                    try png(paper, out.appendingPathComponent("\(name)-p\(index + 1)-editing.png"))
                }
                try png(
                    try XCTUnwrap(editor.snapshot?.note).image(index),
                    out.appendingPathComponent("\(name)-p\(index + 1)-after.png"))
            }
        }
        XCTAssertGreaterThan(pages, 0, "No block could be edited.")
        if let out {
            let result = try XCTUnwrap(editor.snapshot?.note)
            try result.bytes.write(to: out.appendingPathComponent("\(name)-edited.note"))
        }
        XCTAssertEqual(try Storage.read(url).bytes, source.bytes)
    }

    private func png(_ image: CGImage, _ url: URL) throws {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: image.width / 2, height: image.height / 2, bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width / 2, height: image.height / 2))
        let file = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(file, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(file))
    }
}
