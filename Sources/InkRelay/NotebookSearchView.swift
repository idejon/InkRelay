import MantaKit
import SwiftUI

struct NotebookSearchView: View {
    @ObservedObject var model: Workspace
    @State private var query = ""
    @State private var matches = [TextMatch]()
    @State private var searching = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find typed text in this notebook", text: $query)
                    .focused($focused).textFieldStyle(.plain)
                    .onSubmit { if let first = matches.first { model.showMatch(first) } }
                if searching { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding([.horizontal, .top])
            Divider()
            if matches.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "Find in Notebook" : searching ? "Searching…" : "No Matches",
                    systemImage: "text.magnifyingglass",
                    description: Text("Search typed notes across pages. Handwriting is excluded."))
            } else {
                List(matches) { match in
                    Button {
                        model.showMatch(match)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("Page \(match.page+1)").monospacedDigit().foregroundStyle(.secondary)
                            Text(match.preview).lineLimit(2)
                            Spacer()
                        }.contentShape(Rectangle()).padding(.vertical, 4)
                    }.buttonStyle(.plain)
                }
                Text(
                    matches.count == 500
                        ? "First 500 matching blocks"
                        : "\(matches.count) matching text \(matches.count == 1 ? "block" : "blocks")"
                ).font(.caption).foregroundStyle(.secondary).padding(.bottom, 10)
            }
        }
        .frame(width: 540, height: 390)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(Color.lagoon)
        .onAppear { focused = true }
        .task(id: query) {
            matches = []
            searching = !query.isEmpty
            guard !query.isEmpty, let note = model.snapshot?.note else { return }
            do {
                try await Task.sleep(for: .milliseconds(160))
                let results = try await note.findText(query)
                try Task.checkCancellation()
                matches = results
                searching = false
            } catch { if !Task.isCancelled { searching = false } }
        }
    }
}
