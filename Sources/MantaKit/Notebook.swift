import CoreGraphics
import Foundation

public enum Edit: Sendable {
    case replace(box: Int, text: String)
    case insert(Region, String)
    case meeting(box: Int?, text: MeetingText)
    case removeMeeting(box: Int)
    case erase(Region)
    case transfer(Region, x: Int, y: Int, copy: Bool)

    public var flattensInk: Bool {
        switch self {
        case .erase, .transfer: true
        default: false
        }
    }

}

public struct Page: Sendable {
    public let title: String
    public let boxes: [TextBox]
    let metadata: Fields
    let layer: Fields
    let main: [UInt8]
    let paths: PathTable
    let typography: TypographyIndex
    public func styles(for box: Int) -> Data? { typography.values[box] }
    let index: Int

    init(_ data: Data, metadata: Fields, index: Int) throws {
        self.metadata = metadata
        self.index = index
        title = PaperTemplate.title(for: metadata["PAGESTYLE"])
        guard metadata["ORIENTATION"] == "1000" else {
            throw NoteError.unsupported("Only portrait pages are supported.")
        }
        layer = try data.fields(at: metadata.address("MAINLAYER"))
        main = try Self.pixels(data, layer, blank: false)
        typography = TypographyIndex(data, before: Int(metadata["TOTALPATH"]) ?? 0)
        if metadata["TOTALPATH"] == "0" {
            paths = PathTable()
        } else {
            paths = try PathTable(data.block(metadata.address("TOTALPATH")))
        }

        boxes = try Self.activeBoxes(metadata: metadata, paths: paths)
    }

    static func activeBoxes(metadata: Fields, paths: PathTable) throws -> [TextBox] {
        // Deleted and moved records can remain in the live path table.
        // DISABLE is the set of reserved rectangles, not a path index.
        let reserved = metadata["DISABLE"]
        let regions =
            reserved == "none" ? [] : try reserved.split(separator: "|").map { try Region(tag: String($0)) }
        var latest = [Region: TextBox]()
        for (i, record) in paths.records.enumerated() {
            if let box = TextBox(record: record, index: i) { latest[box.region] = box }
        }
        let active = regions.compactMap { latest[$0] }
        guard active.count == regions.count, Set(regions).count == regions.count,
            active.isEmpty
                ? metadata["PAGETEXTBOX"] == "0"
                : metadata["PAGETEXTBOX"] == "1" || metadata["PAGETEXTBOX"] == String(active.count)
        else { throw NoteError.unsupported("Unrecognized text layout. No changes were made.") }
        return active
    }

    static func pixels(_ bytes: Data, _ layer: Fields, blank: Bool) throws -> [UInt8] {
        guard layer["LAYERPROTOCOL"] == "RATTA_RLE" else {
            throw NoteError.unsupported("Unsupported layer format.")
        }
        let bitmap = try bytes.block(layer.address("LAYERBITMAP"), limit: Canvas.count * 2)
        return try Canvas.decode(bitmap, blank: blank && bitmap.count == 0x140E)
    }

    struct LayerInfo: Decodable {
        var layerId: Int
        var isVisible: Bool
        var isDeleted: Bool
    }

    func visibleLayers() throws -> [String] { try Self.visibleLayers(in: metadata) }

    static func visibleLayers(in metadata: Fields) throws -> [String] {
        let info = metadata["LAYERINFO"]
        let json = Data(base64Encoded: info) ?? Data(info.replacingOccurrences(of: "#", with: ":").utf8)
        let layers = try JSONDecoder().decode([LayerInfo].self, from: json)
        let names = [-1: "BGLAYER", 0: "MAINLAYER", 1: "LAYER1", 2: "LAYER2", 3: "LAYER3"]
        let visible = Set(layers.filter { $0.isVisible && !$0.isDeleted }.compactMap { names[$0.layerId] })
        let order = metadata["LAYERSEQ"].split(separator: ",").map(String.init)
        guard order.count <= 5, Set(order).count == order.count, order.contains("MAINLAYER"),
            order.allSatisfy(names.values.contains)
        else { throw NoteError.invalid("Invalid layer order.") }
        return order.filter(visible.contains)
    }

    /// A move may overlap its own source. Preview and commit use the same
    /// reserved rectangles and main-layer pixels, excluding just that source.
    /// A block that stays where it is may grow over handwriting, which is
    /// kept under the text. Otherwise marks left behind when a block shrank
    /// would stop it from growing again. A new or moved block needs blank paper.
    public func validatePlacement(_ target: Region, replacing id: Int?) throws {
        var old: TextBox?
        if let id {
            old = boxes.first(where: { $0.id == id })
            guard let old,
                !boxes.contains(where: { $0.id != id && $0.region.rect.intersects(old.region.rect) }),
                !old.region.isClear(in: main)
            else { throw NoteError.invalid("This text box cannot be safely replaced.") }
        }
        guard !boxes.contains(where: { $0.id != id && $0.region.rect.intersects(target.rect) }) else {
            throw NoteError.textOverlap
        }
        if let old, old.region.x == target.x, old.region.y == target.y, old.region.width == target.width {
            return
        }
        var pixels = main
        old?.region.clear(&pixels)
        guard target.isClear(in: pixels) else { throw NoteError.textOverlap }
    }

    func edited(_ edit: Edit) throws -> (
        pixels: [UInt8], paths: PathTable, metadata: Fields, styles: TypographyIndex
    ) {
        guard try visibleLayers().contains("MAINLAYER"), metadata["IDTABLE"] == "0",
            metadata["RECOGNTYPE"] == "0", layer["LAYERVECTORGRAPH"] == "0",
            layer["LAYERPATH"] == "0", layer["LAYERRECOGN"] == "0"
        else {
            throw NoteError.unsupported("This page has hidden ink or unsupported recognition or vector data.")
        }
        var updated = metadata
        var ink = main
        var table = paths
        var styles = typography
        if edit.flattensInk {
            guard boxes.isEmpty else {
                throw NoteError.unsupported(
                    "Ink edits are disabled on pages with native text boxes to protect their editability.")
            }
            table = PathTable()
            styles.values.removeAll()
        }
        switch edit {
        case .replace(let id, let text):
            guard let box = boxes.first(where: { $0.id == id }),
                !boxes.contains(where: { $0.id != id && $0.region.rect.intersects(box.region.rect) }),
                !box.region.isClear(in: ink),
                box.text.rangeOfCharacter(from: .newlines) == nil,
                Double(box.region.height) <= 1.8 * box.size
            else {
                throw NoteError.unsupported("Select a non-overlapping, single-line box on the main layer.")
            }
            let record = box.replacing(text)
            guard let replacement = TextBox(record: record, index: id), replacement.text == text else {
                throw NoteError.verification
            }
            let kept = handwriting(in: box)
            box.region.put(kept, into: &ink)
            try replacement.draw(on: &ink)
            table.records[id] = record
            styles.values[id] = nil
            styles.keep(kept, for: id, in: box.region, of: ink)
        case .insert(let region, let text):
            guard region.isClear(in: ink), !boxes.contains(where: { $0.region.rect.intersects(region.rect) })
            else {
                throw NoteError.invalid("Choose a blank area of the main layer.")
            }
            let record = try TextBox.make(text, region: region, sequence: table.records.count + 1)
            guard let box = TextBox(record: record, index: table.records.count) else {
                throw NoteError.verification
            }
            try box.draw(on: &ink)
            table.records.append(record)
            updated["DISABLE"] = (boxes.map(\.region) + [region]).map { $0.tag + "|" }.joined()
            updated["PAGETEXTBOX"] = "1"
        case .meeting(let oldID, let block):
            let id = oldID ?? table.records.count
            let region = block.region
            try validatePlacement(region, replacing: oldID)
            // Only the old text goes. Handwriting inside the old rectangle
            // stays where it was drawn, and the new text is drawn over it.
            if let old = boxes.first(where: { $0.id == oldID }) {
                old.region.put(handwriting(in: old), into: &ink)
            }
            let kept = region.cut(from: ink)
            let record = try TextBox.make(
                block.string, region: region, sequence: id + 1, paragraphSize: block.fontSize)
            guard let check = TextBox(record: record, index: id), check.text == block.string,
                check.region == region
            else { throw NoteError.verification }
            if oldID != nil { table.records[id] = record } else { table.records.append(record) }
            block.paint(&ink)
            styles.values[id] = block.typography
            styles.keep(kept, for: id, in: region, of: ink)
            updated["DISABLE"] = (boxes.filter { $0.id != oldID }.map(\.region) + [region]).map {
                $0.tag + "|"
            }.joined()
            updated["PAGETEXTBOX"] = "1"
        case .removeMeeting(let id):
            guard let old = boxes.first(where: { $0.id == id }), styles.values[id] != nil,
                !boxes.contains(where: { $0.id != id && $0.region.rect.intersects(old.region.rect) })
            else {
                throw NoteError.unsupported(
                    "Only InkRelay text blocks can be removed. Enter replacement text or cancel this edit.")
            }
            old.region.put(handwriting(in: old), into: &ink)
            // Retire the rectangle without shifting indices in the path table.
            styles.values[id] = nil
            styles.keep(nil, for: id, in: old.region, of: ink)
            let active = boxes.filter { $0.id != id }
            updated["DISABLE"] = active.isEmpty ? "none" : active.map { $0.region.tag + "|" }.joined()
            updated["PAGETEXTBOX"] = active.isEmpty ? "0" : "1"
        case .erase(let source):
            guard !source.isClear(in: ink) else {
                throw NoteError.invalid("The selection has no main-layer ink.")
            }
            source.clear(&ink)
        case .transfer(let source, let x, let y, let copy):
            let destination = try Region(x, y, source.width, source.height)
            guard !source.isClear(in: ink) else {
                throw NoteError.invalid("Select some main-layer ink first.")
            }
            if !copy { source.clear(&ink) }
            guard destination.isClear(in: ink) else {
                throw NoteError.invalid("This would overwrite other ink.")
            }
            for i in 0..<source.height { ink.replaceSubrange(destination.row(i), with: main[source.row(i)]) }
        }
        for key in ["RECOGNFILE", "RECOGNTEXT", "RECOGNSTATUS", "RECOGNFILESTATUS"]
        where updated.keys.contains(key) {
            updated[key] = "0"
        }
        return (ink, table, updated, styles)
    }
}

/// Immutable snapshots make undo and conflict checks independent of the UI.
/// New blocks are appended just as on the tablet. Original offsets stay valid.
public struct Notebook: Sendable {
    static let signature = Data("noteSN_FILE_VER_20260016".utf8)
    public static let limit = 256 << 20
    public let bytes: Data
    public let pageCount: Int
    public var fileID: String { header["FILE_ID"] }
    public internal(set) var hasFlattenedInk = false
    // Only snapshots derived from the same in-memory open can be restored
    // across a save. Two independently opened copies never share this token.
    private final class Origin: Sendable {}
    private var origin = Origin()
    // Only applying(_:to:) sets this. Opening a file or changing its structure
    // starts a new boundary, even when the bytes look like an InkRelay edit.
    private var editableTail: (page: Int, offset: Int)?

    func sharesOrigin(with other: Notebook) -> Bool { origin === other.origin }

    func revision(_ data: Data) throws -> Notebook {
        var next = try Notebook(data)
        next.origin = origin
        next.hasFlattenedInk = hasFlattenedInk
        return next
    }

    let footer: Fields
    let header: Fields

    public init(_ data: Data) throws {
        guard data.count <= Self.limit, data.starts(with: Self.signature),
            data.suffix(8).prefix(4) == Data("tail".utf8)
        else {
            throw NoteError.unsupported("Open a Manta .note file with format 20260016, up to 256 MiB.")
        }
        bytes = data.startIndex == 0 ? data : Data(data)
        footer = try bytes.fields(at: bytes.number(at: bytes.count - 4))
        header = try bytes.fields(at: footer.address("FILE_FEATURE"))
        guard header["APPLY_EQUIPMENT"] == "N5", header["FILE_TYPE"] == "NOTE",
            header["FILE_RECOGN_TYPE"] == "0", !header["FILE_ID"].isEmpty
        else {
            throw NoteError.unsupported("InkRelay currently supports standard N5 notebooks only.")
        }
        let pages = footer.keys.filter { $0.hasPrefix("PAGE") && Int($0.dropFirst(4)) != nil }
        guard !pages.isEmpty, pages.count <= 5000, Set(pages) == Set((1...pages.count).map { "PAGE\($0)" })
        else {
            throw NoteError.invalid("Unexpected page directory.")
        }
        pageCount = pages.count
    }

    public func page(_ index: Int) throws -> Page {
        guard (0..<pageCount).contains(index) else { throw NoteError.invalid("Missing page.") }
        return try Page(bytes, metadata: bytes.fields(at: footer.address("PAGE\(index+1)")), index: index)
    }

    public func image(_ index: Int, includePaper: Bool = true, hidingText id: Int? = nil) throws -> CGImage {
        try render(page(index), includePaper: includePaper, hidingText: id)
    }

    /// Use a single decoded main layer for the editor and its preview.
    package func renderedPage(_ index: Int) throws -> (page: Page, image: CGImage) {
        let decoded = try page(index)
        return (decoded, try render(decoded, includePaper: true, hidingText: nil))
    }

    private func render(_ p: Page, includePaper: Bool, hidingText id: Int?) throws -> CGImage {
        var output = [UInt8](repeating: 255, count: Canvas.count)
        for name in try p.visibleLayers().reversed() {
            if name == "BGLAYER" && !includePaper { continue }
            var plane =
                name == "MAINLAYER"
                ? p.main
                : try Page.pixels(
                    bytes, bytes.fields(at: p.metadata.address(name)),
                    blank: name == "BGLAYER" && p.metadata["PAGESTYLE"].hasPrefix("style_white"))
            // The live editor replaces only its own raster. Recompose over
            // the original paper so rules, other visible layers and any
            // handwriting inside the block still show.
            if name == "MAINLAYER", let id, let box = p.boxes.first(where: { $0.id == id }) {
                box.region.put(p.handwriting(in: box), into: &plane)
            }
            for i in output.indices where plane[i] != Canvas.clear {
                let value = Canvas.tones[Int(plane[i])]
                switch plane[i] {
                case 0x66...0x68, 0x9E, 0xCA: output[i] = min(value, output[i])
                default: output[i] = value
                }
            }
        }
        return try Canvas.image(output)
    }

    public func applying(_ edit: Edit, to index: Int) throws -> Notebook {
        let old = try page(index)
        let result = try old.edited(edit)
        // The previous edit appended a complete replacement for this page's
        // main layer, paths, page descriptor and footer. Rebuild all of them
        // from the latest state. Never truncate data supplied by the device.
        let offset = editableTail.flatMap { $0.page == index ? $0.offset : nil } ?? bytes.count
        var data = bytes.prefix(offset)
        var layer = old.layer
        var meta = result.metadata
        var directory = footer
        layer["LAYERBITMAP"] = String(data.add(Canvas.encode(result.pixels)))
        meta["MAINLAYER"] = String(data.add(layer.bytes))
        try result.styles.append(to: &data)
        meta["TOTALPATH"] = result.paths.records.isEmpty ? "0" : String(data.add(result.paths.bytes))
        directory["PAGE\(index+1)"] = String(data.add(meta.bytes))
        if isMeeting { data.add(Self.meetingMarker) }
        data.finish(directory)
        var updated = try revision(data)
        updated.editableTail = (index, offset)
        updated.hasFlattenedInk = hasFlattenedInk || edit.flattensInk
        let check = try updated.page(index)
        guard check.typography.values == result.styles.values, check.main == result.pixels,
            check.paths.records == result.paths.records,
            updated.pageCount == pageCount, check.metadata.bytes == meta.bytes
        else { throw NoteError.verification }
        return updated
    }

    /// Restoring a private recovery copy must retain the destructive ink warning.
    public func requiringInkConfirmation() -> Notebook {
        var copy = self
        copy.hasFlattenedInk = true
        return copy
    }

    public func withNewIdentity() throws -> Notebook {
        var data = bytes
        var directory = footer
        var copy = header
        copy["FILE_ID"] = "F" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        directory["FILE_FEATURE"] = String(data.add(copy.bytes))
        if isMeeting { data.add(Self.meetingMarker) }
        data.finish(directory)
        return try Notebook(data)
    }
}
