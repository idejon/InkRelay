import Foundation

/// Locate Partner's Note folder without persisting a username or account ID.
enum NotebookDirectory {
    static func resolve(
        for source: URL? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let files = FileManager.default
        let support = home.appending(
            path: "Library/Containers/com.ratta.supernote/Data/Library/Application Support",
            directoryHint: .isDirectory)

        // A user-selected notebook also gives us the right account when
        // Partner has several accounts, a custom root or restricted parents.
        if let source {
            var folder = source.deletingLastPathComponent().standardizedFileURL
            while folder.path != "/" {
                let parent = folder.deletingLastPathComponent()
                if folder.lastPathComponent == "Note", parent.lastPathComponent == "Supernote",
                    files.isReadableFile(atPath: folder.path)
                {
                    return folder
                }
                guard parent.path != folder.path else { break }
                folder = parent
            }
        }

        func children(_ directory: URL) -> [URL] {
            (try? files.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
            )) ?? []
        }

        // Inspect only the two levels above Supernote/Note. Never enumerate the notes.
        var match: URL?
        for root in children(support) where root.lastPathComponent.hasPrefix("com.ratta.") {
            for account in children(root) {
                let notes = account.appending(path: "Supernote/Note", directoryHint: .isDirectory)
                guard (try? notes.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                    files.isReadableFile(atPath: notes.path)
                else { continue }
                // Leave the standard macOS panel location alone if the account is ambiguous.
                guard match == nil else { return nil }
                match = notes
            }
        }
        return match
    }
}
