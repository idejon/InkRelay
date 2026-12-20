import Foundation

/// Remember a single local document, never the notebook bytes or an unsaved draft.
@MainActor
final class LaunchHistory {
    private struct State: Codable {
        var enabled = true
        var location: Location?
    }

    struct Location: Codable {
        let url: URL
        let fileID: String?
        let bookmark: Data?
        var page: Int

        var resolvedURL: URL {
            // An atomic save may replace the file. Never follow an old bookmark
            // to a backup or the Trash. The file ID is checked before display.
            var stale = false
            if let bookmark,
                let scoped = try? URL(
                    resolvingBookmarkData: bookmark,
                    options: [.withSecurityScope, .withoutMounting, .withoutUI],
                    relativeTo: nil, bookmarkDataIsStale: &stale),
                scoped.standardizedFileURL == url.standardizedFileURL
            {
                return scoped
            }
            return url
        }
    }

    private let file: URL?
    private var state = State()
    private var attempted = false
    private var needsMigration = false
    private var reportedFailure = false
    var onFailure: (() -> Void)?

    /// A nil file gives previews and tests a session without disk history.
    init(file: URL?) {
        self.file = file
        guard let file else { return }
        do {
            state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            needsMigration = true
        } catch {
            // A damaged or unreadable preference must never trigger a fallback
            // to a different notebook from the system's recent documents.
            state.enabled = false
        }
    }

    var enabled: Bool {
        get { state.enabled }
        set {
            state.enabled = newValue
            if !newValue { state.location = nil }
            store()
        }
    }

    func forget() {
        state.location = nil
        store()
    }

    /// Explicit opens take precedence, including a failed Finder request.
    func skipLaunch() { attempted = true }

    func takeLast(recent: () -> URL?) -> Location? {
        guard !attempted, enabled else { return nil }
        attempted = true
        let saved = state.location
        let migrate = needsMigration
        // Consume before parsing so a bad notebook cannot trap the app in a
        // launch loop. A successful open stores a fresh location.
        guard saved != nil || migrate else { return nil }
        forget()
        if let saved { return saved }
        guard migrate, let url = recent() else { return nil }
        return Location(url: url, fileID: nil, bookmark: nil, page: 0)
    }

    func remember(_ url: URL, fileID: String, page: Int) {
        guard enabled else { return }
        state.location = Location(
            url: url, fileID: fileID,
            bookmark: try? url.bookmarkData(options: .withSecurityScope), page: page)
        store()
    }

    func updatePage(_ page: Int, in url: URL) {
        guard state.location?.url == url, state.location?.page != page else { return }
        state.location?.page = page
        store()
    }

    private func store() {
        needsMigration = false
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(state).write(to: file, options: .atomic)
            reportedFailure = false
        } catch {
            if !reportedFailure { onFailure?() }
            reportedFailure = true
        }
    }
}
