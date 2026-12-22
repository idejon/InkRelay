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

    /// Ask the drive to store the file. A rename can otherwise reach the disk
    /// before the bytes it names. F_FULLFSYNC waits for the device. A volume
    /// that cannot do that gets fsync instead. A device error is reported, not
    /// retried with the weaker request.
    static func flush(_ descriptor: Int32) throws {
        try flush(descriptor, device: { fcntl($0, F_FULLFSYNC) == 0 ? 0 : errno })
    }

    /// `device` returns zero, or the reason the drive could not be flushed.
    static func flush(_ descriptor: Int32, device: (Int32) -> Int32) throws {
        let reason = device(descriptor)
        if reason == 0 { return }
        guard reason != EIO else { throw POSIXError(.EIO) }
        try handOff(descriptor)
    }

    /// Hand the file to its drive without waiting for the drive to store it.
    static func handOff(_ descriptor: Int32) throws {
        guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Record the new name in the folder. The notebook is already in place, so
    /// a failure here is not reported. After power loss the previous complete
    /// version can then reappear under this name.
    private static func flushFolder(of url: URL) {
        let descriptor = open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        close(descriptor)
    }

    /// Only a complete, verified file may appear under a notebook name.
    /// Create the private sibling exclusively before taking ownership of cleanup.
    /// `flush` runs once every byte is written and before the file can be
    /// named. Recovery checkpoints pass none: they are rewritten as you work.
    static func stage(
        _ note: Notebook, nextTo url: URL,
        write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) },
        flush: ((Int32) throws -> Void)? = nil
    ) throws -> URL {
        let staged = url.deletingLastPathComponent().appendingPathComponent(".inkrelay-" + UUID().uuidString)
        let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try write(handle, note.bytes)
            try flush?(fd)
            try handle.close()
            guard try matches(note, at: staged) else { throw NoteError.verification }
            return staged
        } catch {
            try? handle.close()
            unlink(staged.path)
            throw error
        }
    }

    package static func writeNew(
        _ note: Notebook, to url: URL, flush: ((Int32) throws -> Void)? = nil
    ) throws {
        try writeNew(
            note, to: url, flush: flush,
            rename: { renamex_np($0, $1, UInt32(RENAME_EXCL)) == 0 ? 0 : errno })
    }

    /// `rename` gives the finished file its name without replacing a file
    /// that is already there, and returns zero or the reason it could not.
    /// Only a volume that answers that it has no such rename takes the other
    /// route, where `claimed` runs once the name is reserved and `move` then
    /// renames onto it. Any other answer fails as it did before.
    static func writeNew(
        _ note: Notebook, to url: URL, flush: ((Int32) throws -> Void)? = nil,
        rename: (String, String) -> Int32, claimed: () -> Void = {},
        move: (String, String) -> Int32 = { Darwin.rename($0, $1) == 0 ? 0 : errno }
    ) throws {
        let staged = try stage(note, nextTo: url, flush: flush)
        do {
            let reason = rename(staged.path, url.path)
            if reason == ENOTSUP {
                try claim(url, for: staged, claimed: claimed, move: move)
            } else if reason != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
            }
        } catch {
            unlink(staged.path)
            throw error
        }
        if flush != nil { flushFolder(of: url) }
    }

    /// ExFAT volumes have no rename that refuses a name in use, and on
    /// macOS 27 neither do FAT volumes. Every volume can refuse to create a
    /// file under such a name, so reserve the name with an empty file and
    /// move the finished file onto it. The check
    /// in between leaves alone a file that someone else put there meanwhile.
    /// It cannot close that gap, and on these volumes a file's number is its
    /// place in the folder, so another empty file in that place looks the
    /// same. If the app stops between the two steps, the empty file stays.
    private static func claim(
        _ url: URL, for staged: URL, claimed: () -> Void, move: (String, String) -> Int32
    ) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var placeholder = stat()
        let unknown = fstat(descriptor, &placeholder) == 0 ? 0 : errno
        // These volumes can refuse to replace a file that is still open.
        close(descriptor)
        func stillEmpty(sameFile: Bool = true) -> Bool {
            var now = stat()
            guard lstat(url.path, &now) == 0, now.st_mode & S_IFMT == S_IFREG, now.st_size == 0 else {
                return false
            }
            return !sameFile || (now.st_dev == placeholder.st_dev && now.st_ino == placeholder.st_ino)
        }
        guard unknown == 0 else {
            if stillEmpty(sameFile: false) { unlink(url.path) }
            throw POSIXError(POSIXErrorCode(rawValue: unknown) ?? .EIO)
        }
        claimed()
        guard stillEmpty() else { throw POSIXError(.EEXIST) }
        let reason = move(staged.path, url.path)
        guard reason == 0 else {
            if stillEmpty() { unlink(url.path) }
            throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
        }
    }

    /// An export can be the first save of a new meeting, so it is stored like a save.
    public static func export(_ note: Notebook, to url: URL) throws {
        try export(note, to: url, flush: flush)
    }

    static func export(_ note: Notebook, to url: URL, flush: @escaping (Int32) throws -> Void) throws {
        try writeNew(note.withNewIdentity(), to: url, flush: flush)
    }

    /// Lock cooperating local writers, then compare actual bytes, not dates.
    /// No local lock can serialize a disconnected tablet, so retain a backup.
    @discardableResult
    public static func save(
        _ note: Notebook, base: Notebook, to url: URL, backupFolder: URL, allowFlattenedInk: Bool = false
    ) throws -> URL {
        try save(
            note, base: base, to: url, backupFolder: backupFolder, allowFlattenedInk: allowFlattenedInk,
            write: { try $0.write(contentsOf: $1) }, flush: flush)
    }

    /// The `write`, `handOff` and `flush` seams let tests interrupt the
    /// replacement after the backup exists and observe the order of the steps.
    static func save(
        _ note: Notebook, base: Notebook, to url: URL, backupFolder: URL, allowFlattenedInk: Bool,
        write: (FileHandle, Data) throws -> Void,
        handOff: @escaping (Int32) throws -> Void = handOff,
        flush: @escaping (Int32) throws -> Void = flush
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
        // After the rename this copy is the only previous version. It is handed
        // to its drive first, so the flush of the replacement stores both when
        // they share a drive.
        try writeNew(base, to: backup, flush: handOff)

        do {
            let staged = try stage(note, nextTo: url, write: write, flush: flush)
            do {
                guard try matches(base, at: url) else { throw NoteError.conflict }
                guard rename(staged.path, url.path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                flushFolder(of: url)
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
