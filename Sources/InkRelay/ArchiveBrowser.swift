import MantaKit
import SwiftUI

struct ArchiveBrowser: View {
    @ObservedObject var model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var drafts = [ArchiveEntry]()
    @State private var backups = [ArchiveEntry]()
    @State private var selection: URL?
    @State private var index = 0
    @State private var notebook: Notebook?
    @State private var image: CGImage?
    @State private var warning: String?
    @State private var confirming = false

    private var selected: ArchiveEntry? {
        drafts.first { $0.id == selection } ?? backups.first { $0.id == selection }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Backups & Drafts").font(.title2.bold())
                Spacer()
                Button("Show in Finder") {
                    if let selected {
                        NSWorkspace.shared.activateFileViewerSelecting([selected.file])
                    }
                }.disabled(selected == nil)
            }.padding(18)
            Divider()
            HStack(spacing: 0) {
                List(selection: $selection) {
                    if !drafts.isEmpty { Section("Unsaved Drafts") { rows(drafts) } }
                    if !backups.isEmpty { Section("Backups") { rows(backups) } }
                }.listStyle(.sidebar).frame(width: 260)
                Divider()
                VStack(spacing: 10) {
                    if let selected {
                        if let image {
                            Image(decorative: image, scale: 1).resizable().scaledToFit()
                                .shadow(color: .black.opacity(0.14), radius: 4)
                        } else if warning == nil {
                            ProgressView()
                        }
                        if let notebook {
                            HStack {
                                Button {
                                    index -= 1
                                } label: {
                                    Image(systemName: "chevron.left")
                                }
                                .disabled(index == 0).accessibilityLabel("Previous page")
                                Text("\(index + 1) of \(notebook.pageCount)").monospacedDigit()
                                Button {
                                    index += 1
                                } label: {
                                    Image(systemName: "chevron.right")
                                }
                                .disabled(index + 1 >= notebook.pageCount).accessibilityLabel("Next page")
                            }.buttonStyle(.plain)
                        }
                        if let text = selected.draft?.text {
                            GroupBox("Unsaved text on page \((selected.draft?.page ?? 0) + 1)") {
                                ScrollView {
                                    Text(text.string.isEmpty ? "Text removed" : text.string)
                                        .textSelection(.enabled).frame(
                                            maxWidth: .infinity, alignment: .leading)
                                }.frame(height: 58)
                            }
                        }
                    } else if warning == nil {
                        ContentUnavailableView(
                            "No Backups or Drafts", systemImage: "clock.arrow.circlepath",
                            description: Text("Earlier versions appear here after you save changes."))
                    }
                    if let warning { Text(warning).foregroundStyle(.secondary) }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if let selected, selected.draft != nil {
                    Button("Discard Draft…", role: .destructive) { confirming = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Restore as New Notebook") {
                    guard let selected else { return }
                    do { try model.restoreCopy(selected, pageIndex: index) } catch {
                        warning = error.localizedDescription
                    }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(
                    notebook == nil || selected == nil || image == nil)
            }.padding(16)
        }
        .frame(width: 770, height: 580)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(Color.lagoon)
        .onAppear(perform: reload)
        .task(id: selection) {
            notebook = nil
            image = nil
            guard let selected else { return }
            warning = nil
            do {
                let note = try await Self.open(selected.file)
                try Task.checkCancellation()
                index = min(selected.draft?.page ?? 0, note.pageCount - 1)
                notebook = note
                image = try note.image(index)
            } catch {
                if !Task.isCancelled { warning = error.localizedDescription }
            }
        }
        .onChange(of: index) { _, value in
            guard let notebook else { return }
            do {
                image = try notebook.image(value)
                warning = nil
            } catch {
                image = nil
                warning = error.localizedDescription
            }
        }
        .alert("Discard this recovery draft?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Discard Draft", role: .destructive) {
                guard let selected else { return }
                do {
                    try model.recovery?.remove(selected)
                    reload()
                } catch { warning = error.localizedDescription }
            }
        } message: {
            Text("The unsaved changes will be lost. Saved notebooks and backups stay in place.")
        }
    }

    nonisolated private static func open(_ url: URL) async throws -> Notebook { try Storage.read(url) }

    private func rows(_ entries: [ArchiveEntry]) -> some View {
        ForEach(entries) { entry in
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).lineLimit(1).truncationMode(.middle)
                Text(entry.date.formatted(date: .abbreviated, time: .standard)).font(.caption)
                    .foregroundStyle(.secondary)
            }.padding(.vertical, 5).tag(entry.id)
        }
    }

    private func reload() {
        do {
            drafts = try model.recovery?.pending() ?? []
            backups = try ArchiveEntry.backups(in: model.backups)
            selection = drafts.first?.id ?? backups.first?.id
        } catch { warning = error.localizedDescription }
    }
}

struct RecentNotebooks: View {
    @ObservedObject var model: Workspace
    var body: some View {
        Menu("Open Recent") {
            let urls = NSDocumentController.shared.recentDocumentURLs.filter {
                $0.pathExtension.lowercased() == "note"
            }
            if urls.isEmpty { Text("No Recent Notebooks") }
            ForEach(urls, id: \.self) { url in
                let duplicate = urls.contains { $0 != url && $0.lastPathComponent == url.lastPathComponent }
                Button(duplicate ? (url.path as NSString).abbreviatingWithTildeInPath : url.lastPathComponent)
                {
                    model.open(url)
                }
            }
            Divider()
            Button("Clear Menu") {
                NSDocumentController.shared.clearRecentDocuments(nil)
                model.objectWillChange.send()
            }.disabled(urls.isEmpty)
        }
    }
}
