import Foundation

@testable import MantaKit

/// Construct the container independently of the writer. No captured file,
/// user identifiers, fonts or bundled device templates are needed in CI.
enum Fixture {
    static func make(ink: Bool = true, ruled: Bool = false) throws -> Notebook {
        var data = Notebook.signature
        func add(_ tags: String) -> Int { data.add(Data(tags.utf8)) }
        let header = add(
            "<FILE_TYPE:NOTE><APPLY_EQUIPMENT:N5><FILE_ID:Ftest><FILE_RECOGN_TYPE:0><FINALOPERATION_PAGE:1><FINALOPERATION_LAYER:1>"
        )
        var pixels = [UInt8](repeating: Canvas.clear, count: Canvas.count)
        if ruled {
            for y in stride(from: 135, to: 2460, by: 106) {
                for x in 90..<1830 {
                    pixels[y * Canvas.width + x] = 200
                    pixels[(y + 1) * Canvas.width + x] = 200
                }
            }
        }
        let paper = data.add(Canvas.encode(pixels))
        pixels = [UInt8](repeating: Canvas.clear, count: Canvas.count)
        if ink {
            for i in 100..<220 {
                pixels[i * Canvas.width + i] = Canvas.ink
            }
        }
        let bitmap = data.add(Canvas.encode(pixels))
        func layer(_ name: String, _ address: Int) -> Int {
            add(
                "<LAYERTYPE:NOTE><LAYERPROTOCOL:RATTA_RLE><LAYERNAME:\(name)><LAYERPATH:0><LAYERBITMAP:\(address)><LAYERVECTORGRAPH:0><LAYERRECOGN:0>"
            )
        }
        let main = layer("MAINLAYER", bitmap)
        let background = layer("BGLAYER", paper)
        let info = Data(
            #"[{"layerId":0,"isVisible":true,"isDeleted":false},{"layerId":-1,"isVisible":true,"isDeleted":false}]"#
                .utf8
        ).base64EncodedString()
        func page(_ n: Int) -> Int {
            add(
                "<PAGESTYLE:style_\(ruled ? "9mm_ruled_line_a5x2" : "white")><PAGESTYLEMD5:0><LAYERINFO:\(info)><LAYERSEQ:MAINLAYER,BGLAYER><MAINLAYER:\(main)><LAYER1:0><LAYER2:0><LAYER3:0><BGLAYER:\(background)><TOTALPATH:0><RECOGNSTATUS:0><RECOGNTEXT:0><RECOGNFILE:0><PAGEID:P\(n)><RECOGNTYPE:0><RECOGNFILESTATUS:0><EXTERNALLINKINFO:0><IDTABLE:0><ORIENTATION:1000><PAGETEXTBOX:0><DISABLE:none>"
            )
        }
        let p1 = page(1)
        let p2 = page(2)
        let footer = add(
            "<PAGE1:\(p1)><PAGE2:\(p2)><DIRTY:0><FILE_FEATURE:\(header)><STYLE_style_\(ruled ? "9mm_ruled_line_a5x2" : "white"):\(paper)><FUTURETAG:preserve>"
        )
        data.append(Data("tail".utf8))
        data.put(footer)
        return try Notebook(data)
    }

    /// A larger notebook. Each page carries the same dense bitmap, about 0.42 MB.
    static func dense(pages: Int) throws -> Data {
        let seed = try make(ink: false)
        let page = try seed.page(0)
        var bytes = seed.bytes
        var directory = seed.footer
        // A dense field of short marks on the top part of every page.
        var pixels = page.main
        for y in 100..<1100 {
            for x in stride(from: 120 + y % 7, to: 1800, by: 16) {
                let start = y * Canvas.width + x
                for i in 0..<4 { pixels[start + i] = Canvas.ink }
            }
        }
        let bitmap = Canvas.encode(pixels)
        for number in 1...pages {
            var layer = page.layer
            layer["LAYERBITMAP"] = String(bytes.add(bitmap))
            var meta = page.metadata
            meta["MAINLAYER"] = String(bytes.add(layer.bytes))
            meta["PAGEID"] = "P\(number)"
            directory["PAGE\(number)"] = String(bytes.add(meta.bytes))
        }
        bytes.finish(directory)
        return bytes
    }
}
