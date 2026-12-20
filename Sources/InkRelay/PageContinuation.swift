import AppKit
import MantaKit

/// Fill native pages without moving any content on subsequent pages. Publish
/// the result only after every block passes the normal MantaKit edit checks.
@MainActor
enum PageContinuation {
    static func apply(
        _ text: NSAttributedString, to note: Notebook, page: Int, box: Int?, anchor: Region
    ) throws -> (note: Notebook, lastPage: Int) {
        guard text.length <= 32_000 else {
            throw NoteError.invalid("Paste fewer than 32,000 characters at a time.")
        }
        let template = try note.template(on: page)
        var result = note
        var index = page
        var region = anchor
        var remaining = text
        while remaining.length > 0 {
            let (head, tail) = try split(remaining, at: region)
            let block = try MeetingLayout.render(head, at: region)
            result = try result.applying(.meeting(box: index == page ? box : nil, text: block), to: index)
            guard let tail else { break }
            guard index - page < 16 else {
                throw NoteError.invalid("This edit would add more than 16 pages. Paste in smaller sections.")
            }
            index += 1
            result = try result.insertingPage(at: index, template: template)
            guard let start = try result.writingGuide(for: result.page(index)).start else {
                throw NoteError.invalid("There’s no room to continue on this template.")
            }
            region = start
            remaining = tail
        }
        return (result, index)
    }

    /// A nil tail means everything fit. An empty tail means Return put the
    /// insertion point on the next page. Never write an empty text record.
    static func split(_ value: NSAttributedString, at anchor: Region) throws
        -> (NSAttributedString, NSAttributedString?)
    {
        let available = Canvas.height - anchor.y
        let (storage, layout, container) = MeetingLayout.layout(
            value, width: CGFloat(anchor.width) / MeetingLayout.density)
        defer { withExtendedLifetime(storage) {} }
        let limit = CGFloat(available) / MeetingLayout.density - 2 * MeetingLayout.inset
        guard max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY) > limit
        else { return (value, nil) }

        let string = value.string as NSString
        var boundary = value.length
        var after = value.length
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) {
            rect, _, _, glyphs, stop in
            if rect.maxY > limit {
                let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                boundary = string.rangeOfComposedCharacterSequence(at: range.location).location
                after = NSMaxRange(range)
                stop.pointee = true
            }
        }

        // A page break replaces exactly one paragraph separator, including CRLF.
        func prefix(before offset: Int) -> NSAttributedString {
            var end = offset
            if end > 0 {
                let previous = string.rangeOfComposedCharacterSequence(at: end - 1)
                if string.substring(with: previous).first?.isNewline == true { end = previous.location }
            }
            return value.attributedSubstring(from: NSRange(location: 0, length: end))
        }

        // TextKit includes interline spacing in intermediate line fragments
        // but removes it from the last line. Recheck that borderline line as
        // a standalone prefix, particularly when only one row remains.
        if after > boundary,
            after == value.length || string.rangeOfComposedCharacterSequence(at: after).location == after
        {
            let candidate = prefix(before: after)
            if candidate.length < value.length,
                MeetingLayout.height(candidate, width: anchor.width) <= available
            {
                boundary = after
            }
        }
        // Prefer an intact list item or paragraph. A paragraph longer than a
        // whole page must instead break at a visual line boundary.
        if boundary < value.length {
            let paragraph = string.paragraphRange(for: NSRange(location: boundary, length: 0))
            if paragraph.location > 0 { boundary = paragraph.location }
        }
        let head = prefix(before: boundary)
        guard head.length > 0, head.length < value.length else {
            throw NoteError.invalid("Move the text higher or reduce its size to fit the first line.")
        }
        let tail = NSMutableAttributedString(
            attributedString: value.attributedSubstring(
                from: NSRange(location: boundary, length: value.length - boundary)))
        MeetingLayout.indentContinuations(tail)
        return (head, tail)
    }
}
