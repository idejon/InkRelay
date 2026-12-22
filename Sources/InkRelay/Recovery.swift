import Darwin
import Foundation
import MantaKit

/// A draft can be too long or overlap ink. Preserve it independently of the
/// last valid notebook so recovery never requires a successful page render.
struct DraftText: Codable {
    let string: String
    let styles: Data?
    let boxID: Int?
    let bounds: [Int]?

    init(string: String, styles: Data?, boxID: Int?, anchor: Region?) {
        self.string = string
        self.styles = styles
        self.boxID = boxID
        bounds = anchor.map { [$0.x, $0.y, $0.width, $0.height] }
    }

    func anchor() throws -> Region? {
        guard let bounds else { return nil }
        guard bounds.count == 4 else { throw NoteError.invalid("Invalid draft placement.") }
        return try Region(bounds[0], bounds[1], bounds[2], bounds[3])
    }
}

struct DraftRecord: Codable {
    let notebook: UUID
    let title: String
    let page: Int
    let text: DraftText?
    let flattened: Bool
}

struct ArchiveEntry: Identifiable, Sendable {
    let id: URL
    let title: String
    let date: Date
    let draft: DraftRecord?

    var file: URL {
        guard let draft else { return id }
        return id.appendingPathComponent(draft.notebook.uuidString + ".note")
    }

    static func backups(in folder: URL) throws -> [Self] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        return urls.compactMap { url in
            guard url.pathExtension == "note",
                let info = try? url.resourceValues(forKeys: [
                    .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
                ]),
                info.isRegularFile == true, info.isSymbolicLink != true
            else { return nil }
            var name = url.deletingPathExtension().lastPathComponent
            if UUID(uuidString: name) != nil {
                name = "Earlier backup"
            } else if name.count > 39, UUID(uuidString: String(name.suffix(36))) != nil,
                name.dropLast(36).hasSuffix(" – ")
            {
                name = String(name.dropLast(39))
            }
            return Self(id: url, title: name, date: info.contentModificationDate ?? .distantPast, draft: nil)
        }.sorted { $0.date > $1.date }
    }
}

/// Each session owns a private directory. Persist the large baseline only when
/// the document revision changes. A small atomic manifest commits each edit.
@MainActor
final class DraftStore {
    let root: URL
    private var active: URL?
    private var baseline: (revision: Int, id: UUID)?
    private var timer: Task<Void, Never>?
    private let delay: Duration

    init(root: URL, delay: Duration = .seconds(2)) {
        self.root = root
        self.delay = delay
    }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        guard timer == nil else { return }
        let interval = delay
        timer = Task { [weak self] in
            do { try await Task.sleep(for: interval) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.timer = nil
            action()
        }
    }

    private func cancel() {
        timer?.cancel()
        timer = nil
    }

    func isActive(_ folder: URL) -> Bool { folder.lastPathComponent == active?.lastPathComponent }

    func checkpoint(_ note: Notebook, revision: Int, title: String, page: Int, text: DraftText?) throws {
        cancel()
        let folder = active ?? root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A session folder that never received a draft would otherwise stay
        // behind, one for each attempt on a full disk. A folder that holds
        // anything is left alone.
        defer { if active == nil { _ = rmdir(folder.path) } }
        let previous = baseline?.id
        let id = baseline.flatMap { $0.revision == revision ? $0.id : nil } ?? UUID()
        let record = DraftRecord(
            notebook: id, title: title, page: page, text: text, flattened: note.hasFlattenedInk)
        let payload = try JSONEncoder().encode(record)
        guard payload.count <= 16 << 20 else {
            throw NoteError.invalid("Draft exceeds the recovery size limit.")
        }
        let url = folder.appendingPathComponent(id.uuidString + ".note")
        if previous != id { try Storage.writeNew(note, to: url) }
        do {
            try payload.write(to: folder.appendingPathComponent("draft.json"), options: .atomic)
        } catch {
            if previous != id { try? manager.removeItem(at: url) }
            throw error
        }
        active = folder
        baseline = (revision, id)
        if let previous, previous != id {
            try? manager.removeItem(at: folder.appendingPathComponent(previous.uuidString + ".note"))
        }
    }

    func pending() throws -> [ArchiveEntry] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .compactMap { folder in
                guard folder.lastPathComponent != active?.lastPathComponent,
                    UUID(uuidString: folder.lastPathComponent) != nil,
                    let directory = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]
                    ),
                    directory.isDirectory == true, directory.isSymbolicLink != true
                else { return nil }
                let file = folder.appendingPathComponent("draft.json")
                guard
                    let info = try? file.resourceValues(forKeys: [
                        .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
                    ]),
                    info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
                    size <= 16 << 20,
                    let data = try? Data(contentsOf: file),
                    let record = try? JSONDecoder().decode(DraftRecord.self, from: data),
                    (0..<5000).contains(record.page)
                else { return nil }
                let entry = ArchiveEntry(
                    id: folder, title: record.title, date: info.contentModificationDate ?? .distantPast,
                    draft: record)
                // Older builds could leave a manifest behind during cleanup.
                guard
                    let baseline = try? entry.file.resourceValues(forKeys: [
                        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                    ]), baseline.isRegularFile == true, baseline.isSymbolicLink != true,
                    let size = baseline.fileSize, (1...Notebook.limit).contains(size)
                else { return nil }
                return entry
            }.sorted { $0.date > $1.date }
    }

    func adopt(_ entry: ArchiveEntry, revision: Int) {
        guard let draft = entry.draft else { return }
        active = entry.id
        baseline = (revision, draft.notebook)
    }

    func remove(_ entry: ArchiveEntry) throws {
        guard let draft = entry.draft,
            try pending().contains(where: {
                $0.id == entry.id && $0.date == entry.date && $0.file == entry.file
            })
        else { throw NoteError.invalid("This draft has changed. Reopen the browser.") }
        try erase(folder: entry.id, notebook: draft.notebook)
    }

    // Delete only the two files we wrote. Never recursively remove unrelated files.
    private func erase(folder: URL, notebook: UUID) throws {
        let manager = FileManager.default
        let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw NoteError.verification }
        let manifest = folder.appendingPathComponent("draft.json")
        let file = folder.appendingPathComponent(notebook.uuidString + ".note")
        // Retire the manifest first. A kill between removals must never advertise
        // an incomplete draft. unlink also refuses to recursively remove directories.
        try unlinkFile(manifest)
        try unlinkFile(file)
        _ = rmdir(folder.path)
    }

    private func unlinkFile(_ file: URL) throws {
        if unlink(file.path) != 0 && errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func finish() throws {
        cancel()
        let previous = active
        let id = baseline?.id
        active = nil
        baseline = nil
        if let previous, let id { try erase(folder: previous, notebook: id) }
    }
}
