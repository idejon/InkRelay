import MantaKit
import SwiftUI

struct PaperView: View {
    @ObservedObject var model: Workspace
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag: CGRect?
    @State private var placement: TextPlacement?
    @Environment(\.colorScheme) var scheme

    var body: some View {
        GeometryReader { area in
            let scale = model.viewport.scale(in: area.size, pinch: pinch)
            if let image = model.writingPaper ?? model.image {
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high)
                            .frame(
                                width: CGFloat(Canvas.width) * scale, height: CGFloat(Canvas.height) * scale
                            )
                            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                        if model.tool != .text, let selection = model.selection {
                            overlay(selection.rect, scale, .lagoon)
                        }
                        if let destination = model.destination { overlay(destination.rect, scale, .orange) }
                        if model.tool != .text, !model.inkProtected, let drag { overlay(drag, 1, .lagoon) }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($drag) { value, rect, _ in
                                guard value.startLocation.x.isFinite, value.startLocation.y.isFinite,
                                    value.translation.width.isFinite, value.translation.height.isFinite
                                else {
                                    rect = nil
                                    return
                                }
                                rect =
                                    CGRect(
                                        x: value.startLocation.x, y: value.startLocation.y,
                                        width: value.translation.width, height: value.translation.height
                                    ).standardized
                            }
                            .onEnded { value in
                                guard !model.movingText else { return }
                                func point(_ p: CGPoint) -> CGPoint {
                                    CGPoint(x: p.x / scale, y: p.y / scale)
                                }
                                model.select(start: point(value.startLocation), end: point(value.location))
                            }
                    )
                    .contextMenu { PageActions(model: model, target: model.number) }
                    .overlay(alignment: .topLeading) {
                        if let writing = model.writing {
                            PageWriter(
                                writing: writing, scale: scale, moving: model.movingText, placement: placement
                            )
                            .id(ObjectIdentifier(writing))
                            .allowsHitTesting(
                                !model.movingText && (!model.draft.isEmpty || model.boxID != nil))
                        }
                    }
                    .overlay {
                        if model.movingText, let writing = model.writing {
                            MoveSurface(
                                session: writing, scale: scale, preview: $placement, drop: model.dropText
                            )
                            .onDisappear { placement = nil }
                        }
                    }
                    .padding(PageViewport.margin)
                    .frame(minWidth: area.size.width, minHeight: area.size.height)
                }
                .id(model.number)
                .onChange(of: area.size, initial: true) { _, size in
                    if model.viewport.size != size { model.viewport.size = size }
                }
                .simultaneousGesture(
                    MagnifyGesture()
                        .updating($pinch) { value, state, _ in state = value.magnification }
                        .onEnded { model.viewport.magnify($0.magnification) }
                )
            } else {
                ContentUnavailableView(
                    "Page unavailable", systemImage: "doc.badge.ellipsis",
                    description: Text(model.pageError ?? "")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.background(scheme == .dark ? Color.black.opacity(0.28) : Color(red: 0.91, green: 0.925, blue: 0.93))
    }

    private func overlay(_ rect: CGRect, _ scale: CGFloat, _ color: Color, active: Bool = true) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(color.opacity(active ? 0.12 : 0.025))
            .overlay(
                RoundedRectangle(cornerRadius: 3).stroke(
                    color, style: StrokeStyle(lineWidth: active ? 1.6 : 1, dash: active ? [] : [4, 3]))
            )
            .frame(width: rect.width * scale + 4, height: rect.height * scale + 4)
            .offset(x: rect.minX * scale - 2, y: rect.minY * scale - 2)
            .allowsHitTesting(false)
    }
}

private struct PageWriter: View {
    @ObservedObject var writing: WritingSession
    let scale: CGFloat
    let moving: Bool
    let placement: TextPlacement?

    var body: some View {
        let box = writing.anchor
        let width = placement?.width ?? box.width
        let height = moving ? min(writing.height, Canvas.height) : writing.displayedHeight
        let x = placement?.x ?? box.x
        let y = placement?.y ?? box.y
        InlineWriter(session: writing, scale: scale)
            .frame(width: CGFloat(box.width) * scale, height: CGFloat(writing.displayedHeight) * scale)
            .frame(width: CGFloat(width) * scale, height: CGFloat(height) * scale, alignment: .topLeading)
            .clipped()
            .overlay {
                if moving {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.lagoon.opacity(0.08))
                        .stroke(Color.lagoon, lineWidth: 2)
                        .overlay(alignment: .trailing) {
                            Image(systemName: "arrow.left.and.right")
                                .font(.caption.bold()).foregroundStyle(.white)
                                .frame(width: 24, height: 24).background(Color.lagoon, in: Circle())
                                .offset(x: 12)
                        }
                }
            }
            .offset(x: CGFloat(x) * scale, y: CGFloat(y) * scale)
    }
}

struct Inspector: View {
    @ObservedObject var model: Workspace
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(model.tool.rawValue, systemImage: model.tool.icon).font(.title3.weight(.semibold))
                if model.inkProtected {
                    Label("Ink protected", systemImage: "lock").font(.headline)
                    Text(
                        "This page contains editable text. Use your Manta to erase individual strokes, or switch to Text to edit the words."
                    )
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Switch to Text") { model.switchTo(.text) }
                } else {
                    Text(model.tool.hint).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                    Divider()
                    switch model.tool {
                    case .text: EmptyView()
                    case .ink: inkTools
                    case .recognize: recognitionTools
                    }
                }
                if model.selection != nil {
                    Button("Clear Selection") { if model.leaveDraft() { model.clear() } }
                        .buttonStyle(.link)
                }
                if model.needsInkConfirmation {
                    Label("Autosave paused", systemImage: "doc.on.doc").font(.headline)
                    Text(
                        "Choose Save to confirm the loss of stroke history, or Export Copy to keep the original."
                    )
                    .foregroundStyle(.secondary)
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }.background(.background)
    }

    private var field: some View {
        TextEditor(text: $model.draft)
            .font(.body).scrollContentBackground(.hidden)
            .padding(6).frame(height: 100)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(.secondary.opacity(0.3)))
            .accessibilityLabel("Text draft")
    }

    @ViewBuilder var recognitionTools: some View {
        Text("On-device recognition").font(.headline)
        Text("Review the result before placing it on a blank line. Handwriting accuracy varies.")
            .foregroundStyle(.secondary)
        if model.reading { ProgressView().controlSize(.small) }
        if model.selection != nil && !model.reading {
            field
            Button("Place as Text", action: model.placeRecognized).disabled(model.draft.isEmpty)
            Button("Copy Transcript") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.draft, forType: .string)
            }.disabled(model.draft.isEmpty)
        }
    }
    @ViewBuilder var inkTools: some View {
        Label("Flattened ink", systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(
            .orange)
        Text("Saving an ink edit removes individual stroke erasing for the entire page.")
            .foregroundStyle(.secondary)
        if let selection = model.selection {
            if let destination = model.destination {
                HStack {
                    Button("Move") {
                        model.apply(.transfer(selection, x: destination.x, y: destination.y, copy: false))
                    }
                    Button("Duplicate") {
                        model.apply(.transfer(selection, x: destination.x, y: destination.y, copy: true))
                    }
                }
            }
            Button("Erase Selection", role: .destructive) { model.apply(.erase(selection)) }
        }
    }
}
