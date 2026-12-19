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
                    if let session = model.writing {
                        FormattingBar(writing: session)
                    } else {
                        TypeControls(session: nil)
                    }
                    Divider()
                }
                HStack(spacing: 0) {
                    sidebar.frame(width: 156)
                    Divider()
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
        .tint(.lagoon)
        .navigationTitle(model.source?.lastPathComponent ?? (model.meeting ? "Meeting notes" : "InkRelay"))
        .onReceive(clock) { _ in model.observeFile() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        }
        .alert(
            "InkRelay",
            isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })
        ) {
            Button("OK") { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }
    private var controls: some View {
        HStack(spacing: 14) {
            Button(action: model.choose) { Label("Open", systemImage: "folder") }
            Button(action: model.addPage) { Image(systemName: "plus.rectangle.on.rectangle") }.help(
                "Add blank page  ⇧⌘N")
            Divider().frame(height: 20)
            Button(action: model.undo) { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo).help("Undo applied edit")
            Button(action: model.redo) { Image(systemName: "arrow.uturn.forward") }
                .disabled(!model.canRedo).help("Redo applied edit")
            Spacer()
            Picker("Tool", selection: Binding(get: { model.tool }, set: { value in model.switchTo(value) })) {
                ForEach(Tool.allCases, id: \.self) { tool in
                    Label(tool.rawValue, systemImage: tool.icon).tag(tool)
                }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 300)
            Spacer()
            Button("Export Copy…", action: model.export).disabled(model.hasDraft && model.writing == nil)
            Button(model.copyOnly && !model.meeting ? "Save Copy…" : "Save", action: model.save).buttonStyle(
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
                                }.buttonStyle(.plain).id(i)
                            }
                        }
                    }.padding(.bottom, 12)
                }.onChange(of: model.number) { _, n in scroll.scrollTo(n, anchor: .center) }
            }
        }.background(.quaternary.opacity(0.35))
    }
    private var statusBar: some View {
        HStack(spacing: 12) {
            Circle().fill(model.conflict || model.changed || model.hasDraft ? .orange : Color.lagoon).frame(
                width: 7, height: 7)
            Text(
                model.conflict
                    ? "File changed on disk • export your edits or reload"
                    : model.writing != nil
                        ? "Return continues a list  ·  Tab indents  ·  ⌘Return finishes"
                        : model.tool == .text && !model.changed && model.draft.isEmpty
                            ? "Click to type  ·  Drag to set text width" : model.status
            )
            .lineLimit(1)
            if model.conflict, let url = model.source {
                Button("Reload") { model.open(url, reload: true) }
            }
            Spacer()
            Text(model.page?.title ?? "").foregroundStyle(.secondary)
            Divider().frame(height: 14)
            Button {
                model.navigate(model.number - 1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(model.number == 0)
            Text("\(model.number+1) / \(model.count)").monospacedDigit()
            Button {
                model.navigate(model.number + 1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(model.number + 1 >= model.count)
            Divider().frame(height: 14)
            Button {
                model.zoom = max(1, model.zoom - 0.25)
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            Button(model.zoom == 1 ? "Fit" : "\(Int(model.zoom*100))%") { model.zoom = 1 }
            Button {
                model.zoom = min(4, model.zoom + 0.25)
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
        }.font(.callout).buttonStyle(.plain).padding(.horizontal, 16).frame(height: 35)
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
            Text("Take meeting notes or open a Supernote Manta notebook.")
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
            .task(id: revision) { preview = await Self.small(note, index) }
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
