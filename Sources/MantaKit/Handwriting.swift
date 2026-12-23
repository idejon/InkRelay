import CryptoKit
import Foundation

// Text blocks and handwriting share the main layer. When a block is redrawn,
// only its own text pixels may go. Three things tell the two apart:
//
// 1. InkRelay draws text in sixteen codes of its own (low nibble B). The
//    tablet's pens use 0x61, the grey and marker codes, and codes ending in F.
// 2. Every pen stroke has a path record with its bounds on the page.
// 3. While a page has only been edited here, the handwriting kept under a
//    block is stored beside the block's typography, pixel for pixel.

extension Canvas {
    /// A text tone as one of InkRelay's own codes.
    static func text(_ tone: UInt8) -> UInt8 { tone >= 248 ? clear : tone / 16 * 16 + 11 }

    static func isText(_ code: UInt8) -> Bool { code & 0x0F == 0x0B }

    static let white: UInt8 = 0x65

    /// Codes a pen can leave. 0x62 is blank paper.
    static func isPen(_ code: UInt8) -> Bool {
        switch code {
        case 0x61, 0x63...0x68, 0x9D, 0x9E, 0xC9, 0xCA: true
        default: code & 0x0F == 0x0F
        }
    }

    /// A tone as a pen code, for text that is darker than the handwriting it
    /// crosses. The pixel stays handwriting, so no part of a stroke is lost.
    static func pen(_ tone: UInt8) -> UInt8 { tone < 8 ? ink : min(239, tone / 16 * 16 + 15) }
}

extension Region {
    func cut(from pixels: [UInt8]) -> [UInt8] {
        var layer = [UInt8]()
        layer.reserveCapacity(width * height)
        for i in 0..<height { layer.append(contentsOf: pixels[row(i)]) }
        return layer
    }

    func put(_ layer: [UInt8], into pixels: inout [UInt8]) {
        for i in 0..<height { pixels.replaceSubrange(row(i), with: layer[(i * width)..<((i + 1) * width)]) }
    }

    /// Draw text over whatever handwriting is in the rectangle. Blank text
    /// pixels change nothing. Where both are drawn the darker one shows. A
    /// handwriting pixel never gets lighter.
    func draw(text tones: UnsafeBufferPointer<UInt8>, on pixels: inout [UInt8]) {
        for y in 0..<height {
            let start = row(y).lowerBound
            for x in 0..<width {
                let tone = tones[y * width + x]
                guard tone < 248 else { continue }
                let under = pixels[start + x]
                if under == Canvas.clear {
                    pixels[start + x] = Canvas.text(tone)
                } else if under != Canvas.white {
                    let code = Canvas.pen(tone)
                    if Canvas.tones[Int(code)] < Canvas.tones[Int(under)] { pixels[start + x] = code }
                }
            }
        }
    }
}

/// The bounds of one pen stroke, from its path record.
struct StrokeBounds: Hashable {
    let left, top, right, bottom, reach: Int
}

enum PathKind: Equatable {
    /// A text box, title or link. It has no ink of its own.
    case rectangle
    /// A stroke on another layer, a stroke the tablet has erased, or a pass
    /// of an eraser. The record stays in the table, and its bounds say
    /// nothing about ink on the main layer.
    case elsewhere
    case stroke(StrokeBounds)
    /// Not understood, so its ink could be anywhere on the page.
    case unknown

    /// Path records share one header: the weight at offset 8, the layer at
    /// 44, the bounds at 100 to 120, and -1 at 124 for rectangles. Pens carry
    /// 5000 at offset 40 and erasers a negative number. A stroke lists its
    /// points from offset 216 on, followed by three more values per point.
    /// The number after those is 0 until the stroke is erased, and -99 after.
    /// A record that cannot be read that far, or holds anything else there,
    /// is not understood.
    init(_ record: Data) {
        func signed(_ offset: Int) -> Int? {
            (try? record.number(at: offset)).map { Int(Int32(truncatingIfNeeded: $0)) }
        }
        guard record.count >= 128, let kind = signed(124), let tool = signed(40), let layer = signed(44),
            let left = signed(100), let top = signed(104), let right = signed(116), let bottom = signed(120),
            let weight = signed(8)
        else {
            self = .unknown
            return
        }
        if kind == -1 {
            self = .rectangle
        } else if tool < 0 || (1...3).contains(layer) {
            self = .elsewhere
        } else if let points = signed(212), points >= 0, signed(236 + 15 * points) == -99 {
            self = .elsewhere
        } else if layer == 0, let points = signed(212), points >= 0, signed(236 + 15 * points) == 0,
            left >= 0, top >= 0, left <= right, top <= bottom, right < Canvas.width + 64,
            bottom < Canvas.height + 64
        {
            // Pixels reach past the recorded bounds by about half the pen width.
            self = .stroke(
                StrokeBounds(
                    left: left, top: top, right: right, bottom: bottom, reach: min(64, max(6, weight / 100))))
        } else {
            self = .unknown
        }
    }
}

extension Page {
    /// Where the pen strokes on this page are. nil if any record could not be
    /// read, in which case every drawn pixel has to be treated as possible ink.
    func strokes() -> [StrokeBounds]? {
        var found = [StrokeBounds]()
        for (index, record) in paths.records.enumerated() where TextBox(record: record, index: index) == nil {
            switch PathKind(record) {
            case .rectangle, .elsewhere: continue
            case .unknown: return nil
            case .stroke(let bounds): found.append(bounds)
            }
        }
        return found
    }

    /// The handwriting inside a text block's rectangle: one code per pixel of
    /// the rectangle, blank where there is none. Everything else drawn there
    /// is the block's text.
    func handwriting(in box: TextBox) -> [UInt8] {
        let region = box.region
        if let kept = typography.ink(for: box.id, in: region, of: main) { return kept }
        var layer = region.cut(from: main)
        var own = 0
        var foreign = 0
        for code in layer where code != Canvas.clear && !Canvas.isPen(code) {
            if Canvas.isText(code) { own += 1 } else { foreign += 1 }
        }
        if own > 0, foreign * 9 <= own {
            // InkRelay drew this text. Its codes are never a pen's.
            for i in layer.indices where Canvas.isText(layer[i]) { layer[i] = Canvas.clear }
            return layer
        }
        // Text from the tablet, or from an InkRelay older than 0.7.0, shares
        // codes with the pens. Start from where the stroke records say ink is.
        var ink = InkMask(layer, width: region.width)
        ink.mark(strokes(), on: main, in: region)
        if foreign > 0 {
            ink.markPenOnly()
            ink.dropTabletText()
        }
        for i in layer.indices where !ink.kept[i] { layer[i] = Canvas.clear }
        return layer
    }
}

/// Works on one rectangle. `kept` ends up true for handwriting.
struct InkMask {
    let codes: [UInt8]
    let width: Int
    let height: Int
    var kept: [Bool]

    init(_ codes: [UInt8], width: Int) {
        self.codes = codes
        self.width = width
        height = codes.count / width
        kept = [Bool](repeating: false, count: codes.count)
    }

    /// Calls `visit` for each of the up to eight neighbours inside the grid.
    @inline(__always)
    static func around(_ i: Int, _ width: Int, _ height: Int, _ visit: (Int) -> Void) {
        let x = i % width
        let y = i / width
        for dy in -1...1 where y + dy >= 0 && y + dy < height {
            for dx in -1...1 where (dx != 0 || dy != 0) && x + dx >= 0 && x + dx < width {
                visit(i + dy * width + dx)
            }
        }
    }

    /// Pixels looked at while tracing strokes, as a number of whole pages.
    /// Past it everything drawn is kept, as for a record that cannot be read.
    static let budget = 32 * Canvas.count

    /// A stroke is one connected mark that fills its recorded bounds. Keep
    /// the marks that do. If none does, keep everything drawn there.
    mutating func mark(_ strokes: [StrokeBounds]?, on page: [UInt8], in region: Region) {
        guard let strokes else {
            for i in codes.indices where codes[i] != Canvas.clear { kept[i] = true }
            return
        }
        var cost = 0
        var traced = Set<StrokeBounds>()
        for stroke in strokes where traced.insert(stroke).inserted {
            let x0 = max(0, stroke.left - stroke.reach)
            let y0 = max(0, stroke.top - stroke.reach)
            let x1 = min(Canvas.width - 1, stroke.right + stroke.reach)
            let y1 = min(Canvas.height - 1, stroke.bottom + stroke.reach)
            guard x0 <= x1, y0 <= y1, x1 >= region.x, x0 < region.x + region.width,
                y1 >= region.y, y0 < region.y + region.height
            else { continue }
            let w = x1 - x0 + 1
            let h = y1 - y0 + 1
            cost += w * h
            guard cost <= Self.budget else { return mark(nil, on: page, in: region) }
            var seen = [Bool](repeating: false, count: w * h)
            var drawn = [Int]()
            var spanning = [Int]()
            var stack = [Int]()
            for start in 0..<(w * h) where !seen[start] {
                seen[start] = true
                guard page[(y0 + start / w) * Canvas.width + x0 + start % w] != Canvas.clear else { continue }
                var members = [start]
                var (minX, maxX, minY, maxY) = (w, 0, h, 0)
                stack.append(start)
                while let i = stack.popLast() {
                    minX = min(minX, i % w)
                    maxX = max(maxX, i % w)
                    minY = min(minY, i / w)
                    maxY = max(maxY, i / w)
                    Self.around(i, w, h) { j in
                        guard !seen[j] else { return }
                        seen[j] = true
                        if page[(y0 + j / w) * Canvas.width + x0 + j % w] != Canvas.clear {
                            members.append(j)
                            stack.append(j)
                        }
                    }
                }
                drawn.append(contentsOf: members)
                if x0 + minX <= stroke.left + stroke.reach, x0 + maxX >= stroke.right - stroke.reach,
                    y0 + minY <= stroke.top + stroke.reach, y0 + maxY >= stroke.bottom - stroke.reach
                {
                    spanning.append(contentsOf: members)
                }
            }
            for i in spanning.isEmpty ? drawn : spanning {
                let x = x0 + i % w - region.x
                let y = y0 + i / w - region.y
                if x >= 0, x < width, y >= 0, y < height { kept[y * width + x] = true }
            }
        }
    }

    /// The tablet draws text with soft edges in every grey. A connected mark
    /// with none of those greys is not its text, whatever the records say.
    mutating func markPenOnly() {
        var seen = [Bool](repeating: false, count: codes.count)
        var stack = [Int]()
        for start in codes.indices where !seen[start] && codes[start] != Canvas.clear {
            seen[start] = true
            var members = [start]
            var pen = true
            stack.append(start)
            while let i = stack.popLast() {
                if !Canvas.isPen(codes[i]) { pen = false }
                Self.around(i, width, height) { j in
                    if !seen[j], codes[j] != Canvas.clear {
                        seen[j] = true
                        members.append(j)
                        stack.append(j)
                    }
                }
            }
            if pen { for i in members { kept[i] = true } }
        }
    }

    /// Where a stroke touches the tablet's text they are one mark. Each pixel
    /// of it goes to whichever is nearer: a soft text edge or a soft pen edge.
    /// A tie goes to the pen. A mark with no pen edge at all is left whole.
    mutating func dropTabletText() {
        // Soft pen edges vary from pixel to pixel. The straight side of a
        // letter can land on one code ending in F all the way along, and
        // single edge pixels do so by chance. Neither has three such codes
        // within two pixels.
        var penEdge = [Bool](repeating: false, count: codes.count)
        for i in codes.indices where kept[i] && codes[i] & 0x0F == 0x0F {
            let x = i % width
            let y = i / width
            var kinds: UInt16 = 0
            for ny in max(0, y - 2)...min(height - 1, y + 2) {
                for nx in max(0, x - 2)...min(width - 1, x + 2) {
                    let j = ny * width + nx
                    if kept[j], codes[j] & 0x0F == 0x0F { kinds |= 1 << UInt16(codes[j] >> 4) }
                }
            }
            penEdge[i] = kinds.nonzeroBitCount >= 3
        }
        var seen = [Bool](repeating: false, count: codes.count)
        var stack = [Int]()

        // 0 unreached, 1 pen, 2 text.
        var owner = [UInt8](repeating: 0, count: codes.count)
        for start in codes.indices where !seen[start] && kept[start] {
            seen[start] = true
            var members = [start]
            stack.append(start)
            while let i = stack.popLast() {
                Self.around(i, width, height) { j in
                    if !seen[j], kept[j] {
                        seen[j] = true
                        members.append(j)
                        stack.append(j)
                    }
                }
            }
            var queue = members.filter { penEdge[$0] }
            let text = members.filter { !Canvas.isPen(codes[$0]) }
            guard !queue.isEmpty, !text.isEmpty else { continue }
            for i in queue { owner[i] = 1 }
            for i in text { owner[i] = 2 }
            queue.append(contentsOf: text)
            var head = 0
            while head < queue.count {
                let i = queue[head]
                head += 1
                Self.around(i, width, height) { j in
                    if kept[j], owner[j] == 0 {
                        owner[j] = owner[i]
                        queue.append(j)
                    }
                }
            }
            for i in members where owner[i] == 2 { kept[i] = false }
        }
    }
}

extension TypographyIndex {
    // Box ids are path indices, never negative. Builds before 0.7.0 carry
    // these entries along untouched and never look at them.
    private static func inkKey(_ box: Int) -> Int { -1 - box }
    private static let inkLimit = 512 * 1024

    private static func digest(_ region: Region, _ pixels: [UInt8]) -> Data {
        var hash = SHA256()
        hash.update(data: Data(region.tag.utf8))
        for i in 0..<region.height {
            pixels[region.row(i)].withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        return Data(hash.finalize())
    }

    /// The handwriting stored for a block, if the rectangle on the page is
    /// still exactly what InkRelay wrote with it.
    func ink(for box: Int, in region: Region, of pixels: [UInt8]) -> [UInt8]? {
        guard let entry = values[Self.inkKey(box)], entry.count > 33, entry.first == 1,
            entry.dropFirst().prefix(32) == Self.digest(region, pixels),
            let layer = try? Canvas.decode(Data(entry.dropFirst(33)), count: region.width * region.height)
        else { return nil }
        return layer
    }

    /// Call after the block is drawn. Stores nothing when there is no handwriting.
    mutating func keep(_ layer: [UInt8]?, for box: Int, in region: Region, of pixels: [UInt8]) {
        values[Self.inkKey(box)] = nil
        guard let layer, layer.contains(where: { $0 != Canvas.clear }) else { return }
        let packed = Canvas.encode(layer)
        // Without the entry the handwriting is still told from text by its codes.
        guard packed.count <= Self.inkLimit else { return }
        values[Self.inkKey(box)] = Data([1]) + Self.digest(region, pixels) + packed
        // The whole index has a limit of its own. Typography comes first.
        if let size = try? JSONEncoder().encode(values).count, size <= Self.limit { return }
        values[Self.inkKey(box)] = nil
    }
}
