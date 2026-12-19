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

    var continuation: String? {
        guard let kind else { return nil }
        if body.trimmingCharacters(in: .whitespaces).isEmpty { return "" }
        return "\n" + indent + kind.marker(number + 1)
    }
}

enum LineChange {
    case list(ListKind)
    case indent, outdent, check
    func prefix(for line: MeetingLine, index: Int, remove: Bool) -> String {
        switch self {
        case .list(let kind):
            return line.indent + (remove ? "" : kind.marker(index + 1))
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
