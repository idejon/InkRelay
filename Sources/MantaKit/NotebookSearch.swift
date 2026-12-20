import Foundation

public struct TextMatch: Identifiable, Sendable {
    public var id: String { "\(page)-\(box)" }
    public let page: Int
    public let box: Int
    public let range: NSRange
    public let preview: String
}

extension Notebook {
    /// One result per visible, active text block. Read path records without
    /// allocating a full-page bitmap or indexing retired notebook generations.
    public func findText(_ query: String) async throws -> [TextMatch] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var matches = [TextMatch]()
        for index in 0..<pageCount {
            try Task.checkCancellation()
            guard let meta = try? bytes.fields(at: footer.address("PAGE\(index+1)")),
                meta["ORIENTATION"] == "1000", meta["TOTALPATH"] != "0",
                (try? Page.visibleLayers(in: meta).contains("MAINLAYER")) == true,
                let paths = try? PathTable(bytes.block(meta.address("TOTALPATH"))),
                let boxes = try? Page.activeBoxes(metadata: meta, paths: paths)
            else { continue }
            for box in boxes {
                guard
                    let range = box.text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
                else { continue }
                let before = box.text[..<range.lowerBound].suffix(30)
                let after = box.text[range.lowerBound...].prefix(100)
                let preview = (before + after).replacingOccurrences(of: "\n", with: " ")
                matches.append(
                    TextMatch(page: index, box: box.id, range: NSRange(range, in: box.text), preview: preview)
                )
                if matches.count == 500 { return matches }
            }
        }
        return matches
    }
}
