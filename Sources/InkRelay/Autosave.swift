import CryptoKit
import SwiftUI

/// One pending save per document. Continuous typing does not push the deadline back.
@MainActor
final class Autosave: ObservableObject {
    static let intervals = [5, 15, 30, 60, 120, 300]
    private static let enabledKey = "autosave.enabled"
    private static let intervalKey = "autosave.seconds"
    private let defaults: UserDefaults
    private var timer: Task<Void, Never>?
    private let delay: (Int) -> Duration
    var preferencesChanged: (() -> Void)?

    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.enabledKey)
            preferencesChanged?()
        }
    }
    @Published var seconds: Int {
        didSet {
            defaults.set(seconds, forKey: Self.intervalKey)
            preferencesChanged?()
        }
    }

    init(defaults: UserDefaults, delay: @escaping (Int) -> Duration = { .seconds($0) }) {
        self.defaults = defaults
        self.delay = delay
        enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        let saved = defaults.integer(forKey: Self.intervalKey)
        seconds = Self.intervals.contains(saved) ? saved : 30
    }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        guard enabled, timer == nil else { return }
        let wait = delay(seconds)
        timer = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.timer = nil
            action()
        }
    }

    func cancel() {
        timer?.cancel()
        timer = nil
    }

    static func label(_ value: Int) -> String {
        if value < 60 { return "\(value) seconds" }
        return value == 60 ? "1 minute" : "\(value / 60) minutes"
    }
}

struct SavingSettings: View {
    @ObservedObject var autosave: Autosave
    @ObservedObject var workspace: Workspace
    var body: some View {
        Form {
            Section {
                Toggle("Reopen the last notebook and page", isOn: $workspace.reopenLastNote)
            } header: {
                Text("On Launch")
            } footer: {
                Text("Turn this off to clear the saved location and start on the welcome screen.")
            }
            Section {
                Toggle("Continue typing on a new page", isOn: $workspace.autoContinue)
            } header: {
                Text("Writing")
            } footer: {
                Text(
                    "When you reach the bottom, insert a page with the same template. Later pages stay in order."
                )
            }
            Section {
                Toggle("Automatically save open notebooks", isOn: $autosave.enabled)
                Picker("Save changes every", selection: $autosave.seconds) {
                    ForEach(Autosave.intervals, id: \.self) { seconds in
                        Text(Autosave.label(seconds)).tag(seconds)
                    }
                }.disabled(!autosave.enabled)
            } header: {
                Text("Autosave")
            } footer: {
                Text(
                    "Save a new meeting once to choose its location. InkRelay keeps local backups and pauses if the file changes on disk or an ink edit needs confirmation."
                )
            }
            Section {
                Picker("Keep backups for", selection: $workspace.backupDays) {
                    ForEach(Housekeeping.periods, id: \.self) { days in
                        Text(Housekeeping.label(days)).tag(days)
                    }
                }
            } header: {
                Text("Backups")
            } footer: {
                Text(
                    "Older backups move to the Trash when InkRelay opens. The five most recent backups of each notebook always stay."
                )
            }
        }
        .formStyle(.grouped).frame(width: 440, height: 590)
    }
}

struct AutosaveIndicator: View {
    @ObservedObject var autosave: Autosave
    var body: some View {
        Menu {
            Toggle("Autosave", isOn: $autosave.enabled)
            Divider()
            Picker("Save changes every", selection: $autosave.seconds) {
                ForEach(Autosave.intervals, id: \.self) { seconds in
                    Text(Autosave.label(seconds)).tag(seconds)
                }
            }.pickerStyle(.inline).disabled(!autosave.enabled)
        } label: {
            Label(
                autosave.enabled ? "Autosave · " + Autosave.label(autosave.seconds) : "Autosave off",
                systemImage: autosave.enabled ? "clock.arrow.circlepath" : "clock")
        }
        .fixedSize().menuStyle(.borderlessButton).help("Configure autosave")
    }
}

/// Keep the pre-autosave file and the latest rollback point per open document.
/// Manual backups are never tracked here. Retire a superseded backup only if
/// it still matches the bytes saved at that point, even after a shorter edit.
struct AutomaticBackups {
    private var retainedFirst = false
    private var rolling: (url: URL, size: Int, digest: SHA256.Digest)?

    mutating func record(_ url: URL, previous: Data) {
        guard retainedFirst else {
            retainedFirst = true
            return
        }
        if let rolling,
            let saved = try? Data(contentsOf: rolling.url, options: .mappedIfSafe),
            saved.count == rolling.size, SHA256.hash(data: saved) == rolling.digest
        {
            try? FileManager.default.removeItem(at: rolling.url)
        }
        rolling = (url, previous.count, SHA256.hash(data: previous))
    }
}
