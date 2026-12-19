import MantaKit
import SwiftUI

struct PaperView: View {
    @ObservedObject var model: Workspace
    @GestureState private var drag: CGRect?
    @Environment(\.colorScheme) var scheme

    var body: some View {
        GeometryReader { area in
            let scale =
                max(0.01, min((area.size.width - 54) / 1920, (area.size.height - 48) / 2560)) * model.zoom
            if let image = model.image {
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        Image(decorative: image, scale: 1).resizable().interpolation(.high)
                            .frame(width: 1920 * scale, height: 2560 * scale)
                            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                        if model.tool == .text, let page = model.page {
                            ForEach(page.boxes) { box in
                                if model.boxID != box.id {
                                    overlay(box.region.rect, scale, .lagoon, active: false)
                                }
                            }
                        }
                        if let selection = model.selection { overlay(selection.rect, scale, .lagoon) }
                        if let destination = model.destination { overlay(destination.rect, scale, .orange) }
                        if let drag { overlay(drag, 1, .lagoon) }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($drag) { value, rect, _ in
                                rect =
                                    CGRect(
                                        x: value.startLocation.x, y: value.startLocation.y,
                                        width: value.translation.width, height: value.translation.height
                                    ).standardized
                            }
                            .onEnded { value in
                                func point(_ p: CGPoint) -> CGPoint {
                                    CGPoint(x: p.x / scale, y: p.y / scale)
                                }
                                model.select(start: point(value.startLocation), end: point(value.location))
                            }
                    )
                    .padding(22)
                    .frame(minWidth: area.size.width, minHeight: area.size.height)
                }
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

struct Inspector: View {
    @ObservedObject var model: Workspace
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(model.tool.rawValue, systemImage: model.tool.icon).font(.title3.weight(.semibold))
                Text(model.tool.hint).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                switch model.tool {
                case .text: textTools
                case .ink: inkTools
                case .recognize: recognitionTools
                }
                if model.selection != nil {
                    Button("Clear Selection") { if model.leaveDraft() { model.clear() } }
                        .buttonStyle(.link)
                }
                if model.copyOnly {
                    Label("Export only", systemImage: "doc.on.doc").font(.headline)
                    Text("New boxes and ink edits must be exported to a separate test notebook.")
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

    @ViewBuilder var textTools: some View {
        if model.selection != nil {
            Text(model.boxID == nil ? "New line • experimental" : "Edit line").font(.headline)
            field
            Text("One line per box. Applying replaces the pixels inside its bounds.")
                .font(.callout).foregroundStyle(.secondary)
            Button(action: model.applyText) { Text("Apply Text").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).disabled(!model.hasDraft || model.draft.isEmpty)
        } else if !model.draft.isEmpty {
            Text("Click blank space for the transcript.").font(.headline)
            field
        } else {
            Text("Text on this page").font(.headline)
            if let page = model.page, !page.boxes.isEmpty {
                ForEach(page.boxes) { box in
                    Button {
                        let p = CGPoint(x: box.region.rect.midX, y: box.region.rect.midY)
                        model.select(start: p, end: p)
                    } label: {
                        HStack {
                            Text(box.text).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }.padding(10).background(
                            .quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain)
                }
            } else {
                Text("No active text boxes. Drag a wide, shallow rectangle on blank paper to create one.")
                    .foregroundStyle(.secondary)
            }
        }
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
        Label("Flattened copy", systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(
            .orange)
        Text("Edited pages lose individual stroke erasing. Pages with native text are protected.")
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
