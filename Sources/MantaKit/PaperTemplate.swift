import Foundation

/// Only the style name and its compressed background can leave a donor notebook.
/// Initializers stay private to this file so arbitrary bitmaps can't be installed.
public struct PaperTemplate: Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String { Self.title(for: id) }
    fileprivate let bitmap: Data

    // Native N5 white consists of 300 transparent runs of 16,384 pixels.
    public static let white = PaperTemplate(
        id: "style_white_a5x2",
        bitmap: Data((0..<(Canvas.count / 16384)).flatMap { _ in [Canvas.clear, UInt8.max] }))
    private static let legacyWhite = "style_white"

    static func title(for style: String) -> String {
        guard supports(style) else { return style.hasPrefix("user_") ? "Custom Template" : "Page Template" }
        let name = style.replacingOccurrences(of: "style_", with: "")
            .replacingOccurrences(of: "_a5x2", with: "").replacingOccurrences(of: "_", with: " ").capitalized
        return name.replacingOccurrences(
            of: #"(?<=\d)mm\b"#, with: " mm", options: [.regularExpression, .caseInsensitive])
    }

    fileprivate static func supports(_ name: String) -> Bool {
        name == legacyWhite
            || (name.utf8.count <= 96
                && name.range(
                    of: #"\Astyle_[a-z0-9][a-z0-9_]*_a5x2\z"#, options: .regularExpression) != nil)
    }

    fileprivate static func read(_ style: String, from data: Data, at offset: Int) throws -> Self {
        let bitmap = try data.block(offset, limit: Canvas.count * 2)
        let isWhite = style == white.id || style == legacyWhite
        let pixels = try Canvas.decode(bitmap, blank: isWhite && bitmap.count == 0x140E)
        if isWhite {
            guard pixels.allSatisfy({ $0 == Canvas.clear }) else { throw NoteError.verification }
            return .white
        }
        return Self(id: style, bitmap: bitmap)
    }

    /// Never redefine a shared STYLE entry, even if a donor uses the same name.
    func resolve(in data: inout Data, directory: inout Fields) throws -> (String, Int) {
        let keys = directory.keys
        let style =
            id == Self.white.id && !keys.contains("STYLE_\(id)") && keys.contains("STYLE_\(Self.legacyWhite)")
            ? Self.legacyWhite : id
        let key = "STYLE_\(style)"
        if keys.contains(key) {
            let address = try directory.address(key)
            guard try Self.read(style, from: data, at: address) == self else {
                throw NoteError.unsupported(
                    "This notebook uses a different version of \(title). Choose the template on your Manta.")
            }
            return (style, address)
        }
        let address = data.add(bitmap)
        directory[key] = String(address)
        return (style, address)
    }
}

extension Notebook {
    private func background(for meta: Fields) throws -> Fields {
        let style = meta["PAGESTYLE"]
        let unsupported = NoteError.unsupported(
            "Change this background on your Manta. InkRelay supports visible built-in portrait templates.")
        guard PaperTemplate.supports(style), meta["PAGESTYLEMD5"] == "0", meta["ORIENTATION"] == "1000",
            ["PAGESTYLE", "PAGESTYLEMD5", "LAYERINFO", "LAYERSEQ", "ORIENTATION"].allSatisfy({ key in
                meta.keys.filter { $0 == key }.count == 1
            }),
            try Page.visibleLayers(in: meta).last == "BGLAYER"
        else { throw unsupported }
        let layer = try bytes.fields(at: meta.address("BGLAYER"))
        let keys = Set(layer.keys)
        guard keys.count == layer.keys.count,
            keys.isSubset(of: [
                "LAYERTYPE", "LAYERPROTOCOL", "LAYERNAME", "LAYERPATH", "LAYERBITMAP", "LAYERVECTORGRAPH",
                "LAYERRECOGN",
            ]),
            layer["LAYERTYPE"] == "NOTE", layer["LAYERNAME"] == "BGLAYER",
            layer["LAYERPROTOCOL"] == "RATTA_RLE", layer["LAYERPATH"] == "0",
            !keys.contains("LAYERVECTORGRAPH") || layer["LAYERVECTORGRAPH"] == "0",
            layer["LAYERRECOGN"] == "0",
            try layer.address("LAYERBITMAP") == footer.address("STYLE_\(style)")
        else { throw unsupported }
        // A foreground reference masquerading as a template could import private ink.
        let bitmap = try layer.address("LAYERBITMAP")
        for key in ["MAINLAYER", "LAYER1", "LAYER2", "LAYER3"] where meta[key] != "0" && !meta[key].isEmpty {
            let foreground = try bytes.fields(at: meta.address(key))
            guard Int(foreground["LAYERBITMAP"]) != bitmap else { throw unsupported }
        }
        return layer
    }

    /// Check references without decoding a page's handwriting or text.
    public func templateID(on index: Int) throws -> String {
        let meta = try pageFields(index)
        _ = try background(for: meta)
        return meta["PAGESTYLE"] == "style_white" ? PaperTemplate.white.id : meta["PAGESTYLE"]
    }

    private func pageFields(_ index: Int) throws -> Fields {
        guard (0..<pageCount).contains(index) else { throw NoteError.invalid("Missing page.") }
        return try bytes.fields(at: footer.address("PAGE\(index + 1)"))
    }

    public func template(on index: Int) throws -> PaperTemplate {
        let meta = try pageFields(index)
        return try paper(for: meta, layer: background(for: meta))
    }

    private func paper(for meta: Fields, layer: Fields) throws -> PaperTemplate {
        try PaperTemplate.read(meta["PAGESTYLE"], from: bytes, at: layer.address("LAYERBITMAP"))
    }

    /// Only borrow backgrounds actually used by live pages. Ignore obsolete blocks.
    public func embeddedTemplates() -> [PaperTemplate] {
        var pending = Set(
            footer.keys.filter { $0.hasPrefix("STYLE_style_") }.map { String($0.dropFirst(6)) }
                .filter(PaperTemplate.supports))
        var found = [PaperTemplate]()
        // Scan the validated page directory once, even if a style has no live pages.
        for address in footer.pageOffsets {
            if pending.isEmpty { break }
            guard let meta = try? bytes.fields(at: address), pending.contains(meta["PAGESTYLE"]),
                let layer = try? background(for: meta)
            else { continue }
            let style = meta["PAGESTYLE"]
            pending.remove(style)
            if let paper = try? paper(for: meta, layer: layer),
                !found.contains(where: { $0.id == paper.id })
            {
                found.append(paper)
            }
        }
        return found
    }

    public func changingTemplate(on index: Int, to template: PaperTemplate) throws -> Notebook {
        let old = try page(index)
        var meta = old.metadata
        var layer = try background(for: meta)
        if try paper(for: meta, layer: layer) == template { return self }
        var data = bytes
        var directory = footer
        let (style, address) = try template.resolve(in: &data, directory: &directory)
        layer["LAYERBITMAP"] = String(address)
        meta["BGLAYER"] = String(data.add(layer.bytes))
        meta["PAGESTYLE"] = style
        directory["PAGE\(index + 1)"] = String(data.add(meta.bytes))
        if isMeeting { data.add(Self.meetingMarker) }
        data.finish(directory)
        let result = try revision(data)
        let check = try result.page(index)
        guard check.metadata.bytes == meta.bytes, check.main == old.main,
            check.paths.records == old.paths.records, check.typography.values == old.typography.values,
            result.footer.bytes == directory.bytes, try result.template(on: index) == template
        else { throw NoteError.verification }
        return result
    }
}
