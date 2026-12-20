import AppKit

extension Workspace {
    func prepareFolder(for panel: NSSavePanel) -> Bool {
        do {
            let destination = try folderAccess.destination(
                discover: { NotebookDirectory.resolve(for: self.source) },
                ask: {
                    let alert = NSAlert()
                    alert.messageText = "Use your Supernote Note folder?"
                    alert.informativeText = """
                        InkRelay can look in Supernote Partner’s protected folder so Open and Export Copy start with your notebooks. It reads the notebook you open and writes changes when you save or export.

                        macOS may ask for access to other apps’ data. You can open individual files instead and change this choice later in the File menu.
                        """
                    alert.addButton(withTitle: "Use Note Folder")
                    alert.addButton(withTitle: "Individual Files Only")
                    alert.addButton(withTitle: "Cancel")
                    switch alert.runModal() {
                    case .alertFirstButtonReturn: return .useFolder
                    case .alertSecondButtonReturn: return .individualFiles
                    default: return .cancel
                    }
                },
                select: { self.pickNoteFolder() })
            switch destination {
            case .folder(let url): panel.directoryURL = url
            case .individualFiles: break
            case .cancel: return false
            }
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    private func pickNoteFolder() -> URL? {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = false
        picker.allowsMultipleSelection = false
        picker.title = "Choose Supernote Folder"
        picker.prompt = "Use Note Folder"
        picker.message = """
            Select the Note folder inside Supernote to remember it for Open and Export Copy. You can drag the folder here from Finder.
            """
        if let source { picker.directoryURL = source.deletingLastPathComponent() }
        return picker.runModal() == .OK ? picker.url : nil
    }

    func chooseNoteFolder() {
        guard let url = pickNoteFolder() else { return }
        do {
            try folderAccess.remember(url)
            message = "Open and Export Copy will start in the selected Supernote Note folder."
        } catch { message = error.localizedDescription }
    }

    func forgetNoteFolder() {
        folderAccess.forget()
        message =
            "InkRelay will use individual files. This clears the saved folder and last notebook location. Your files and macOS privacy settings stay unchanged."
        launchHistory.forget()
    }
}
