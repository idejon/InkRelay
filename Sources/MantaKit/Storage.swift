import Darwin
import Foundation

public enum Storage {
    public static func read(_ url: URL) throws -> Notebook {
        var uncached = url
        uncached.removeAllCachedResourceValues()
        let info = try uncached.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
            let size = info.fileSize, size <= Notebook.limit
        else {
            throw NoteError.unsupported("Choose a regular local notebook up to 256 MiB.")
        }
        return try Notebook(Data(contentsOf: url))
    }

    public static func export(_ note: Notebook, to url: URL) throws {
        let copy = try note.withNewIdentity()
        try copy.bytes.write(to: url, options: .withoutOverwriting)
        guard try read(url).bytes == copy.bytes else { throw NoteError.verification }
    }

    /// Lock cooperating local writers, then compare actual bytes, not dates.
    /// No local lock can serialize a disconnected tablet, so retain a backup.
    @discardableResult
    public static func save(
        _ note: Notebook, base: Notebook, to url: URL, backupFolder: URL, allowFlattenedInk: Bool = false
    ) throws -> URL {
        guard !note.hasFlattenedInk || allowFlattenedInk else {
            throw NoteError.unsupported("Confirm the loss of stroke history before saving ink changes.")
        }
        // Undo after autosave can restore a shorter, previously verified snapshot.
        // Keep both on-disk byte comparisons and the file identity check below.
        guard note.sharesOrigin(with: base) || note.bytes.starts(with: base.bytes),
            note.header["FILE_ID"] == base.header["FILE_ID"]
        else { throw NoteError.conflict }
        let name = String(url.deletingPathExtension().lastPathComponent.unicodeScalars.prefix(44))
        let backup = backupFolder.appendingPathComponent(name + " – " + UUID().uuidString + ".note")
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw NoteError.conflict }
        defer { flock(handle.fileDescriptor, LOCK_UN) }
        guard try read(url).bytes == base.bytes else { throw NoteError.conflict }
        let manager = FileManager.default
        try manager.createDirectory(
            at: backupFolder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try base.bytes.write(to: backup, options: .withoutOverwriting)
        guard try read(backup).bytes == base.bytes else { throw NoteError.verification }

        // Stage next to the destination so the final rename stays on one volume.
        let staging = url.deletingLastPathComponent().appendingPathComponent(".inkrelay-" + UUID().uuidString)
        try note.bytes.write(to: staging, options: .withoutOverwriting)
        defer { try? manager.removeItem(at: staging) }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        guard try read(staging).bytes == note.bytes else { throw NoteError.verification }
        guard try read(url).bytes == base.bytes else { throw NoteError.conflict }
        guard rename(staging.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return backup
    }
}
