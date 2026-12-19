import AppKit
import MantaKit

/// Only persist the supported typography. Never unarchive arbitrary AppKit
/// objects, attachments or links from an external notebook.
struct TypeRun: Codable, Equatable {
    private static let ruleKey = NSAttributedString.Key("InkRelayRuleSpacing")
    let start, length: Int
    var family: String
    var size: Double
    var bold, italic, underline, strike: Bool
    var gray: CGFloat
    var alignment: Int
    var lineHeight: CGFloat?
    static let families = ["Helvetica Neue", "Arial", "Avenir Next", "Georgia", "Menlo", "Times New Roman"]

    @MainActor
    init(_ attributes: [NSAttributedString.Key: Any], range: NSRange = NSRange()) {
        start = range.location
        length = range.length
        let font = attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: 14)
        family = font.familyName ?? Self.families[0]
        size = font.pointSize
        let traits = NSFontManager.shared.traits(of: font)
        bold = traits.contains(.boldFontMask)
        italic = traits.contains(.italicFontMask)
        underline =
            (attributes[.underlineStyle] as? NSNumber)?.intValue != 0 && attributes[.underlineStyle] != nil
        strike =
            (attributes[.strikethroughStyle] as? NSNumber)?.intValue != 0
            && attributes[.strikethroughStyle] != nil
        gray = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.deviceGray)?.whiteComponent ?? 0
        lineHeight = (attributes[Self.ruleKey] as? NSNumber).map { CGFloat($0.doubleValue) }
        alignment = (attributes[.paragraphStyle] as? NSParagraphStyle)?.alignment.rawValue ?? 0
    }

    @MainActor var attributes: [NSAttributedString.Key: Any] {
        let pt = min(48, max(8, size))
        let face = Self.families.contains(family) ? family : Self.families[0]
        let manager = NSFontManager.shared
        var font = NSFont(name: face, size: pt) ?? NSFont.systemFont(ofSize: pt)
        if bold { font = manager.convert(font, toHaveTrait: .boldFontMask) }
        if italic { font = manager.convert(font, toHaveTrait: .italicFontMask) }
        let style = NSMutableParagraphStyle()
        style.alignment =
            [0, 1, 2].contains(alignment) ? NSTextAlignment(rawValue: alignment) ?? .left : .left
        if let lineHeight, (19...45).contains(lineHeight) {
            // Keep normal headings and body text on the same rule grid.
            // Larger type can occupy additional rows without clipping.
            let rows = ceil(pt / lineHeight)
            style.minimumLineHeight = lineHeight * rows
            style.maximumLineHeight = lineHeight * rows
        } else {
            style.lineSpacing = 1.5
        }
        var result: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: NSColor(white: min(0.7, max(0, gray)), alpha: 1),
            .underlineStyle: underline ? 1 : 0, .strikethroughStyle: strike ? 1 : 0, .paragraphStyle: style,
        ]
        if let lineHeight, (19...45).contains(lineHeight) {
            result[Self.ruleKey] = NSNumber(value: Double(lineHeight))
        }
        return result
    }

    @MainActor static func body(size: Double = 14) -> TypeRun {
        TypeRun([.font: NSFont(name: "Helvetica Neue", size: size) ?? .systemFont(ofSize: size)])
    }

    @MainActor static func restore(_ text: String, size: Double, style: Data?) -> NSAttributedString {
        let value = NSMutableAttributedString(string: text, attributes: body(size: size).attributes)
        defer { MeetingLayout.indentContinuations(value) }
        guard let style, style.count <= 256 * 1024,
            let runs = try? JSONDecoder().decode([Self].self, from: style)
        else { return value }
        var cursor = 0
        for run in runs {
            guard run.start == cursor, run.length > 0, run.length <= value.length - cursor,
                run.size.isFinite, run.gray.isFinite
            else { return value }
            cursor += run.length
        }
        guard cursor == value.length else { return value }
        for run in runs {
            value.setAttributes(run.attributes, range: NSRange(location: run.start, length: run.length))
        }
        return value
    }

    @MainActor static func encode(_ value: NSAttributedString) throws -> Data {
        var runs = [Self]()
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attrs, range, _ in
            runs.append(Self(attrs, range: range))
        }
        return try JSONEncoder().encode(runs)
    }
}

@MainActor
enum MeetingLayout {
    static let density: CGFloat = 4
    static let inset: CGFloat = 2
    /// Align wrapped lines with the first word, even when a list is nested.
    static func indentContinuations(_ text: NSMutableAttributedString) {
        let string = text.string as NSString
        let full = NSRange(location: 0, length: string.length)
        text.beginEditing()
        defer { text.endEditing() }
        var start = 0
        while start < full.length {
            let range = string.paragraphRange(for: NSRange(location: start, length: 0))
            defer { start = NSMaxRange(range) }
            let line = MeetingLine(string.substring(with: range))
            let prefix = line.indent + line.marker
            let style =
                text.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
                ?? .default
            let width =
                prefix.isEmpty
                ? 0
                : text.attributedSubstring(from: NSRange(location: start, length: prefix.utf16.count)).size()
                    .width
            guard style.headIndent != width else { continue }
            let paragraph = style.mutableCopy() as! NSMutableParagraphStyle
            paragraph.headIndent = width
            text.addAttribute(.paragraphStyle, value: paragraph, range: range)
        }
    }

    static func layout(_ value: NSAttributedString, width: CGFloat) -> (
        NSTextStorage, NSLayoutManager, NSTextContainer
    ) {
        let storage = NSTextStorage(attributedString: value)
        let layout = NSLayoutManager()
        // Font leading would add a fraction of a point to every ruled row.
        if value.length > 0,
            let style = value.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
            style.minimumLineHeight > 0
        {
            layout.usesFontLeading = false
        }
        let container = NSTextContainer(size: NSSize(width: max(1, width - 2 * inset), height: 100_000))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        return (storage, layout, container)
    }

    static func height(_ value: NSAttributedString, width: Int) -> Int {
        let (storage, manager, container) = layout(value, width: CGFloat(width) / density)
        return withExtendedLifetime(storage) {
            let bottom = max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)
            return max(52, Int(ceil((bottom + 2 * inset) * density)))
        }
    }

    static func render(_ value: NSAttributedString, at anchor: Region) throws -> MeetingText {
        guard value.length > 0, value.length <= 32000 else {
            throw NoteError.invalid("Use a shorter block of text.")
        }
        let height = height(value, width: anchor.width)
        guard height <= Canvas.height - anchor.y else {
            throw NoteError.invalid(
                "The text extends below the page. Cut the last lines and paste them on a new page, or reduce the font size."
            )
        }
        let rect = try Region(anchor.x, anchor.y, anchor.width, height)
        let (storage, manager, container) = layout(value, width: CGFloat(rect.width) / density)
        guard
            let context = CGContext(
                data: nil, width: rect.width, height: height, bitsPerComponent: 8, bytesPerRow: rect.width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { throw NoteError.verification }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: rect.width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: density, y: -density)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        withExtendedLifetime(storage) {
            manager.drawGlyphs(
                forGlyphRange: manager.glyphRange(for: container), at: NSPoint(x: inset, y: inset))
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let buffer = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw NoteError.verification
        }
        return try MeetingText(
            region: rect, string: value.string,
            fontSize: Int(TypeRun(value.attributes(at: 0, effectiveRange: nil)).size * density),
            tones: Array(UnsafeBufferPointer(start: buffer, count: rect.width * height)),
            typography: TypeRun.encode(value))
    }
}
