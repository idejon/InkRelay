import SwiftUI

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    let workspace = Workspace()
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        workspace.discard() ? .terminateNow : .terminateCancel
    }
}

@main
struct InkRelayApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Window("InkRelay", id: "editor") {
            Editor(model: delegate.workspace)
                .onOpenURL { delegate.workspace.open($0) }
        }
        .defaultSize(width: 1200, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Notebook…") { delegate.workspace.choose() }.keyboardShortcut("o")
            }
            CommandGroup(after: .newItem) {
                Divider()
                Button("Choose Supernote Folder…") { delegate.workspace.chooseNoteFolder() }
                Button("Forget Supernote Folder") { delegate.workspace.forgetNoteFolder() }
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { delegate.workspace.save() }.keyboardShortcut("s")
                Button("Export Copy…") { delegate.workspace.export() }.keyboardShortcut(
                    "s", modifiers: [.shift, .command])
                Button("Show Backups") {
                    let folder = delegate.workspace.backups
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                }
            }
        }
    }
}
