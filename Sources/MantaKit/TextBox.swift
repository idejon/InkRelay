import CoreGraphics
import CoreText
import Foundation

public struct TextBox: Identifiable, Sendable {
    public let id: Int
    public let region: Region
    public let text: String
    public let size: Double
    private let prefix: Data
    private let suffix: Data
    private let fields: [String]

    // These offsets belong to the N5 20260016 rectangular text path only.
    // A heading has a different envelope and must stay opaque.
    init?(record: Data, index: Int) {
        guard record.count >= 483, (try? record.number(at: 8)) == 100,
            (try? record.number(at: 381)) == 5,
            let payload = try? record.block(479, limit: 65536),
            let string = String(data: payload, encoding: .utf8)
        else { return nil }
        let fields = string.components(separatedBy: ",")
        guard fields.count == 20, fields.last == "" else { return nil }
        func decode(_ n: Int) -> String? {
            Data(base64Encoded: fields[n]).flatMap { String(data: $0, encoding: .utf8) }
        }
        guard let bounds = decode(4), let region = try? Region(tag: bounds),
            let text = decode(12), let size = Double(decode(10) ?? ""), (8...240).contains(size)
        else { return nil }
        self.id = index
        self.region = region
        self.text = text
        self.size = size
        prefix = record.prefix(479)
        suffix = Data(record.dropFirst(483 + payload.count))
        self.fields = fields
    }

    func replacing(_ value: String) -> Data {
        var values = fields
        values[12] = Data(value.utf8).base64EncodedString()
        var record = prefix
        record.add(Data(values.joined(separator: ",").utf8))
        record.append(suffix)
        return record
    }

    /// Experimental new-record path. Both display and digitizer coordinates are
    /// stored, with an inverted axis in the digitizer frame.
    static func make(_ text: String, region r: Region, sequence: Int, paragraphSize: Int? = nil) throws
        -> Data
    {
        guard paragraphSize != nil || (44...180).contains(r.height), r.width >= 64 else {
            throw NoteError.invalid("Use a single line 44–180 pixels tall and at least 64 pixels wide.")
        }
        var header = Data(count: 479)
        func set(_ offset: Int, _ value: Int) {
            var word = Data()
            word.put(value)
            header.replaceSubrange(offset..<(offset + 4), with: word)
        }
        let right = r.x + r.width - 1
        let bottom = r.y + r.height - 1
        let properties = [
            8: 100, 16: 32, 20: 32, 28: 2, 48: 0x3030_3030, 100: r.x, 104: r.y,
            116: right + 228, 120: bottom + 228,
            124: -1, 128: 21632, 132: 16224, 188: 1, 212: 5, 256: 5, 270: 5, 294: 5,
            315: 31, 319: sequence, 339: 1, 343: 1, 355: 1, 359: 1, 377: 1, 381: 5,
            425: 1, 455: 0x3ff0, 466: 1404, 470: 1872, 474: 5_000_000,
        ]
        for (offset, value) in properties { set(offset, value) }
        header.replaceSubrange(136..<151, with: "name is not set".utf8)
        header.replaceSubrange(298..<303, with: repeatElement(UInt8(1), count: 5))
        header.replaceSubrange(429..<449, with: repeatElement(UInt8(255), count: 20))
        header[376] = 1
        let corners = [(r.x, bottom), (right, bottom), (right, r.y), (r.x, r.y), (r.x, bottom)]
        for (i, point) in corners.enumerated() {
            set(216 + i * 8, Int((Double(point.1) * 8.45).rounded()))
            set(220 + i * 8, 16224 - Int((Double(point.0) * 8.45).rounded()))
            set(385 + i * 8, Int(Float(point.0).bitPattern))
            set(389 + i * 8, Int(Float(point.1).bitPattern))
        }
        let token =
            String(Int(Date().timeIntervalSince1970 * 1000)) + String(Int.random(in: 1_000_000...9_999_999))
        let fontSize = paragraphSize ?? Int(Double(r.height) * 0.74)
        let lineHeight = paragraphSize.map { Int(Double($0) * 1.3) } ?? (r.height - 2)
        let values = [
            "0", "0", "0", token, r.tag, r.tag, "none", "none", "none", "0",
            "\(fontSize).000000", "/system/fonts/DroidSansFallbackFull.ttf",
            text, "0,0,0,0.000000,0.000000,1.000000,0,1,0,0,0,0,0,3,0,255,255,0,",
            String(lineHeight), "1", "1", "0", "none", "",
        ]
        header.add(Data(values.map { Data($0.utf8).base64EncodedString() }.joined(separator: ",").utf8))
        header.add(Data("none".utf8))
        header.put(0)
        header.put(3)
        header.put(0)
        header.put(0)
        return header
    }

    /// Render only the reserved rectangle. Avoid falling back to a smaller
    /// font since the tablet can independently lay out the original string.
    func draw(on pixels: inout [UInt8]) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            text.utf8.count <= 2048, text.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            throw NoteError.invalid("Enter one nonempty line of text.")
        }
        let w = region.width
        let h = region.height
        let font = CTFontCreateWithName("ArialMT" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        let inset = max(3, Int(size * 0.23))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard !glyphs.isNull, glyphs.minY.isFinite, glyphs.height.isFinite, glyphs.width.isFinite,
            width <= Double(w - 2 * inset), glyphs.height < Double(h),
            glyphs.minX + Double(inset) >= 0, glyphs.maxX + Double(inset) < Double(w),
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { throw NoteError.invalid("The text does not fit. Shorten the line or use a wider box.") }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 0, alpha: 1)
        let baseline = max(1, Int((Double(h) - glyphs.height) / 2 - glyphs.minY))
        ctx.textPosition = CGPoint(x: inset, y: baseline)
        CTLineDraw(line, ctx)
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw NoteError.verification }
        for y in 0..<h {
            let start = region.row(y).lowerBound
            for x in 0..<w {
                let tone = data[y * w + x]
                pixels[start + x] =
                    tone >= 248 ? Canvas.clear : tone < 8 ? Canvas.ink : min(239, tone / 16 * 16 + 15)
            }
        }
        guard !region.isClear(in: pixels) else {
            throw NoteError.invalid("The line produced no visible ink.")
        }
    }
}
