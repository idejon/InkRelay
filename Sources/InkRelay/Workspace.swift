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
        case .text: "Start typing or click to place the cursor."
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
    @Published private(set) var writingPaper: CGImage?
    private var guide: WritingGuide?
    @Published var tool: Tool = .text
    @Published var selection: Region?
    @Published var destination: Region?
    @Published var boxID: Int?
    @Published var draft = ""
    @Published var writing: WritingSession?
    @Published var formattingChanged = false
    @Published var meeting = false
    @Published var message: String?
    @Published var status = "Ready"
    @Published var conflict = false
    @Published var reading = false
    @Published var revision = 0
    @Published var pageError: String?
    @Published var zoom = 1.0
    let folderAccess = FolderAccess()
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
        if formattingChanged { return true }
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
        guard prepareFolder(for: panel) else { return }
        panel.allowedContentTypes = [UTType(filenameExtension: "note") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func open(_ url: URL, reload: Bool = false, addToRecents: Bool = true) {
        guard discard() else { return }
        do {
            let doc = try Storage.read(url)
            meeting = false
            tool = .text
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

    func newMeeting() {
        guard discard() else { return }
        do {
            let fresh = try Notebook.newMeeting()
            base = fresh
            source = nil
            meeting = true
            snapshot = Snapshot(note: fresh)
            undoStack = []
            redoStack = []
            tool = .text
            conflict = false
            status = "New meeting • ready to type"
            revision += 1
            show(0)
        } catch { message = error.localizedDescription }
    }

    func addPage() {
        guard leaveDraft(), let before = snapshot else { return }
        do {
            let extended = try before.note.addingPage()
            undoStack.append(before)
            trimHistory()
            redoStack = []
            snapshot = Snapshot(note: extended, flattened: before.flattened)
            revision += 1
            tool = .text
            show(extended.pageCount - 1)
            status = "New page • ready to type"
        } catch { message = error.localizedDescription }
    }

    func navigate(_ index: Int) {
        guard (0..<count).contains(index), index != number, leaveDraft() else { return }
        show(index)
    }
    private func show(_ index: Int, ready: Bool = true) {
        clear()
        number = index
        pageError = nil
        guide = nil
        do {
            page = try snapshot?.note.page(index)
            image = try snapshot?.note.image(index)
            if let page { guide = try? snapshot?.note.writingGuide(for: page) }
            if ready { readyToType() }
        } catch {
            page = nil
            image = nil
            pageError = error.localizedDescription
        }
    }
    func leaveDraft() -> Bool {
        if writing != nil { return finishWriting() }
        return !hasDraft
            || confirm(
                "Discard this text draft?", "Apply the line first to keep it in your notebook.", "Discard")
    }
    func clear() {
        writingPaper = nil
        writing?.update = nil
        writing = nil
        formattingChanged = false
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
        readyToType()
    }

    /// Opening a page only places the caret. It never writes an empty record.
    private func readyToType(resuming previous: WritingSession? = nil) {
        guard tool == .text, writing == nil, let page, !recognizedLine else { return }
        if let previous,
            let box = page.boxes.first(where: {
                $0.region.x == previous.anchor.x && $0.region.y == previous.anchor.y
                    && $0.text == previous.content.string
            })
        {
            beginWriting(box.region, text: box.text, box: box)
            let selection = previous.view.selectedRange()
            if NSMaxRange(selection) <= box.text.utf16.count { writing?.view.setSelectedRange(selection) }
        } else if page.boxes.count == 1, let box = page.boxes.first, page.styles(for: box.id) != nil {
            // A page of typed meeting notes continues from the end of its text.
            beginWriting(box.region, text: box.text, box: box)
        } else if let start = guide?.start {
            beginWriting(start, text: "")
        }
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
            if tool == .text {
                let transcript = recognizedLine ? draft : ""
                guard recognizedLine || leaveDraft() else { return }
                clear()
                if let page, let box = page.boxes.first(where: { $0.region.rect.contains(start) }),
                    transcript.isEmpty
                {
                    beginWriting(box.region, text: box.text, box: box, point: start)
                    return
                }
                let left = min(Canvas.width - 128, Int(rect.minX))
                let rawY = max(0, Int(rect.minY))
                var top = min(Canvas.height - 100, guide?.row(at: rawY) ?? rawY)
                let available = Canvas.width - left
                let width =
                    click || rect.width < 64 ? max(128, available - 32) : min(available, Int(rect.width))
                // Snapping must not move the caret into a previous paragraph.
                if let page,
                    page.boxes.contains(where: {
                        $0.region.rect.intersects(CGRect(x: left, y: top, width: width, height: 84))
                    })
                {
                    top = min(Canvas.height - 100, rawY)
                }
                let anchor = try Region(left, top, width, 84)
                beginWriting(anchor, text: transcript)
                return
            }
            guard !click, leaveDraft() else { return }
            clear()
            selection = try Region(Int(rect.minX), Int(rect.minY), Int(rect.width), Int(rect.height))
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
        do { try commit(edit) } catch { message = error.localizedDescription }
    }

    private func commit(_ edit: Edit) throws {
        guard let before = snapshot else { return }
        let note = try before.note.applying(edit, to: number)
        undoStack.append(before)
        trimHistory()
        redoStack = []
        snapshot = Snapshot(note: note, flattened: before.flattened || edit.flattensInk)
        refresh()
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
        readyToType()
    }
    func redo() {
        guard leaveDraft(), let next = redoStack.popLast(), let current = snapshot else { return }
        undoStack.append(current)
        snapshot = next
        refresh()
        readyToType()
    }
    private func refresh() {
        revision += 1
        status = changed ? "Unsaved changes" : "Watching local file"
        show(min(number, count - 1), ready: false)
    }
    private func beginWriting(_ area: Region, text: String, box: TextBox? = nil, point: CGPoint? = nil) {
        if let box {
            do { writingPaper = try snapshot?.note.image(number, hidingText: box.id) } catch {
                message = error.localizedDescription
                return
            }
        }
        selection = area
        boxID = box?.id
        draft = text
        let session = WritingSession(
            anchor: area, text: text, size: (box?.size ?? 56) / 4,
            styles: box.flatMap { page?.styles(for: $0.id) }, position: point,
            ruleSpacing: box == nil ? guide?.spacing : nil)
        writing = session
        session.update = { [weak self, weak session] string in
            guard let self, let session, self.writing === session else { return }
            self.draft = string
            self.formattingChanged = session.changed && session.styled
        }
        session.finish = { [weak self, weak session] in
            guard let self, let session, self.finishWriting() else { return }
            self.readyToType(resuming: session)
        }
        session.cancel = { [weak self] in self?.cancelWriting() }
    }

    func cancelWriting() {
        if !hasDraft
            || confirm("Discard these edits?", "This leaves the rest of your page unchanged.", "Discard")
        {
            clear()
            readyToType()
        }
    }

    @discardableResult
    func finishWriting() -> Bool {
        guard let session = writing else { return !hasDraft }
        if !hasDraft {
            clear()
            return true
        }
        do {
            if let boxID, draft.isEmpty {
                try commit(.removeMeeting(box: boxID))
                return true
            }
            if let boxID, !session.styled, session.styleData == nil, !draft.contains("\n"),
                (try? commit(.replace(box: boxID, text: draft))) != nil
            {
                return true
            }
            let attributed =
                session.content.string == draft
                ? session.content : NSAttributedString(string: draft, attributes: session.current.attributes)
            let block = try MeetingLayout.render(attributed, at: session.anchor)
            try commit(.meeting(box: boxID, text: block))
            return writing == nil
        } catch {
            message = error.localizedDescription
            return false
        }
    }
    func applyText() { finishWriting() }

    func save() {
        let previous = writing
        defer { readyToType(resuming: previous) }
        guard finishWriting(), let snapshot else { return }
        if meeting {
            exportSnapshot()
            return
        }
        guard let source, let base, changed else { return }
        if snapshot.copyOnly || conflict {
            exportSnapshot()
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
        let previous = writing
        defer { readyToType(resuming: previous) }
        guard finishWriting() else { return }
        exportSnapshot()
    }
    private func exportSnapshot() {
        guard let snapshot else { return }
        if snapshot.flattened
            && !confirm(
                "Export a flattened copy?",
                "Edited ink pages lose their stroke history and individual stroke erasing. The source stays unchanged.",
                "Export Copy")
        {
            return
        }
        let panel = NSSavePanel()
        guard prepareFolder(for: panel) else { return }
        panel.nameFieldStringValue =
            source.map { $0.deletingPathExtension().lastPathComponent + " – Edited.note" }
            ?? "Meeting notes.note"
        panel.message = "Choose a new filename. This creates a separate notebook with a new ID."
        if panel.runModal() == .OK, let url = panel.url {
            do {
                guard url.pathExtension.lowercased() == "note" else {
                    throw NoteError.invalid("Use the .note extension.")
                }
                try Storage.export(snapshot.note, to: url)
                if meeting {
                    let saved = try Storage.read(url)
                    self.base = saved
                    self.source = url
                    self.snapshot = Snapshot(note: saved)
                    observedDate = date(url)
                    meeting = false
                    undoStack = []
                    redoStack = []
                    status = "Meeting saved"
                } else {
                    status = "Exported a copy • original unchanged"
                }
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
