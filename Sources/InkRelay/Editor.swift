import Combine
import MantaKit
import SwiftUI

extension Color {
    static let lagoon = Color(red: 0.04, green: 0.51, blue: 0.46)
}

struct Editor: View {
    @ObservedObject var model: Workspace
    let clock = Timer.publish(every: 3, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 0) {
            if model.snapshot == nil {
                Welcome(model: model)
            } else {
                controls
                Divider()
                if model.tool == .text {
                    if model.movingText {
                        HStack {
                            Image(
                                systemName: model.moveHint == nil
                                    ? "arrow.up.and.down.and.arrow.left.and.right"
                                    : "exclamationmark.triangle"
                            )
                            .foregroundStyle(model.moveHint == nil ? Color.lagoon : Color.orange)
                            Text(
                                model.moveHint
                                    ?? "Drag the text or click blank paper. Drag the right handle to resize, or draw a new area."
                            )
                            Spacer()
                            Text("Esc to cancel").foregroundStyle(.secondary)
                        }.padding(.horizontal, 18).frame(height: 44)
                    } else if let session = model.writing {
                        FormattingBar(writing: session, continuePage: model.continueOnNewPage)
                    } else {
                        TypeControls(session: nil)
                    }
                    Divider()
                }
                HStack(spacing: 0) {
                    if model.viewport.showsPages {
                        sidebar.frame(width: 156)
                        Divider()
                    }
                    PaperView(model: model)
                    if model.tool != .text {
                        Divider()
                        Inspector(model: model).frame(width: 270)
                    }
                }
                Divider()
                statusBar
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(WindowModeReader(model: model))
        .tint(.lagoon)
        .navigationTitle(model.source?.lastPathComponent ?? (model.meeting ? "Meeting notes" : "InkRelay"))
        .sheet(isPresented: $model.showingSearch) { NotebookSearchView(model: model) }
        .sheet(isPresented: $model.showingArchive) { ArchiveBrowser(model: model) }
        .onReceive(clock) { _ in model.observeFile() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
            _ in
            model.observeFile(verifyContents: true)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        }
        .alert(
            "InkRelay",
            isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })
        ) {
            if model.placementWarning {
                Button("Move Text") {
                    model.message = nil
                    model.movingText = true
                    model.moveHint = nil
                }
                Button("Keep Editing", role: .cancel) { model.message = nil }
            } else {
                Button("OK") { model.message = nil }
            }
        } message: {
            Text(model.message ?? "")
        }
    }
    private var controls: some View {
        HStack(spacing: 14) {
            Button {
                model.viewport.showsPages.toggle()
            } label: {
                Image(systemName: "sidebar.left")
            }
            .help(model.viewport.showsPages ? "Hide Pages  ⌥⌘S" : "Show Pages  ⌥⌘S")
            .accessibilityLabel(model.viewport.showsPages ? "Hide Pages" : "Show Pages")
            Button(action: model.choose) { Label("Open", systemImage: "folder") }
            Menu {
                Section("Add Page With Template") {
                    ForEach(model.templates) { template in
                        Button(template.title) { model.insertPage(at: model.count, template: template) }
                    }
                }
                Divider()
                LoadTemplatesButton(model: model)
            } label: {
                Image(systemName: "plus.rectangle.on.rectangle")
            } primaryAction: {
                model.addPage()
            }
            .fixedSize()
            .help("Add a page with \(model.newPageTemplate.title)  ⇧⌘N")
            .accessibilityLabel("Add Page")
            Divider().frame(height: 20)
            Button(action: model.undo) { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo).help("Undo  ⌘Z").accessibilityLabel("Undo")
            Button(action: model.redo) { Image(systemName: "arrow.uturn.forward") }
                .disabled(!model.canRedo).help("Redo  ⇧⌘Z").accessibilityLabel("Redo")
            if model.tool == .text {
                Button(action: model.toggleMoveText) {
                    Label(
                        model.movingText ? "Cancel Move" : "Move Text",
                        systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                }
                .disabled(!model.canMoveText)
                .help("Click typed text, then move or resize it on this page.")
            }
            Spacer()
            Picker("Tool", selection: Binding(get: { model.tool }, set: { value in model.switchTo(value) })) {
                ForEach(Tool.allCases, id: \.self) { tool in
                    Label(tool.rawValue, systemImage: tool.icon).tag(tool)
                }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 300)
            Spacer()
            Button("Export Copy…", action: model.export).disabled(model.hasDraft && model.writing == nil)
            Button(model.meeting ? "Save…" : "Save", action: model.save).buttonStyle(
                .borderedProminent
            )
            .disabled(
                (!model.changed && !model.hasDraft && !model.meeting)
                    || (model.hasDraft && model.writing == nil) || model.conflict)
        }
        .padding(.horizontal, 18).frame(height: 54)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Pages").font(.headline)
                Spacer()
                Text("\(model.count)").foregroundStyle(.secondary).monospacedDigit()
            }.padding(16)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if let note = model.snapshot?.note {
                            ForEach(0..<model.count, id: \.self) { i in
                                Button {
                                    model.navigate(i)
                                } label: {
                                    Thumbnail(
                                        note: note, index: i, revision: model.revision,
                                        selected: model.number == i,
                                        activeImage: model.number == i ? model.image : nil)
                                }.buttonStyle(.plain)
                                    .accessibilityLabel("Page \(i + 1)")
                                    .help("Page \(i + 1) • Control-click for page actions")
                                    .contextMenu { PageActions(model: model, target: i) }
                                    .id(i)
                            }
                        }
                    }.padding(.bottom, 12)
                }.onChange(of: model.number, initial: true) { _, n in scroll.scrollTo(n, anchor: .center) }
            }
        }.background(.quaternary.opacity(0.35))
    }
    private var statusBar: some View {
        HStack(spacing: 12) {
            Circle().fill(model.conflict || model.changed || model.hasDraft ? .orange : Color.lagoon).frame(
                width: 7, height: 7)
            Text(model.saveStatus).lineLimit(1).help(model.saveStatus)
            if model.conflict, let url = model.source {
                Button("Reload") { model.open(url, reload: true) }
            }
            Spacer()
            AutosaveIndicator(autosave: model.autosave)
            Divider().frame(height: 14)
            Menu {
                TemplateActions(model: model, index: model.number)
            } label: {
                Text(model.page?.title ?? "Page Template").lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Page Template")
            .accessibilityValue(model.page?.title ?? "Unavailable")
            .help("Change the background on this page or choose a template for new pages.")
            Divider().frame(height: 14)
            Button {
                model.navigate(model.number - 1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel("Previous Page").help("Previous Page  ⌥⌘←")
            .disabled(model.number == 0)
            Text("\(model.number+1) / \(model.count)").monospacedDigit()
            Button {
                model.navigate(model.number + 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .accessibilityLabel("Next Page").help("Next Page  ⌥⌘→")
            .disabled(model.number + 1 >= model.count)
            Divider().frame(height: 14)
            Button {
                model.viewport.step(-1)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }.help("Zoom Out  ⌘−").accessibilityLabel("Zoom Out")
            Menu {
                Button("Writing") { model.viewport.zoom = .writing }
                Button("Fit Page") { model.viewport.zoom = .page }
                Button("Fit Width") { model.viewport.zoom = .width }
                Divider()
                ForEach([100, 125, 150, 175, 200, 250, 300], id: \.self) { value in
                    Button("\(value)%") { model.viewport.zoom = .manual(CGFloat(value) / 100) }
                }
            } label: {
                Text(model.viewport.label).monospacedDigit()
            }.menuStyle(.borderlessButton).frame(width: 85)
                .help("Page zoom relative to Fit Page. Writing adapts to the window.")
            Button {
                model.viewport.step(1)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }.help("Zoom In  ⌘+").accessibilityLabel("Zoom In")
        }.font(.callout).buttonStyle(.plain).padding(.horizontal, 16).frame(height: 35)
    }
}

/// Reuse the same commands for the thumbnail under the pointer and the active page.
struct PageActions: View {
    @ObservedObject var model: Workspace
    var target: Int? = nil
    private var index: Int { target ?? model.number }
    var body: some View {
        Group {
            if target == nil {
                Button("Previous Page") { model.navigate(index - 1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
                    .disabled(index == 0)
                Button("Next Page") { model.navigate(index + 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
                    .disabled(index + 1 >= model.count)
                Divider()
            }
            Menu("Page Template", systemImage: "doc.text") {
                TemplateActions(model: model, index: index)
            }
            Divider()
            Button("Insert Page Before", systemImage: "rectangle.badge.plus") { model.insertPage(at: index) }
            Button("Insert Page After", systemImage: "plus.rectangle.on.rectangle") {
                model.insertPage(at: index + 1)
            }
            Divider()
            Button("Delete Page…", systemImage: "trash", role: .destructive) {
                model.requestDeletion(of: index)
            }
            .disabled(model.count <= 1)
        }.disabled(!(0..<model.count).contains(index))
    }
}

struct Welcome: View {
    @ObservedObject var model: Workspace
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "square.and.pencil").font(.system(size: 52, weight: .medium))
                .foregroundStyle(.white).frame(width: 100, height: 100)
                .background(
                    LinearGradient(
                        colors: [Color.lagoon, Color(red: 0.03, green: 0.22, blue: 0.28)],
                        startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 24))
            Text("InkRelay").font(.system(size: 38, weight: .semibold, design: .rounded))
            Text(
                model.restoreFailed
                    ? "Your last notebook couldn’t be reopened. Choose Open Notebook to locate it."
                    : "Take meeting notes or open a Supernote Manta notebook."
            )
            .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button(action: model.newMeeting) {
                Label("New Meeting", systemImage: "square.and.pencil").frame(width: 180)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            Button(action: model.choose) { Label("Open Notebook…", systemImage: "folder").frame(width: 180) }
                .controlSize(.large)
            Text("Or drop a .note file here").font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.lagoon.opacity(0.04))
    }
}

private struct Thumbnail: View {
    let note: Notebook
    let index: Int
    let revision: Int
    let selected: Bool
    let activeImage: CGImage?
    @State var preview: CGImage?
    var body: some View {
        VStack(spacing: 7) {
            Group {
                if let current = activeImage ?? preview {
                    Image(decorative: current, scale: 1).resizable()
                } else {
                    Color.white.overlay(Image(systemName: "doc").foregroundStyle(.gray))
                }
            }.frame(width: 90, height: 120).clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(
                    RoundedRectangle(cornerRadius: 3).stroke(
                        selected ? Color.lagoon : Color.gray.opacity(0.25), lineWidth: selected ? 2 : 1))
            Text("\(index+1)").font(.caption.weight(.medium)).monospacedDigit()
        }.frame(width: 126, height: 164)
            .background(
                selected ? Color.lagoon.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 10)
            )
            .task(id: revision) {
                let image = await Self.small(note, index)
                guard !Task.isCancelled else { return }
                preview = image
            }
    }
    nonisolated static func small(_ note: Notebook, _ index: Int) async -> CGImage? {
        guard !Task.isCancelled, let image = try? note.image(index),
            let ctx = CGContext(
                data: nil, width: 180, height: 240, bitsPerComponent: 8, bytesPerRow: 180,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 180, height: 240))
        return ctx.makeImage()
    }
}
