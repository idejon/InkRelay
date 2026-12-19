import SwiftUI

struct FormattingBar: View {
    @ObservedObject var writing: WritingSession
    var body: some View {
        TypeControls(
            session: writing, style: writing.current, list: writing.list, overflows: writing.overflows)
    }
}

struct TypeControls: View {
    let session: WritingSession?
    var style: TypeRun = .body()
    var list: ListKind?
    var overflows = false

    private func tool(_ icon: String, _ label: String, _ active: Bool = false, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28)
                .foregroundStyle(active ? Color.lagoon : Color.primary)
                .background(
                    active ? Color.lagoon.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 6)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private var typeface: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(["Title", "Heading", "Body", "Caption"], id: \.self) { label in
                    Button(label) {
                        session?.change {
                            $0.size = ["Title": 24, "Heading": 18, "Body": 14, "Caption": 11][label] ?? 14
                            $0.bold = label == "Title" || label == "Heading"
                        }
                    }
                }
            } label: {
                Image(systemName: "textformat.size")
            }
            .frame(width: 48).help("Text style")
            Menu {
                ForEach(TypeRun.families, id: \.self) { family in
                    Button(family) { session?.change { $0.family = family } }
                }
            } label: {
                Text(style.family).lineLimit(1)
            }.frame(width: 126).help("Font")
            HStack(spacing: 1) {
                tool("minus", "Smaller text") { session?.change { $0.size = max(8, $0.size - 1) } }
                Menu {
                    ForEach([9, 10, 11, 12, 14, 16, 18, 20, 24, 28, 32, 36], id: \.self) { size in
                        Button("\(size) pt") { session?.change { $0.size = Double(size) } }
                    }
                } label: {
                    Text("\(Int(style.size))").monospacedDigit()
                }
                .frame(width: 42).menuStyle(.borderlessButton).help("Font size")
                tool("plus", "Larger text") { session?.change { $0.size = min(48, $0.size + 1) } }
            }
            Menu {
                Button("Black") { session?.change { $0.gray = 0 } }
                Button("Charcoal") { session?.change { $0.gray = 0.27 } }
                Button("Gray") { session?.change { $0.gray = 0.52 } }
            } label: {
                Image(systemName: "circle.fill").renderingMode(.original).foregroundStyle(
                    Color(white: style.gray)
                ).font(.system(size: 15))
            }
            .frame(width: 36).menuStyle(.borderlessButton).tint(Color(white: style.gray)).help("Ink tone")
        }
    }

    private var emphasis: some View {
        HStack(spacing: 2) {
            tool("bold", "Bold  ⌘B", style.bold) {
                let on = !style.bold
                session?.change { $0.bold = on }
            }
            tool("italic", "Italic  ⌘I", style.italic) {
                let on = !style.italic
                session?.change { $0.italic = on }
            }
            tool("underline", "Underline  ⌘U", style.underline) {
                let on = !style.underline
                session?.change { $0.underline = on }
            }
            tool("strikethrough", "Strikethrough", style.strike) {
                let on = !style.strike
                session?.change { $0.strike = on }
            }
        }
    }

    private var paragraphs: some View {
        HStack(spacing: 2) {
            ForEach(ListKind.allCases, id: \.self) { kind in
                tool(kind.icon, kind.rawValue, list == kind) { session?.lines(.list(kind)) }
            }
            tool("checkmark.square", "Check or uncheck item") { session?.lines(.check) }
            Divider().padding(.horizontal, 4)
            tool("decrease.indent", "Outdent  ⇧Tab") { session?.lines(.outdent) }
            tool("increase.indent", "Indent  Tab") { session?.lines(.indent) }
            Menu {
                Button("Align Left") { session?.change(paragraph: true) { $0.alignment = 0 } }
                Button("Center") { session?.change(paragraph: true) { $0.alignment = 2 } }
                Button("Align Right") { session?.change(paragraph: true) { $0.alignment = 1 } }
            } label: {
                Image(
                    systemName: style.alignment == 2
                        ? "text.aligncenter" : style.alignment == 1 ? "text.alignright" : "text.alignleft")
            }.menuStyle(.borderlessButton).frame(width: 40).help("Paragraph alignment")
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            typeface
            Divider()
            emphasis
            Divider()
            paragraphs
            Spacer(minLength: 3)
            if let session {
                if overflows {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(
                        "Text extends below this page")
                }
                Button("Cancel") { session.cancel?() }.buttonStyle(.plain)
                Button("Done") { session.finish?() }.buttonStyle(.borderedProminent).help(
                    "Finish editing  ⌘Return")
            }
        }
        .frame(height: 28).padding(.vertical, 8).padding(.horizontal, 16)
        .disabled(session == nil)
    }
}
