import Darwin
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
/// Manual backups are never tracked here. Retire a superseded backup only
/// while it is still the file that was there when its save returned. A backup
/// that has been edited, replaced or touched since then stays.
struct AutomaticBackups {
    /// Which file a name refers to, and when it last changed. Any write moves
    /// the modification time. The change time also moves when the file is
    /// renamed or given new attributes, and no program can set it back.
    private struct Stamp: Equatable {
        let device: Int32
        let file: UInt64
        let size: Int64
        let modified: [Int]
        let changed: [Int]

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            file = info.st_ino
            size = info.st_size
            modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
            changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        }
    }

    private var retainedFirst = false
    private var rolling: (url: URL, written: Stamp)?

    /// `size` is the length of the version that `url` now holds. A copy of
    /// any other length is not the one that was written, so it is not tracked.
    mutating func record(_ url: URL, size: Int) {
        guard retainedFirst else {
            retainedFirst = true
            return
        }
        if let rolling, Stamp(rolling.url) == rolling.written {
            try? FileManager.default.removeItem(at: rolling.url)
        }
        rolling = Stamp(url).flatMap { $0.size == Int64(size) ? (url, $0) : nil }
    }
}
