import Foundation

/// Paper and handwriting are distinct layers. Only regular horizontal rules on
/// the paper supply line spacing. Handwriting determines where typing can start.
public struct WritingGuide: Sendable {
    public let start: Region?
    public let spacing: Int?
    private let origin: Int

    init(paper: [UInt8]?, occupiedBottom: Int) {
        let rules = paper.flatMap(Self.rules)
        spacing = rules?.step
        origin = rules.map { max(0, $0.first - $0.step - 8) } ?? 96
        let margin = 112
        let lowerBound = occupiedBottom == 0 ? origin : max(origin, occupiedBottom + 12)
        var top = lowerBound
        if let spacing {
            top = origin + ((lowerBound - origin + spacing - 1) / spacing) * spacing
        }
        start = try? Region(margin, top, Canvas.width - 2 * margin, max(88, spacing ?? 0))
    }

    /// Snap clicks to the writing row. Leave manual placements on plain paper alone.
    public func row(at y: Int) -> Int {
        guard let spacing, y >= origin else { return y }
        return origin + (y - origin) / spacing * spacing
    }

    private static func rules(_ pixels: [UInt8]) -> (first: Int, step: Int)? {
        let samples = stride(from: Canvas.width / 8, to: Canvas.width * 7 / 8, by: 80)
        var rows = [Int]()
        var previous = -10
        for y in 0..<Canvas.height {
            guard samples.allSatisfy({ Canvas.tones[Int(pixels[y * Canvas.width + $0])] < 246 }) else {
                continue
            }
            if y > previous + 1 { rows.append(y) }
            previous = y
        }
        guard rows.count >= 5 else { return nil }
        let step = Int((Double(rows.last! - rows[0]) / Double(rows.count - 1)).rounded())
        guard (76...180).contains(step),
            zip(rows, rows.dropFirst()).allSatisfy({ abs($1 - $0 - step) <= 2 })
        else { return nil }
        return (rows[0], step)
    }
}

extension Notebook {
    public func writingGuide(for page: Page) throws -> WritingGuide {
        var bottom = page.boxes.map { $0.region.y + $0.region.height }.max() ?? 0
        var paper: [UInt8]?
        for name in try page.visibleLayers() {
            if name == "BGLAYER" {
                if !page.metadata["PAGESTYLE"].hasPrefix("style_white") {
                    paper = try Page.pixels(
                        bytes, bytes.fields(at: page.metadata.address(name)), blank: false)
                }
                continue
            }
            let pixels =
                name == "MAINLAYER"
                ? page.main
                : try Page.pixels(bytes, bytes.fields(at: page.metadata.address(name)), blank: false)
            if let last = pixels.lastIndex(where: { $0 != Canvas.clear }) {
                bottom = max(bottom, last / Canvas.width + 1)
            }
        }
        return WritingGuide(paper: paper, occupiedBottom: bottom)
    }
}
