import Foundation

/// A monochrome TextKit rendering and the corresponding editable string.
/// AppKit stays outside the file codec.
public struct MeetingText: Sendable {
    public let region: Region
    public let string: String
    public let fontSize: Int
    public let tones: [UInt8]
    public let typography: Data

    public init(region: Region, string: String, fontSize: Int, tones: [UInt8], typography: Data) throws {
        guard tones.count == region.width * region.height, tones.contains(where: { $0 < 248 }),
            (8...240).contains(fontSize), !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            string.utf8.count <= 32000, !string.utf8.contains(0), typography.count <= 256 * 1024
        else {
            throw NoteError.invalid("Use a shorter block of visible text.")
        }
        self.region = region
        self.string = string
        self.fontSize = fontSize
        self.tones = tones
        self.typography = typography
    }

    func paint(_ pixels: inout [UInt8]) {
        for y in 0..<region.height {
            let start = region.row(y).lowerBound
            for x in 0..<region.width {
                let tone = tones[y * region.width + x]
                pixels[start + x] =
                    tone >= 248 ? Canvas.clear : tone < 8 ? Canvas.ink : min(239, tone / 16 * 16 + 15)
            }
        }
    }
}

/// Optional, unreferenced block immediately before TOTALPATH. Nothing in the
/// native reference graph depends on it. A device rewrite can discard it.
struct TypographyIndex {
    private static let magic = Data("IRTYPE01".utf8)
    private static let limit = 1024 * 1024
    var values = [Int: Data]()

    init(_ bytes: Data, before offset: Int) {
        guard offset >= 16, offset <= bytes.count,
            bytes[(offset - 8)..<offset].elementsEqual(Self.magic),
            let length = try? bytes.number(at: offset - 12), length <= Self.limit,
            offset >= length + 16,
            let payload = try? bytes.block(offset - length - 16, limit: Self.limit + 12),
            payload.count == length + 12,
            let decoded = try? JSONDecoder().decode([Int: Data].self, from: payload.prefix(length))
        else { return }
        values = decoded
    }

    func append(to data: inout Data) throws {
        guard !values.isEmpty else { return }
        var payload = try JSONEncoder().encode(values)
        guard payload.count <= Self.limit else { throw NoteError.invalid("Too many styles on one page.") }
        payload.put(payload.count)
        payload.append(Self.magic)
        data.add(payload)
    }
}

extension Notebook {
    // Only a meeting created here and last written here opts in to updating
    // meeting text in place. A tablet rewrite normally replaces the footer.
    static let meetingMarker = Data("IRMEET01".utf8)
    var isMeeting: Bool {
        guard let offset = try? bytes.number(at: bytes.count - 4), offset >= 12,
            let block = try? bytes.block(offset - 12, limit: 8)
        else { return false }
        return block == Self.meetingMarker
    }

    /// Blank notes have no captured template, account information or device IDs.
    public static func newMeeting() throws -> Notebook {
        var data = signature
        let id = "F" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let header = data.add(
            Data(
                ("<FILE_TYPE:NOTE><APPLY_EQUIPMENT:N5><FILE_ID:\(id)>"
                    + "<FILE_RECOGN_TYPE:0><FINALOPERATION_PAGE:1><FINALOPERATION_LAYER:1>"
                    + "<FILE_PARSE_TYPE:0><RATTA_ETMD:0><FILE_RECOGN_LANGUAGE:none><PDFSTYLE:none><PDFSTYLEMD5:0>")
                    .utf8))
        var directory = try Fields(Data("<DIRTY:0><FILE_FEATURE:\(header)>".utf8))
        try appendBlank(to: &data, directory: &directory, number: 1, meeting: true)
        return try Notebook(data)
    }

    public func addingPage() throws -> Notebook {
        var data = bytes
        var directory = footer
        try Self.appendBlank(to: &data, directory: &directory, number: pageCount + 1, meeting: isMeeting)
        var note = try Notebook(data)
        note.requiresExport = requiresExport || !isMeeting
        _ = try note.page(pageCount)
        return note
    }

    private static func appendBlank(to data: inout Data, directory: inout Fields, number: Int, meeting: Bool)
        throws
    {
        guard let dirty = UInt32(directory["DIRTY"]), dirty < UInt32.max else {
            throw NoteError.invalid("Invalid edit count.")
        }
        let raster = data.add(Canvas.encode([UInt8](repeating: Canvas.clear, count: Canvas.count)))
        if directory["STYLE_style_white"].isEmpty { directory["STYLE_style_white"] = String(raster) }
        let background = try directory.address("STYLE_style_white")
        func layer(_ name: String, _ offset: Int) -> Data {
            Data(
                ("<LAYERTYPE:NOTE><LAYERPROTOCOL:RATTA_RLE><LAYERNAME:\(name)><LAYERPATH:0>"
                    + "<LAYERBITMAP:\(offset)><LAYERVECTORGRAPH:0><LAYERRECOGN:0>").utf8)
        }
        let main = data.add(layer("MAINLAYER", raster))
        let paper = data.add(layer("BGLAYER", background))
        let layers: [[String: Any]] = (-1...3).reversed().map { i in
            [
                "layerId": i, "name": i == 0 ? "Main Layer" : i < 0 ? "Background Layer" : "Layer \(i)",
                "isVisible": true, "isDeleted": i > 0, "isBackgroundLayer": i < 0, "isCurrentLayer": i == 0,
                "isAllowAdd": i < 0, "isAllowUp": false, "isAllowDown": false,
            ]
        }
        let info = try JSONSerialization.data(withJSONObject: layers).base64EncodedString()
        let id = "P" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let metadata =
            "<PAGESTYLE:style_white><PAGESTYLEMD5:0><LAYERINFO:\(info)><LAYERSEQ:MAINLAYER,BGLAYER>"
            + "<MAINLAYER:\(main)><LAYER1:0><LAYER2:0><LAYER3:0><BGLAYER:\(paper)><TOTALPATH:0>"
            + "<THUMBNAILTYPE:0><RECOGNSTATUS:0><RECOGNTEXT:0><RECOGNFILE:0><PAGEID:\(id)>"
            + "<RECOGNTYPE:0><RECOGNFILESTATUS:0><RECOGNLANGUAGE:none><EXTERNALLINKINFO:0>"
            + "<IDTABLE:0><ORIENTATION:1000><PAGETEXTBOX:0><DISABLE:none>"
        directory["PAGE\(number)"] = String(data.add(Data(metadata.utf8)))
        directory["DIRTY"] = String(dirty + 1)
        if meeting { data.add(meetingMarker) }
        data.finish(directory)
    }
}
