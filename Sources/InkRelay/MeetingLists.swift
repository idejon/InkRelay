import Foundation

enum ListKind: String, CaseIterable {
    case bullets = "Bullets"
    case numbers = "Numbering"
    case checks = "Checklist"

    var icon: String {
        switch self {
        case .bullets: "list.bullet"
        case .numbers: "list.number"
        case .checks: "checklist"
        }
    }

    func marker(_ number: Int = 1) -> String {
        switch self {
        case .bullets: "• "
        case .numbers: "\(number). "
        case .checks: "☐ "
        }
    }
}

/// Keep the markers in the native string so they survive plain-text edits on the tablet.
struct MeetingLine {
    var indent: String
    var marker: String
    var kind: ListKind?
    var number = 1
    var body: String

    init(_ text: String) {
        indent = String(text.prefix { $0 == " " || $0 == "\t" })
        let stripped = String(text.dropFirst(indent.count))
        marker = ""
        if stripped.hasPrefix("• ") || stripped.hasPrefix("- ") || stripped.hasPrefix("* ") {
            marker = String(stripped.prefix(2))
            kind = .bullets
        } else if stripped.hasPrefix("☐ ") || stripped.hasPrefix("☑ ") {
            marker = String(stripped.prefix(2))
            kind = .checks
        } else {
            let digits = stripped.prefix(while: { $0.isNumber })
            if digits.count <= 7, let value = Int(digits), stripped.dropFirst(digits.count).hasPrefix(". ") {
                marker = String(digits) + ". "
                kind = .numbers
                number = value
            }
        }
        body = String(stripped.dropFirst(marker.count))
    }

    /// The marker for an empty item beside this one. It keeps the writer's own
    /// bullet or number style, and a new checklist item starts unchecked.
    var fresh: String { kind == .checks ? ListKind.checks.marker() : marker }

    var continuation: String? {
        guard let kind else { return nil }
        if body.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
        return "\n" + indent + (kind == .numbers ? kind.marker(number + 1) : fresh)
    }

    /// Four spaces or one tab make a level. A stray space does not nest a line.
    var level: Int { indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } / 4 }
    var isBlank: Bool { kind == nil && body.trimmingCharacters(in: .whitespaces).isEmpty }
}

enum LineChange {
    case list(ListKind)
    case indent, outdent, check
    /// `first` is the number for the first selected line of a numbered list.
    func prefix(for line: MeetingLine, index: Int, remove: Bool, first: Int = 1) -> String {
        switch self {
        case .list(let kind):
            return line.indent + (remove ? "" : kind.marker(first + index))
        case .indent:
            return String(line.indent.prefix(28)) + "    " + line.marker
        case .outdent:
            return String(line.indent.dropLast(line.indent.hasSuffix("\t") ? 1 : min(4, line.indent.count)))
                + line.marker
        case .check:
            return line.indent + (line.marker == "☐ " ? "☑ " : "☐ ")
        }
    }
}

/// Keep a counting list counting when a line joins or leaves it. Markers are
/// literal text, so the editor only follows a sequence that was already there.
/// A list the writer numbered out of order stays exactly as typed.
enum ListNumbering {
    struct Fix: Equatable {
        let range: NSRange
        let digits: String
    }

    private struct Paragraph {
        let range: NSRange
        let line: MeetingLine
        var numbered: Bool { line.kind == .numbers }
    }

    private static func isSeparator(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x85 || unit == 0x2029
    }

    private static func hasSeparator(_ text: NSString) -> Bool {
        (0..<text.length).contains { isSeparator(text.character(at: $0)) }
    }

    /// AppKit can pass NSNotFound. Adding to it would overflow.
    private static func valid(_ range: NSRange, in text: NSString) -> Bool {
        range.location >= 0 && range.length >= 0 && range.location <= text.length
            && range.length <= text.length - range.location
    }

    /// Drop only the terminator. A line separator at the start is part of the
    /// paragraph, so the marker offsets below stay true to the text.
    private static func line(_ text: NSString, _ range: NSRange) -> MeetingLine {
        var length = range.length
        while length > 0, isSeparator(text.character(at: range.location + length - 1)) { length -= 1 }
        return MeetingLine(text.substring(with: NSRange(location: range.location, length: length)))
    }

    /// Every paragraph with its terminator. A final separator leaves an empty last line.
    private static func paragraphs(_ text: NSString) -> [Paragraph] {
        var result = [Paragraph]()
        var cursor = 0
        while cursor < text.length {
            let range = text.paragraphRange(for: NSRange(location: cursor, length: 0))
            result.append(Paragraph(range: range, line: line(text, range)))
            cursor = NSMaxRange(range)
        }
        if text.length == 0 || isSeparator(text.character(at: text.length - 1)) {
            result.append(Paragraph(range: NSRange(location: text.length, length: 0), line: MeetingLine("")))
        }
        return result
    }

    private static func index(_ lines: [Paragraph], at location: Int) -> Int {
        lines.lastIndex { $0.range.location <= location } ?? 0
    }

    /// Numbered lines at one level. Nested lines belong to the item above them.
    /// A blank line, other text at this level or a shallower line ends the list.
    private static func run(_ lines: [Paragraph], around index: Int) -> [Int] {
        let level = lines[index].line.level
        func sibling(_ candidate: Int) -> Bool? {
            let line = lines[candidate].line
            if line.isBlank { return false }
            if line.level > level { return nil }
            return lines[candidate].numbered && line.level == level
        }
        var members = [index]
        var cursor = index - 1
        while cursor >= 0, sibling(cursor) != false {
            if sibling(cursor) == true { members.insert(cursor, at: 0) }
            cursor -= 1
        }
        cursor = index + 1
        while cursor < lines.count, sibling(cursor) != false {
            if sibling(cursor) == true { members.append(cursor) }
            cursor += 1
        }
        return members
    }

    /// The cheap test before copying the text: a changed paragraph break, an
    /// edit inside the indent and marker of a numbered line, or one where a
    /// marker would go on the line directly above a numbered line.
    static func mayRenumber(_ text: NSString, replacing range: NSRange, with replacement: String) -> Bool {
        guard valid(range, in: text) else { return false }
        if hasSeparator(replacement as NSString) || hasSeparator(text.substring(with: range) as NSString) {
            return true
        }
        let paragraph = text.paragraphRange(for: NSRange(location: range.location, length: 0))
        let item = line(text, paragraph)
        let column = range.location - paragraph.location - item.indent.utf16.count
        if item.kind == .numbers { return column < item.marker.utf16.count }
        // Seven digits and a period come before the space that completes a marker.
        let next = NSMaxRange(paragraph)
        return column <= 8 && next < text.length
            && line(text, text.paragraphRange(for: NSRange(location: next, length: 0))).kind == .numbers
    }

    /// The number that continues the list above `location`, or 1 for a new list.
    static func nextNumber(in text: NSString, before location: Int, indent: String) -> Int {
        let level = MeetingLine(indent).level
        var cursor = min(location, text.length)
        while cursor > 0 {
            let range = text.paragraphRange(for: NSRange(location: cursor - 1, length: 0))
            let item = line(text, range)
            if item.isBlank { break }
            if item.level == level {
                return item.kind == .numbers && item.number < 9_999_999 ? item.number + 1 : 1
            }
            if item.level < level { break }
            cursor = range.location
        }
        return 1
    }

    /// Replacement digits, in the coordinates of the edited text, for the items
    /// that follow the change. Lines the edit itself wrote are never rewritten.
    static func fixes(before: NSString, replacing range: NSRange, with replacement: String) -> [Fix] {
        guard valid(range, in: before) else { return [] }
        let inserted = replacement as NSString
        let old = paragraphs(before)
        let new = paragraphs(before.replacingCharacters(in: range, with: replacement) as NSString)
        let start = index(old, at: range.location)
        let end = NSMaxRange(range)

        // The first paragraph the edit left whole. A paragraph that starts at the
        // end of the change is untouched only if it still starts a line.
        let breaksBefore =
            inserted.length > 0
            ? isSeparator(inserted.character(at: inserted.length - 1))
            : range.location == 0 || isSeparator(before.character(at: range.location - 1))
        var first = index(old, at: end)
        if !(old[first].range.location == end && breaksBefore) { first += 1 }
        guard first < old.count else { return [] }

        let structural = hasSeparator(inserted) || hasSeparator(before.substring(with: range) as NSString)
        let inside = old[start].numbered
        let members: [Int]
        if inside {
            // Retyping a number is the writer's decision. Follow only a line that
            // left the list by losing its marker or changing level.
            if !structural {
                let now = new[index(new, at: range.location)]
                if now.numbered, now.line.level == old[start].line.level { return [] }
            }
            members = run(old, around: start)
        } else {
            guard old[first].numbered else { return [] }
            if !structural {
                // Typing a marker makes the line an item. It pushes the items
                // below only when it takes the number of the next one. That is
                // how a marker returns after a slip of the Delete key.
                let now = new[index(new, at: range.location)]
                guard now.numbered, now.line.level == old[first].line.level,
                    now.line.number == old[first].line.number
                else { return [] }
            }
            members = run(old, around: first)
        }
        let tail = members.filter { $0 >= first }
        let numbers = members.map { old[$0].line.number }
        guard !tail.isEmpty,
            zip(numbers, numbers.dropFirst()).allSatisfy({ $1 == $0 + 1 }),
            !members.contains(where: { old[$0].line.marker.hasPrefix("0") && old[$0].line.marker.count > 3 })
        else { return [] }

        let level = old[members[0]].line.level
        let delta = inserted.length - range.length
        guard let target = new.firstIndex(where: { $0.range.location == old[tail[0]].range.location + delta })
        else { return [] }
        let edited = index(new, at: range.location)

        // Find the item the tail now follows. An edit inside the list looks past
        // the lines it wrote, so removing a marker still closes the gap. An edit
        // outside the list only counts what it wrote itself. Typing above a list,
        // or deleting the line between two lists, never joins them.
        var previous: Int?
        var cursor = target - 1
        while cursor >= 0 {
            let line = new[cursor].line
            let written = cursor >= edited
            if !inside, !written { break }
            if new[cursor].numbered, line.level == level {
                previous = line.number
                break
            }
            if written {
                if !inside { break }
            } else if line.isBlank || line.level <= level {
                break
            }
            cursor -= 1
        }

        let begin = previous.map { $0 + 1 } ?? (inside ? numbers[0] : old[tail[0]].line.number)
        var result = [Fix]()
        for (offset, member) in tail.enumerated() {
            let line = old[member].line
            let wanted = begin + offset
            guard (0...9_999_999).contains(wanted) else { return [] }
            if wanted == line.number { continue }
            result.append(
                Fix(
                    range: NSRange(
                        location: old[member].range.location + delta + line.indent.utf16.count,
                        length: line.marker.utf16.count - 2),
                    digits: String(wanted)))
        }
        return result
    }
}
