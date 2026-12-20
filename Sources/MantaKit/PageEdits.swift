import Foundation

extension Notebook {
    public func addingPage(template: PaperTemplate = .white) throws -> Notebook {
        try insertingPage(at: pageCount, template: template)
    }

    public func insertingPage(at index: Int, template: PaperTemplate = .white) throws -> Notebook {
        guard (0...pageCount).contains(index), pageCount < 5000 else {
            throw NoteError.invalid("Choose an insertion point in a notebook with fewer than 5,000 pages.")
        }
        return try changingPages(at: index, inserting: template)
    }

    public func deletingPage(at index: Int) throws -> Notebook {
        guard (0..<pageCount).contains(index), pageCount > 1 else {
            throw NoteError.invalid("A notebook must keep at least one page.")
        }
        return try changingPages(at: index, inserting: nil)
    }

    /// Page references and the first four digits of index entries are one-based.
    /// See snformat/edit_ops.py in troussos/supernote-editor (credited in NOTICE).
    private func changingPages(at index: Int, inserting template: PaperTemplate?) throws -> Notebook {
        let inserting = template != nil
        var data = bytes
        var directory = footer
        let pivot = index + 1
        let count = pageCount + (inserting ? 1 : -1)
        func remap(_ n: Int) -> Int? {
            if n < pivot { return n }
            if inserting { return n + 1 }
            return n == pivot ? nil : n - 1
        }

        var references = [String](repeating: "", count: pageCount)
        // Reuse the existing page blocks and all their layer and path addresses.
        // DIRTY is opaque metadata. Some files omit it or use a non-counter value.
        try directory.rewrite { key, value in
            if key.hasPrefix("PAGE"), let n = Int(key.dropFirst(4)) {
                guard (1...pageCount).contains(n), let offset = Int(value), offset > 0, offset < bytes.count
                else { throw NoteError.invalid("Invalid page reference.") }
                references[n - 1] = value
                return nil
            }
            guard let prefix = ["TITLE_", "KEYWORD_", "LINKO_", "LINKI_"].first(where: { key.hasPrefix($0) })
            else { return (key, value) }
            let suffix = key.dropFirst(prefix.count)
            guard suffix.count >= 4, let old = Int(suffix.prefix(4)), (1...pageCount).contains(old)
            else { return (key, value) }
            guard let next = remap(old) else { return nil }
            guard next != old else { return (key, value) }
            let newKey = prefix + String(format: "%04d", next) + suffix.dropFirst(4)
            if prefix == "KEYWORD_", let offset = Int(value), offset > 0 {
                var fields = try bytes.fields(at: offset)
                // Preserve zero sentinels on devices that rely on the footer alone.
                if Int(fields["KEYWORDPAGE"]) == old {
                    fields["KEYWORDPAGE"] = String(next)
                    return (newKey, String(data.add(fields.bytes)))
                }
            }
            return (newKey, value)
        }
        if let template {
            let page = try Self.blankPage(in: &data, directory: &directory, template: template)
            references.insert(String(page), at: index)
        } else {
            references.remove(at: index)
        }
        directory.appendPageReferences(references)

        if let last = Int(header["FINALOPERATION_PAGE"]), (1...pageCount).contains(last) {
            let next = remap(last) ?? min(pivot, count)
            if next != last {
                var updated = header
                updated["FINALOPERATION_PAGE"] = String(next)
                directory["FILE_FEATURE"] = String(data.add(updated.bytes))
            }
        }

        if isMeeting { data.add(Self.meetingMarker) }
        data.finish(directory)
        let result = try revision(data)
        guard result.pageCount == count, result.footer.bytes == directory.bytes,
            result.header["FILE_ID"] == header["FILE_ID"]
        else { throw NoteError.verification }
        if let template {
            _ = try result.page(index)
            guard try result.template(on: index) == template else { throw NoteError.verification }
        }
        return result
    }
}
