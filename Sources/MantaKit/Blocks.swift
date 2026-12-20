import Foundation

public enum NoteError: LocalizedError, Equatable {
    case invalid(String)
    case unsupported(String)
    case textOverlap
    case conflict
    case verification

    public var errorDescription: String? {
        switch self {
        case .invalid(let detail), .unsupported(let detail): return detail
        case .textOverlap:
            return
                "This text overlaps handwriting or another text block. Choose Move Text to place it on blank paper. Your draft is still here."
        case .conflict:
            return "The original changed on disk. Export a separate copy or reopen the latest version."
        case .verification: return "The saved page did not pass verification. The original was left alone."
        }
    }
}

extension Data {
    func number(at offset: Int) throws -> Int {
        guard offset >= 0, offset <= count - 4 else { throw NoteError.invalid("Truncated number.") }
        return withUnsafeBytes {
            Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
        }
    }

    mutating func put(_ value: Int) {
        var n = UInt32(truncatingIfNeeded: value).littleEndian
        Swift.withUnsafeBytes(of: &n) { append(contentsOf: $0) }
    }

    func block(_ offset: Int, limit: Int = 64 << 20) throws -> Data {
        let length = try number(at: offset)
        guard length <= limit, length <= count - offset - 4 else {
            throw NoteError.invalid("Block extends beyond the notebook or exceeds its size limit.")
        }
        return subdata(in: (offset + 4)..<(offset + 4 + length))
    }

    @discardableResult
    mutating func add(_ block: Data) -> Int {
        let offset = count
        put(block.count)
        append(block)
        return offset
    }

    func fields(at offset: Int) throws -> Fields {
        try Fields(block(offset, limit: 2 << 20))
    }

    mutating func finish(_ footer: Fields) {
        let location = add(footer.bytes)
        append(Data("tail".utf8))
        put(location)
    }
}

/// Keep unknown tags and their order, including repeated index entries.
struct Fields {
    private var pairs: [(String, String)] = []
    init(_ bytes: Data) throws {
        guard var rest = String(data: bytes, encoding: .utf8)?[...] else {
            throw NoteError.invalid("Unreadable tags.")
        }
        while !rest.isEmpty {
            guard rest.first == "<", let end = rest.firstIndex(of: ">"),
                let split = rest[..<end].firstIndex(of: ":"), pairs.count < 50_000
            else {
                throw NoteError.invalid("Malformed metadata.")
            }
            let name = String(rest[..<split].dropFirst())
            guard !name.isEmpty else { throw NoteError.invalid("Missing tag name.") }
            pairs.append((name, String(rest[rest.index(after: split)..<end])))
            rest = rest[rest.index(after: end)...]
        }
    }

    var keys: [String] { pairs.map(\.0) }
    var bytes: Data { Data(pairs.map { "<\($0):\($1)>" }.joined().utf8) }
    subscript(key: String) -> String {
        get { pairs.last { $0.0 == key }?.1 ?? "" }
        set {
            if let i = pairs.lastIndex(where: { $0.0 == key }) {
                pairs[i].1 = newValue
            } else {
                pairs.append((key, newValue))
            }
        }
    }
    /// Transform each occurrence separately. Index keys can repeat in a footer.
    mutating func rewrite(_ transform: (String, String) throws -> (String, String)?) rethrows {
        pairs = try pairs.compactMap { try transform($0.0, $0.1) }
    }

    /// The previous page entries have been removed by the index rewrite.
    /// Append in one pass instead of searching the footer for each new key.
    mutating func appendPageReferences(_ references: [String]) {
        for (i, address) in references.enumerated() { pairs.append(("PAGE\(i + 1)", address)) }
    }

    /// Notebook.init already checks that the numbered page keys are unique and contiguous.
    var pageOffsets: [Int] {
        pairs.compactMap { key, value in
            guard key.hasPrefix("PAGE"), Int(key.dropFirst(4)) != nil,
                let offset = Int(value), offset > 0
            else { return nil }
            return offset
        }
    }

    func address(_ key: String) throws -> Int {
        guard let n = Int(self[key]), n > 0, n <= Int(UInt32.max),
            pairs.lazy.filter({ $0.0 == key }).prefix(2).count == 1
        else {
            throw NoteError.invalid("Missing or ambiguous \(key) reference.")
        }
        return n
    }
}

struct PathTable {
    var records: [Data] = []
    init(_ data: Data) throws {
        let count = try data.number(at: 0)
        guard count <= 150_000 else { throw NoteError.unsupported("Too many paths on this page.") }
        var start = 4
        for _ in 0..<count {
            let record = try data.block(start)
            records.append(record)
            start += record.count + 4
        }
        guard start == data.count else { throw NoteError.invalid("Unexpected trailing path bytes.") }
    }
    init() {}
    var bytes: Data {
        var data = Data()
        data.put(records.count)
        for record in records { data.add(record) }
        return data
    }
}
