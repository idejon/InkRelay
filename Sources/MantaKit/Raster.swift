import CoreGraphics
import Foundation

/// Manta N5 portrait pixels. See NOTICE for the underlying RATTA_RLE research.
public enum Canvas {
    public static let width = 1920
    public static let height = 2560
    public static let count = width * height
    static let clear: UInt8 = 0x62
    static let ink: UInt8 = 0x61

    static func decode(_ data: Data, count: Int = count, blank: Bool = false) throws -> [UInt8] {
        guard data.count.isMultiple(of: 2), data.count <= count * 2 else {
            throw NoteError.invalid("Invalid raster length.")
        }
        var result = [UInt8](repeating: 0, count: count)
        try result.withUnsafeMutableBufferPointer { buffer in
            var cursor = 0
            var i = 0
            while i < data.count {
                let code = data[i]
                let n = Int(data[i + 1])
                var length = n < 128 ? n + 1 : n == 255 ? (blank ? 1024 : 16384) : (n - 127) * 128
                i += 2
                if n >= 128 && n < 255 {
                    if i == data.count {
                        for _ in 0..<7 where length > count - cursor { length /= 2 }
                    } else if data[i] == code {
                        length += Int(data[i + 1]) + 1
                        i += 2
                    }
                }
                guard length > 0, length <= count - cursor else {
                    throw NoteError.invalid("Raster overflow.")
                }
                buffer.baseAddress?.advanced(by: cursor).update(repeating: code, count: length)
                cursor += length
            }
            guard cursor == count else { throw NoteError.invalid("Incomplete raster.") }
        }
        return result
    }

    static func encode(_ pixels: [UInt8]) -> Data {
        var data = Data()
        var i = 0
        while i < pixels.count {
            let first = i
            let value = pixels[i]
            repeat { i += 1 } while i < pixels.count && i - first < 16384 && pixels[i] == value
            let length = i - first - 1
            if length >= 128 {
                data.append(value)
                data.append(UInt8(127 + length / 128))
            }
            data.append(value)
            data.append(UInt8(length % 128))
        }
        return data
    }

    static let tones: [UInt8] = (0...255).map {
        switch $0 {
        case 0x61: return 0
        case 0x62, 0x65: return 255
        case 0x63, 0x9D: return 85
        case 0x64, 0xC9: return 170
        case 0x66: return 150
        case 0x67, 0x9E: return 190
        case 0x68, 0xCA: return 220
        default: return UInt8($0)
        }
    }

    static func image(_ pixels: [UInt8]) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw NoteError.invalid("Could not render the page.") }
        return image
    }
}

public struct Region: Hashable, Sendable {
    public let x, y, width, height: Int
    public var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var tag: String { "\(x),\(y),\(width),\(height)" }

    public init(_ x: Int, _ y: Int, _ width: Int, _ height: Int) throws {
        guard x >= 0, y >= 0, width > 0, height > 0,
            width <= Canvas.width, height <= Canvas.height,
            x <= Canvas.width - width, y <= Canvas.height - height
        else {
            throw NoteError.invalid("Keep the selection inside the page.")
        }
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
    init(tag: String) throws {
        let values = tag.split(separator: ",", omittingEmptySubsequences: false).map { Int($0) }
        guard values.count == 4, let x = values[0], let y = values[1], let w = values[2], let h = values[3]
        else {
            throw NoteError.invalid("Invalid text box bounds.")
        }
        try self.init(x, y, w, h)
    }

    func row(_ index: Int) -> Range<Int> {
        let offset = (y + index) * Canvas.width + x
        return offset..<(offset + width)
    }

    func isClear(in pixels: [UInt8]) -> Bool {
        (0..<height).allSatisfy { pixels[row($0)].allSatisfy { $0 == Canvas.clear } }
    }

    func clear(_ pixels: inout [UInt8]) {
        let empty = [UInt8](repeating: Canvas.clear, count: width)
        for i in 0..<height { pixels.replaceSubrange(row(i), with: empty) }
    }
}
