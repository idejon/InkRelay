import Darwin
import Foundation
import MantaKit

/// Local copies accumulate: a backup for each save, a hidden staging file
/// after a forced quit, a recovery baseline whose manifest never landed.
/// Each file is identified by the name InkRelay gave it and by its age before
/// anything is removed. Nothing here follows a link or enters another folder.
enum Housekeeping {
    /// No save that is still running owns a staging file this old.
    static let abandoned: TimeInterval = 24 * 60 * 60
    /// Days to keep a backup. Zero keeps every backup.
    static let periods = [0, 30, 90, 365]
    static let kept = 5

    static func label(_ days: Int) -> String {
        switch days {
        case 0: "Forever"
        case 365: "1 year"
        default: "\(days) days"
        }
    }

    static func modified(_ url: URL) -> Date? {
        guard
            let info = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
            ]), info.isRegularFile == true, info.isSymbolicLink != true
        else { return nil }
        return info.contentModificationDate
    }

    /// The notebook a backup was taken from, read from the copy itself. Names
    /// repeat between folders and are cut short, so they cannot tell two
    /// notebooks apart. Only the start and the end of the file are read.
    static func notebook(of backup: URL) -> String? {
        guard let size = try? backup.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Notebook.limit,
            let data = try? Data(contentsOf: backup, options: .mappedIfSafe)
        else { return nil }
        return (try? Notebook(data))?.fileID
    }

    /// Backups past the retention period. The newest five of each notebook
    /// always stay, whatever their age. A notebook is its ID together with the
    /// name it was saved under, so a duplicate made to experiment on keeps
    /// five of its own. A copy that does not open as a notebook is never
    /// chosen: a person may still want to look at it. A copy dated in the
    /// future stays and takes none of the five places, so a clock that was
    /// wrong for a while cannot push the real newest copies out.
    static func expiredBackups(in folder: URL, days: Int, now: Date = Date()) -> [URL] {
        guard days > 0, let entries = try? ArchiveEntry.backups(in: folder) else { return [] }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        // Open the copies only when one is old enough to go.
        guard entries.contains(where: { $0.date < cutoff }) else { return [] }
        var seen = [String: Int]()
        return entries.compactMap { entry in
            guard entry.date <= now, let id = notebook(of: entry.id) else { return nil }
            let group = id + "\n" + entry.title
            seen[group, default: 0] += 1
            return seen[group, default: 0] > kept && entry.date < cutoff ? entry.id : nil
        }
    }

    /// Hidden files that an interrupted write left in `folder`.
    static func abandonedStagingFiles(in folder: URL, now: Date = Date()) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasPrefix(".inkrelay-"), UUID(uuidString: String(name.dropFirst(10))) != nil else {
                return nil
            }
            let url = folder.appendingPathComponent(name)
            guard let date = modified(url), now.timeIntervalSince(date) > abandoned else { return nil }
            return url
        }
    }

    /// unlink removes a name. It never follows a link or empties a folder.
    @discardableResult
    static func removeAbandonedStagingFiles(in folder: URL, now: Date = Date()) -> Int {
        abandonedStagingFiles(in: folder, now: now).reduce(0) { $0 + (unlink($1.path) == 0 ? 1 : 0) }
    }
}

extension DraftStore {
    /// Remove what an interrupted checkpoint left behind: staging files, and
    /// notebooks that no manifest names. The session in use, anything recent
    /// and every draft the browser can offer stay. A folder whose manifest
    /// cannot be read is not touched at all.
    func sweep(now: Date = Date()) {
        let manager = FileManager.default
        guard let folders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return }
        for folder in folders {
            guard !isActive(folder), UUID(uuidString: folder.lastPathComponent) != nil,
                let info = try? folder.resourceValues(forKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
                ]), info.isDirectory == true, info.isSymbolicLink != true
            else { continue }
            let manifest = folder.appendingPathComponent("draft.json")
            var named: UUID?
            var entry = stat()
            // lstat also finds a link or a folder under the manifest's name.
            if lstat(manifest.path, &entry) == 0 {
                guard Housekeeping.modified(manifest) != nil, entry.st_size <= 16 << 20,
                    let data = try? Data(contentsOf: manifest),
                    let record = try? JSONDecoder().decode(DraftRecord.self, from: data)
                else { continue }
                named = record.notebook
            } else if errno != ENOENT {
                continue
            }
            Housekeeping.removeAbandonedStagingFiles(in: folder, now: now)
            for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] {
                let file = folder.appendingPathComponent(name)
                guard file.pathExtension == "note",
                    let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), id != named,
                    let date = Housekeeping.modified(file),
                    now.timeIntervalSince(date) > Housekeeping.abandoned
                else { continue }
                unlink(file.path)
            }
            // A folder made a moment ago may belong to another copy of the app
            // that has not written into it yet. rmdir succeeds only when
            // nothing is left inside.
            if let made = info.contentModificationDate, now.timeIntervalSince(made) > Housekeeping.abandoned {
                _ = rmdir(folder.path)
            }
        }
    }
}
