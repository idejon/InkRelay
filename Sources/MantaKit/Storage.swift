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

    /// Check a previously parsed snapshot without allocating another notebook.
    /// Refuse a symlink, truncation or a replaced path during the comparison.
    package static func matches(_ note: Notebook, at url: URL) throws -> Bool {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var start = stat()
        guard fstat(fd, &start) == 0, start.st_mode & S_IFMT == S_IFREG,
            start.st_size == note.bytes.count
        else { return false }
        let equal = try note.bytes.withUnsafeBytes { expected in
            guard let base = expected.baseAddress else { return false }
            var buffer = [UInt8](repeating: 0, count: min(256 * 1024, expected.count))
            return try buffer.withUnsafeMutableBytes { chunk in
                guard let bufferStart = chunk.baseAddress else { return false }
                var offset = 0
                while offset < expected.count {
                    let n = Darwin.read(fd, bufferStart, min(chunk.count, expected.count - offset))
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    guard n > 0, memcmp(bufferStart, base.advanced(by: offset), n) == 0
                    else { return false }
                    offset += n
                }
                return true
            }
        }
        var end = stat()
        return equal && lstat(url.path, &end) == 0 && start.st_dev == end.st_dev
            && start.st_ino == end.st_ino && start.st_size == end.st_size
            && start.st_ctimespec.tv_sec == end.st_ctimespec.tv_sec
            && start.st_ctimespec.tv_nsec == end.st_ctimespec.tv_nsec
    }

    /// Only a complete, verified file may appear under a notebook name.
    /// Create the private sibling exclusively before taking ownership of cleanup.
    static func stage(
        _ note: Notebook, nextTo url: URL,
        write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
    ) throws -> URL {
        let staged = url.deletingLastPathComponent().appendingPathComponent(".inkrelay-" + UUID().uuidString)
        let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try write(handle, note.bytes)
            try handle.close()
            guard try matches(note, at: staged) else { throw NoteError.verification }
            return staged
        } catch {
            try? handle.close()
            unlink(staged.path)
            throw error
        }
    }

    package static func writeNew(_ note: Notebook, to url: URL) throws {
        let staged = try stage(note, nextTo: url)
        guard renamex_np(staged.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            unlink(staged.path)
            throw error
        }
    }

    public static func export(_ note: Notebook, to url: URL) throws {
        try writeNew(note.withNewIdentity(), to: url)
    }

    /// Lock cooperating local writers, then compare actual bytes, not dates.
    /// No local lock can serialize a disconnected tablet, so retain a backup.
    @discardableResult
    public static func save(
        _ note: Notebook, base: Notebook, to url: URL, backupFolder: URL, allowFlattenedInk: Bool = false
    ) throws -> URL {
        try save(
            note, base: base, to: url, backupFolder: backupFolder, allowFlattenedInk: allowFlattenedInk,
            write: { try $0.write(contentsOf: $1) })
    }

    /// The `write` seam lets tests interrupt the replacement after the backup exists.
    static func save(
        _ note: Notebook, base: Notebook, to url: URL, backupFolder: URL, allowFlattenedInk: Bool,
        write: (FileHandle, Data) throws -> Void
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
        guard try matches(base, at: url) else { throw NoteError.conflict }
        let manager = FileManager.default
        try manager.createDirectory(
            at: backupFolder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try writeNew(base, to: backup)

        do {
            let staged = try stage(note, nextTo: url, write: write)
            do {
                guard try matches(base, at: url) else { throw NoteError.conflict }
                guard rename(staged.path, url.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } catch {
                unlink(staged.path)
                throw error
            }
        } catch {
            // A retry after every edit would otherwise leave one full copy per attempt.
            // The copy is redundant while the original still holds the same bytes.
            // Keep it if the file changed or can no longer be read.
            if (try? matches(base, at: url)) == true { unlink(backup.path) }
            throw error
        }
        return backup
    }
}
