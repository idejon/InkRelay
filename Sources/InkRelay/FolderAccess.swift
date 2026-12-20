import Foundation

/// The app asks before probing another app's container. macOS decides whether
/// it needs a separate privacy prompt, including after a change of signature.
@MainActor
final class FolderAccess {
    enum Choice { case useFolder, individualFiles, cancel }
    enum Destination: Equatable {
        case folder(URL)
        case individualFiles, cancel
    }
    private enum Mode: String { case automatic, chosen, individual }
    private enum Key {
        static let mode = "supernoteFolderMode"
        static let bookmark = "supernoteNoteBookmark"
    }

    private let defaults: UserDefaults
    private var active: ScopedLocation?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var mode: Mode? {
        get { defaults.string(forKey: Key.mode).flatMap(Mode.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: Key.mode) }
    }

    /// Individual-file mode leaves the panel location alone without probing Partner.
    func destination(
        discover: () -> URL?,
        ask: () -> Choice,
        select: () -> URL?
    ) throws -> Destination {
        if mode == .individual { return .individualFiles }
        if mode == .chosen, let folder = restore() {
            return .folder(folder)
        }
        if mode != .automatic {
            switch ask() {
            case .cancel: return .cancel
            case .individualFiles:
                forget()
                return .individualFiles
            case .useFolder: break
            }
        }
        if let folder = discover() {
            active = nil
            defaults.removeObject(forKey: Key.bookmark)
            mode = .automatic
            return .folder(folder)
        } else {
            // Do not loop on permission denial or silently select an account.
            guard let folder = select() else {
                forget()
                return .cancel
            }
            try remember(folder)
            return .folder(folder)
        }
    }

    func remember(_ url: URL) throws {
        let access = ScopedLocation(url)
        guard Self.isNoteFolder(url) else {
            throw CocoaError(
                .fileReadNoPermission,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Choose the readable Note folder inside Supernote. You can also open an individual notebook."
                ])
        }
        let data = try bookmark(url)
        active = access
        defaults.set(data, forKey: Key.bookmark)
        mode = .chosen
    }

    func forget() {
        active = nil
        defaults.removeObject(forKey: Key.bookmark)
        mode = .individual
    }

    private static func isNoteFolder(_ url: URL) -> Bool {
        guard url.isFileURL, url.lastPathComponent == "Note",
            url.deletingLastPathComponent().lastPathComponent == "Supernote",
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            values.isDirectory == true, values.isSymbolicLink != true
        else { return false }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    private func bookmark(_ url: URL) throws -> Data {
        // A non-sandboxed build may only support a location bookmark.
        // Such a bookmark never substitutes for the system's access decision.
        if let data = try? url.bookmarkData(options: .withSecurityScope) { return data }
        return try url.bookmarkData(options: .minimalBookmark)
    }

    private func restore() -> URL? {
        if let active, Self.isNoteFolder(active.url) { return active.url }
        active = nil
        guard let data = defaults.data(forKey: Key.bookmark) else { return nil }
        for options: URL.BookmarkResolutionOptions in [
            [.withoutUI, .withoutMounting, .withSecurityScope], [.withoutUI, .withoutMounting],
        ] {
            var stale = false
            guard
                let url = try? URL(
                    resolvingBookmarkData: data, options: options, relativeTo: nil,
                    bookmarkDataIsStale: &stale
                )
            else { continue }
            let access = ScopedLocation(url)
            guard Self.isNoteFolder(url) else { continue }
            active = access
            if stale, let fresh = try? bookmark(url) { defaults.set(fresh, forKey: Key.bookmark) }
            return url
        }
        return nil
    }

}

/// Keep a file or folder permission active until its owner releases it.
final class ScopedLocation {
    let url: URL
    private let started: Bool
    init(_ url: URL) {
        self.url = url
        started = url.startAccessingSecurityScopedResource()
    }
    deinit {
        if started { url.stopAccessingSecurityScopedResource() }
    }
}
