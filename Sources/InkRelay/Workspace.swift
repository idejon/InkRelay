import CoreML
import MantaKit
import SwiftUI
import UniformTypeIdentifiers
import Vision

enum Tool: String, CaseIterable {
    case text = "Text"
    case ink = "Ink"
    case recognize = "Recognize"
    var icon: String {
        switch self {
        case .text: "textformat"
        case .ink: "selection.pin.in.out"
        case .recognize: "text.viewfinder"
        }
    }
    var hint: String {
        switch self {
        case .text: "Click a text box, or click blank space to add a line."
        case .ink: "Drag around main-layer ink. Click a destination to move or copy."
        case .recognize: "Drag around handwriting to read it with Apple Vision."
        }
    }
}

@MainActor
final class Workspace: ObservableObject {
    struct Snapshot {
        var note: Notebook
        var copyOnly: Bool { note.requiresExport }
        var flattened = false
    }

    @Published private(set) var source: URL?
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var page: Page?
    @Published private(set) var number = 0
    @Published private(set) var image: CGImage?
    @Published var tool: Tool = .text
    @Published var selection: Region?
    @Published var destination: Region?
    @Published var boxID: Int?
    @Published var draft = ""
    @Published var message: String?
    @Published var status = "Ready"
    @Published var conflict = false
    @Published var reading = false
    @Published var revision = 0
    @Published var pageError: String?
    @Published var zoom = 1.0
    private var base: Notebook?
    private var undoStack = [Snapshot]()
    private var redoStack = [Snapshot]()
    private var recognition: Task<Void, Never>?
    private var observedDate: Date?
    private var recognizedLine = false
    var count: Int { snapshot?.note.pageCount ?? 0 }
    var changed: Bool { snapshot?.note.bytes != base?.bytes }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var copyOnly: Bool { snapshot?.copyOnly ?? false }
    var hasDraft: Bool {
        if let boxID { return draft != page?.boxes.first(where: { $0.id == boxID })?.text }
        return !draft.isEmpty
    }
    var safeToClose: Bool { !changed && !hasDraft }
    var backups: URL {
        URL.applicationSupportDirectory.appending(path: "InkRelay/Backups", directoryHint: .isDirectory)
    }

    func confirm(_ title: String, _ detail: String, _ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
    func discard() -> Bool {
        safeToClose
            || confirm("Discard unsaved changes?", "Save or export first to keep your edits.", "Discard")
    }
    func choose() {
        let panel = NSOpenPanel()
        if let folder = NotebookDirectory.resolve(for: source) { panel.directoryURL = folder }
        panel.allowedContentTypes = [UTType(filenameExtension: "note") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func open(_ url: URL, reload: Bool = false, addToRecents: Bool = true) {
        guard discard() else { return }
        do {
            let doc = try Storage.read(url)
            source = url
            base = doc
            snapshot = Snapshot(note: doc)
            observedDate = date(url)
            undoStack = []
            redoStack = []
            conflict = false
            status = reload ? "Reloaded from disk" : "Watching local file"
            revision += 1
            show(reload ? min(number, doc.pageCount - 1) : 0)
            if addToRecents { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
        } catch { message = error.localizedDescription }
    }

    func navigate(_ index: Int) {
        guard (0..<count).contains(index), index != number, leaveDraft() else { return }
        show(index)
    }
    private func show(_ index: Int) {
        clear()
        number = index
        pageError = nil
        do {
            page = try snapshot?.note.page(index)
            image = try snapshot?.note.image(index)
        } catch {
            page = nil
            image = nil
            pageError = error.localizedDescription
        }
    }
    func leaveDraft() -> Bool {
        !hasDraft
            || confirm(
                "Discard this text draft?", "Apply the line first to keep it in your notebook.", "Discard")
    }
    func clear() {
        recognition?.cancel()
        reading = false
        selection = nil
        destination = nil
        boxID = nil
        draft = ""
        recognizedLine = false
    }
    func switchTo(_ value: Tool) {
        guard value != tool, leaveDraft() else { return }
        clear()
        tool = value
    }

    func select(start: CGPoint, end: CGPoint) {
        let rect = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y)
        ).integral
        let click = rect.width < 10 && rect.height < 10
        do {
            let x = max(0, Int(start.x))
            let y = max(0, Int(start.y))
            if tool == .ink, click, let selection {
                destination = try Region(x, y, selection.width, selection.height)
                return
            }
            if tool == .text, click, let box = page?.boxes.first(where: { $0.region.rect.contains(start) }) {
                if boxID == box.id { return }
                guard leaveDraft() else { return }
                clear()
                selection = box.region
                boxID = box.id
                draft = box.text
                return
            }
            guard !click || tool == .text else { return }
            let keep = recognizedLine && tool == .text
            if !keep && !leaveDraft() { return }
            let prior = keep ? draft : ""
            clear()
            if click {
                selection = try Region(x, min(Canvas.height - 64, y), min(1100, Canvas.width - x), 64)
            } else {
                selection = try Region(Int(rect.minX), Int(rect.minY), Int(rect.width), Int(rect.height))
            }
            draft = prior
            if tool == .recognize { recognize() }
        } catch { message = error.localizedDescription }
    }

    private func recognize() {
        guard let selection, let note = snapshot?.note else { return }
        reading = true
        recognition = Task {
            do {
                let text = try await Self.readSelection(note, number, selection)
                guard !Task.isCancelled else { return }
                reading = false
                draft = text
                if text.isEmpty { status = "No text found. Try a tighter selection." }
            } catch {
                guard !Task.isCancelled else { return }
                reading = false
                message = error.localizedDescription
            }
        }
    }
    nonisolated static func readSelection(_ note: Notebook, _ index: Int, _ area: Region) async throws
        -> String
    {
        guard let crop = try note.image(index, includePaper: false).cropping(to: area.rect) else {
            throw NoteError.invalid("Select a larger area.")
        }
        // Provide a tightly packed RGB surface even when the selection is
        // a slice of a much wider grayscale page.
        guard
            let surface = CGContext(
                data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw NoteError.invalid("Unable to create a recognition surface.") }
        surface.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        guard let input = surface.makeImage() else { throw NoteError.invalid("Empty recognition input.") }
        for attempt in 0..<4 {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = attempt >= 2 ? .fast : .accurate
            request.usesLanguageCorrection = true
            if attempt == 3 {
                request.revision = VNRecognizeTextRequestRevision1
                request.recognitionLanguages = ["en-US"]
                request.usesLanguageCorrection = false
            }
            if attempt > 0 {
                for device in MLComputeDevice.allComputeDevices {
                    if case .cpu = device { request.setComputeDevice(device, for: .main) }
                }
            }
            do {
                try VNImageRequestHandler(cgImage: input).perform([request])
                let text =
                    request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
                    ?? ""
                if !text.isEmpty || attempt == 3 { return text }
            } catch {
                if attempt == 3 {
                    throw NoteError.unsupported(
                        "Apple Vision is unavailable. Try recognition on a Mac with the required language models."
                    )
                }
            }
        }
        return ""
    }
    func placeRecognized() {
        tool = .text
        recognizedLine = true
        selection = nil
        status = "Click blank space to place the transcript"
    }
    func apply(_ edit: Edit) {
        guard let before = snapshot else { return }
        do {
            let note = try before.note.applying(edit, to: number)
            undoStack.append(before)
            trimHistory()
            redoStack = []
            snapshot = Snapshot(
                note: note,
                flattened: before.flattened || edit.flattensInk)
            refresh()
        } catch { message = error.localizedDescription }
    }
    private func trimHistory() {
        while undoStack.count > 1
            && (undoStack.count > 15 || undoStack.reduce(0, { $0 + $1.note.bytes.count }) > 192 << 20)
        {
            undoStack.removeFirst()
        }
    }
    func undo() {
        guard leaveDraft(), let last = undoStack.popLast(), let current = snapshot else { return }
        redoStack.append(current)
        snapshot = last
        refresh()
    }
    func redo() {
        guard leaveDraft(), let next = redoStack.popLast(), let current = snapshot else { return }
        undoStack.append(current)
        snapshot = next
        refresh()
    }
    private func refresh() {
        revision += 1
        status = changed ? "Unsaved changes" : "Watching local file"
        show(number)
    }
    func applyText() {
        guard let selection else { return }
        if let boxID { apply(.replace(box: boxID, text: draft)) } else { apply(.insert(selection, draft)) }
    }

    func save() {
        guard let snapshot, let source, let base, changed, !hasDraft else { return }
        if snapshot.copyOnly || conflict {
            export()
            return
        }
        guard
            confirm(
                "Save to \(source.lastPathComponent)?",
                "Finish syncing and close the notebook on your tablet first. A local backup will be kept. Test with duplicates before using important notes.",
                "Back Up & Save")
        else { return }
        do {
            try Storage.save(snapshot.note, base: base, to: source, backupFolder: backups)
            self.base = snapshot.note
            observedDate = date(source)
            undoStack = []
            redoStack = []
            clear()
            status = "Saved locally • backup created"
        } catch {
            if let noteError = error as? NoteError, noteError == .conflict { conflict = true }
            message = error.localizedDescription
        }
    }
    func export() {
        guard let snapshot, !hasDraft else { return }
        if snapshot.flattened
            && !confirm(
                "Export a flattened copy?",
                "Edited ink pages lose their stroke history and individual stroke erasing. The source stays unchanged.",
                "Export Copy")
        {
            return
        }
        let panel = NSSavePanel()
        if let folder = NotebookDirectory.resolve(for: source) { panel.directoryURL = folder }
        panel.nameFieldStringValue =
            (source?.deletingPathExtension().lastPathComponent ?? "Notebook") + " – Edited.note"
        panel.message = "Choose a new filename. This creates a separate notebook with a new ID."
        if panel.runModal() == .OK, let url = panel.url {
            do {
                guard url.pathExtension.lowercased() == "note" else {
                    throw NoteError.invalid("Use the .note extension.")
                }
                try Storage.export(snapshot.note, to: url)
                status = "Exported a copy • original unchanged"
            } catch { message = error.localizedDescription }
        }
    }
    private func date(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
    }
    func observeFile() {
        guard let source, let base, !conflict else { return }
        let last = date(source)
        guard last != observedDate else { return }
        guard let latest = try? Storage.read(source) else {
            status = "Waiting for a readable file"
            return
        }
        if latest.bytes == base.bytes {
            observedDate = last
            return
        }
        guard safeToClose, !reading else {
            conflict = true
            return
        }
        open(source, reload: true, addToRecents: false)
    }
}
