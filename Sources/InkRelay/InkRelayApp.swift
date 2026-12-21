import SwiftUI

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    let workspace = Workspace(
        startupFile: URL.applicationSupportDirectory.appending(path: "InkRelay/Startup.json"))
    private lazy var about: NSPanel = {
        let panel = NSPanel(contentViewController: NSHostingController(rootView: AboutView()))
        panel.styleMask = [.titled, .closable, .fullSizeContentView]
        panel.title = "About InkRelay"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.center()
        return panel
    }()

    func showAbout() {
        about.makeKeyAndOrderFront(nil)
    }
    private var keys: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // The Edit menu's Undo belongs to the window and knows nothing of page
        // changes. Every other key, and these two anywhere else, pass through.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let command = Workspace.HistoryCommand(event), self.workspace.perform(command)
            else { return event }
            return nil
        }
        // Give SwiftUI a turn to deliver a launch URL before considering history.
        DispatchQueue.main.async { [weak self] in
            self?.workspace.restoreAtLaunch { NSDocumentController.shared.recentDocumentURLs.first }
            self?.workspace.tidy()
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard workspace.discard() else { return .terminateCancel }
        workspace.clearRecovery()
        return .terminateNow
    }
}

@main
struct InkRelayApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body: some Scene {
        Window("InkRelay", id: "editor") {
            Editor(model: delegate.workspace)
                .onDisappear { delegate.workspace.autosaveNow() }
                .onOpenURL { delegate.workspace.open($0) }
        }
        .defaultSize(width: 1200, height: 840)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About InkRelay") { delegate.showAbout() }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Meeting") { delegate.workspace.newMeeting() }.keyboardShortcut("n")
                Button("Add Page") { delegate.workspace.addPage() }.keyboardShortcut(
                    "n", modifiers: [.command, .shift])
                Button("Open Notebook…") { delegate.workspace.choose() }.keyboardShortcut("o")
                RecentNotebooks(model: delegate.workspace)
            }
            CommandGroup(after: .newItem) {
                Divider()
                Button("Choose Supernote Folder…") { delegate.workspace.chooseNoteFolder() }
                Button("Forget Supernote Folder") { delegate.workspace.forgetNoteFolder() }
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Find in Notebook…") { delegate.workspace.search() }.keyboardShortcut("f")
            }
            CommandMenu("Page") { PageActions(model: delegate.workspace) }
            CommandGroup(after: .toolbar) {
                Button("Toggle Pages") { delegate.workspace.viewport.showsPages.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                Divider()
                Button("Zoom In") { delegate.workspace.viewport.step(1) }.keyboardShortcut("+")
                Button("Zoom Out") { delegate.workspace.viewport.step(-1) }.keyboardShortcut("-")
                Button("Fit Page") { delegate.workspace.viewport.zoom = .page }.keyboardShortcut("0")
                Button("Fit Width") { delegate.workspace.viewport.zoom = .width }.keyboardShortcut("1")
                Button("Writing Zoom") { delegate.workspace.viewport.zoom = .writing }.keyboardShortcut("2")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { delegate.workspace.save() }.keyboardShortcut("s")
                Button("Export Copy…") { delegate.workspace.export() }.keyboardShortcut(
                    "s", modifiers: [.shift, .command])
                Divider()
                Button("Browse Backups & Drafts…") { delegate.workspace.showingArchive = true }
                Button("Show Backups in Finder") {
                    let folder = delegate.workspace.backups
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(folder)
                }
            }
        }
        Settings {
            SavingSettings(autosave: delegate.workspace.autosave, workspace: delegate.workspace)
        }
    }
}

struct AboutView: View {
    static func versionLabel(_ info: [String: Any]) -> String {
        guard let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty else {
            return "Development build"
        }
        return "Version " + version
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 90, height: 90)
            Text("InkRelay").font(.title2.bold())
            Text(Self.versionLabel(Bundle.main.infoDictionary ?? [:])).foregroundStyle(.secondary)
            Text("Copyright © 2026 Jon Ide").font(.callout)
            Link(
                "Source and credits",
                destination: URL(string: "https://github.com/idejon/InkRelay#credits-and-license")!)
        }.padding(28).frame(width: 340)
    }
}
