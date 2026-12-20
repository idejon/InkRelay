import MantaKit
import SwiftUI

/// The footer, Page menu and thumbnail menus share the same page target.
struct TemplateActions: View {
    @ObservedObject var model: Workspace
    let index: Int

    var body: some View {
        Section("Page \(index + 1)") {
            if let current = try? model.snapshot?.note.templateID(on: index),
                model.templates.contains(where: { $0.id == current })
            {
                choices(selection: current) { model.changeTemplate(on: index, to: $0) }
            } else {
                Text("Change this template on your Manta")
            }
        }
        Divider()
        Menu("New Page Template") {
            choices(selection: model.newPageTemplate.id) { model.newPageTemplate = $0 }
        }
        LoadTemplatesButton(model: model)
    }

    private func choices(selection: String, apply: @escaping (PaperTemplate) -> Void) -> some View {
        Picker(
            "Template",
            selection: Binding(
                get: { selection },
                set: { id in
                    if let choice = model.templates.first(where: { $0.id == id }) { apply(choice) }
                })
        ) {
            ForEach(model.templates) { template in
                Text(template.title).tag(template.id)
            }
        }.pickerStyle(.inline).labelsHidden()
    }
}

struct LoadTemplatesButton: View {
    let model: Workspace
    var body: some View {
        Button("Load Templates from Notebook…", systemImage: "folder", action: model.chooseTemplates)
    }
}
