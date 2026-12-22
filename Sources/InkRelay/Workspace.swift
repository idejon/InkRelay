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
        let note: Notebook
    }

    @Published private(set) var restoreFailed = false
    @Published private(set) var source: URL?
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var page: Page?
    @Published private(set) var number = 0
    @Published private(set) var image: CGImage?
    @Published private(set) var writingPaper: CGImage?
    private var guide: WritingGuide?
    @Published private(set) var templates: [PaperTemplate] = [.white]
    @Published var newPageTemplate: PaperTemplate = .white
    @Published var tool: Tool = .text
    @Published var selection: Region?
    @Published var destination: Region?
    @Published var boxID: Int?
    @Published var draft = ""
    @Published var writing: WritingSession?
    @Published var movingText = false
    @Published var moveHint: String?
    @Published var formattingChanged = false
    @Published var meeting = false
    @Published var message: String?
    @Published var status = "Ready"
    @Published var conflict = false
    @Published var reading = false
    @Published var revision = 0
    @Published var pageError: String?
    @Published var viewport = PageViewport()
    let folderAccess: FolderAccess
    let launchHistory: LaunchHistory
    private var notebookAccess: ScopedLocation?
    @Published var reopenLastNote: Bool {
        didSet {
            launchHistory.enabled = reopenLastNote
            if reopenLastNote, let source, let base {
                launchHistory.remember(source, fileID: base.fileID, page: number)
            }
        }
    }
    private let defaults: UserDefaults
    private static let continuationKey = "writing.continuePages"
    @Published var autoContinue: Bool {
        didSet { defaults.set(autoContinue, forKey: Self.continuationKey) }
    }
    private static let backupDaysKey = "backups.keepDays"
    /// Days before a backup moves to the Trash. Zero keeps every backup.
    @Published var backupDays: Int {
        didSet { defaults.set(backupDays, forKey: Self.backupDaysKey) }
    }
    /// Tests collect retired backups here instead of filling the Trash.
    var retire: @MainActor (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
    /// The window that shows this notebook. ⌘Z asks it who has the keyboard.
    weak var window: NSWindow?
    private var base: Notebook?
    private struct HistoryEntry {
        let snapshot: Snapshot
        let page: Int
        let inversePage: Int

        init(snapshot: Snapshot, page: Int, inversePage: Int? = nil) {
            self.snapshot = snapshot
            self.page = page
            self.inversePage = inversePage ?? page
        }

        func inverse(_ current: Snapshot) -> Self {
            Self(snapshot: current, page: inversePage, inversePage: page)
        }
    }
    private var undoStack = [HistoryEntry]()
    private var redoStack = [HistoryEntry]()
    private weak var checkpointed: WritingSession?
    private var recognition: Task<Void, Never>?
    private struct FileStamp: Equatable {
        let modified: Date?
        let size: Int?
        let inode: UInt64?
    }
    private var observedDate: FileStamp?
    private var recognizedLine = false
    var count: Int { snapshot?.note.pageCount ?? 0 }
    var changed: Bool { snapshot?.note.bytes != base?.bytes }
    var canUndo: Bool { writing?.history.canUndo == true || (!hasDraft && !undoStack.isEmpty) }
    var canRedo: Bool { writing?.history.canRedo == true || (!hasDraft && !redoStack.isEmpty) }
    var inkProtected: Bool { tool == .ink && page?.boxes.isEmpty == false }
    var needsInkConfirmation: Bool { snapshot?.note.hasFlattenedInk ?? false }
    var hasDraft: Bool {
        if formattingChanged || (!draft.isEmpty && writing?.moved == true) { return true }
        if let boxID { return draft != page?.boxes.first(where: { $0.id == boxID })?.text }
        return !draft.isEmpty
    }
    var safeToClose: Bool { !changed && !hasDraft }
    @Published var showingSearch = false
    @Published var showingArchive = false
    @Published private(set) var recoveryError: String?
    let recovery: DraftStore?
    let backups: URL
    let autosave: Autosave
    private var automaticBackups = AutomaticBackups()
    @Published private(set) var autosaveError: String?

    init(
        defaults: UserDefaults = .standard, backups: URL? = nil, startupFile: URL? = nil,
        recoveryDelay: Duration = .seconds(2), delay: @escaping (Int) -> Duration = { .seconds($0) }
    ) {
        self.defaults = defaults
        autoContinue = defaults.object(forKey: Self.continuationKey) as? Bool ?? true
        let days = defaults.object(forKey: Self.backupDaysKey) as? Int ?? 30
        backupDays = Housekeeping.periods.contains(days) ? days : 30
        recovery = startupFile.map {
            DraftStore(
                root: $0.deletingLastPathComponent().appendingPathComponent("Recovery", isDirectory: true),
                delay: recoveryDelay)
        }
        folderAccess = FolderAccess(defaults: defaults)
        let history = LaunchHistory(file: startupFile)
        launchHistory = history
        reopenLastNote = history.enabled
        self.backups =
            backups
            ?? URL.applicationSupportDirectory.appending(
                path: "InkRelay/Backups", directoryHint: .isDirectory)
        autosave = Autosave(defaults: defaults, delay: delay)
        history.onFailure = { [weak self] in
            self?.message =
                "InkRelay couldn’t update its startup settings in Application Support. The previous launch preference may still be active."
        }
        autosave.preferencesChanged = { [weak self] in
            self?.autosave.cancel()
            self?.scheduleAutosave()
        }
    }

    /// Once per launch. Old backups move to the Trash, where they can still be
    /// put back. Files that an interrupted write left behind are removed.
    func tidy(now: Date = Date()) {
        recovery?.sweep(now: now)
        Housekeeping.removeAbandonedStagingFiles(in: backups, now: now)
        for backup in Housekeeping.expiredBackups(in: backups, days: backupDays, now: now) {
            try? retire(backup)
        }
    }

    func clearRecovery() {
        do {
            try recovery?.finish()
            recoveryError = nil
        } catch { recoveryError = "Couldn’t remove the local recovery draft." }
    }

    private func scheduleRecovery() {
        guard !safeToClose else {
            clearRecovery()
            return
        }
        recovery?.schedule { [weak self] in self?.checkpointDraft() }
    }

    func checkpointDraft() {
        guard let recovery, let note = snapshot?.note, !safeToClose else { return }
        if writing?.view.hasMarkedText() == true {
            scheduleRecovery()
            return
        }
        do {
            let styles = try writing.map { try TypeRun.encode($0.content) }
            let text =
                hasDraft
                ? DraftText(string: draft, styles: styles, boxID: boxID, anchor: writing?.anchor) : nil
            try recovery.checkpoint(
                note, revision: revision, title: source?.lastPathComponent ?? "Untitled meeting",
                page: number, text: text)
            recoveryError = nil
        } catch {
            recoveryError = "Local recovery unavailable • " + error.localizedDescription
        }
    }

    func restoreCopy(_ entry: ArchiveEntry, pageIndex: Int) throws {
        if entry.draft != nil {
            guard
                try recovery?.pending().contains(where: {
                    $0.id == entry.id && $0.file == entry.file && $0.date == entry.date
                }) == true
            else {
                throw NoteError.invalid("This draft changed. Reopen the browser.")
            }
        }
        var note = try Storage.read(entry.file)
        let index = entry.draft?.page ?? pageIndex
        let restoredPage = try note.renderedPage(index).page
        let text = entry.draft?.text
        let anchor = try text?.anchor()
        let box = restoredPage.boxes.first { $0.id == text?.boxID }
        if text?.boxID != nil, box == nil { throw NoteError.verification }
        if entry.draft?.flattened == true { note = note.requiringInkConfirmation() }
        guard discard() else { return }
        launchHistory.skipLaunch()
        resetAutosave()
        base = nil
        notebookAccess = nil
        source = nil
        meeting = true
        undoStack = []
        redoStack = []
        conflict = false
        resetTemplates(for: note)
        snapshot = Snapshot(note: note)
        revision += 1
        recovery?.adopt(entry, revision: revision)
        tool = .text
        show(index, ready: text == nil)
        if let text {
            if let anchor {
                beginWriting(anchor, text: text.string, box: box, recoveredStyles: text.styles)
                formattingChanged = true
            } else {
                tool = .recognize
                draft = text.string
            }
        }
        showingArchive = false
        scheduleRecovery()
    }

    private func resetAutosave() {
        clearRecovery()
        autosave.cancel()
        automaticBackups = AutomaticBackups()
        autosaveError = nil
    }

    var saveStatus: String {
        if let recoveryError { return recoveryError }
        if conflict { return "File changed on disk • export your edits or reload" }
        if needsInkConfirmation { return "Confirm ink changes with Save" }
        if let autosaveError { return "Unsaved • " + autosaveError }
        if meeting { return "Choose Save to name this meeting" }
        if !safeToClose { return "Unsaved changes" }
        return status
    }

    /// Return must never discard work. A destructive action has no key
    /// equivalent, so it takes a deliberate click. Escape always cancels.
    static func confirmation(_ title: String, _ detail: String, _ action: String, destructive: Bool)
        -> NSAlert
    {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let button = alert.addButton(withTitle: action)
        alert.addButton(withTitle: "Cancel")
        if destructive {
            button.hasDestructiveAction = true
            button.keyEquivalent = ""
        }
        return alert
    }

    /// Tests answer the dialog here instead of waiting on a modal session.
    var prompt: @MainActor (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    private var questions = 0

    /// Timers keep firing during a modal session. Hold autosave so that no save
    /// slips in underneath the question. One question can open above another.
    private func ask(_ alert: NSAlert) -> NSApplication.ModalResponse {
        questions += 1
        defer { questions -= 1 }
        return prompt(alert)
    }

    func confirm(_ title: String, _ detail: String, _ action: String, destructive: Bool = true) -> Bool {
        ask(Self.confirmation(title, detail, action, destructive: destructive)) == .alertFirstButtonReturn
    }
    func discard() -> Bool {
        autosaveNow()
        return safeToClose
            || confirm("Discard unsaved changes?", "Save or export first to keep your edits.", "Discard")
    }
    func choose() {
        let panel = NSOpenPanel()
        guard prepareFolder(for: panel) else { return }
        panel.allowedContentTypes = [UTType(filenameExtension: "note") ?? .data]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func restoreAtLaunch(recent: () -> URL?) {
        do { showingArchive = try recovery?.pending().isEmpty == false } catch {
            recoveryError = "Couldn’t check local recovery drafts."
        }
        guard snapshot == nil, let saved = launchHistory.takeLast(recent: recent) else { return }
        defer { restoreFailed = snapshot == nil }
        let url = saved.resolvedURL
        guard url.isFileURL, url.pathExtension.lowercased() == "note",
            !url.pathComponents.contains(".Trash"), !url.pathComponents.contains(".Trashes")
        else { return }
        let access = ScopedLocation(url)
        guard let doc = try? Storage.read(url),
            saved.fileID == nil || saved.fileID == doc.fileID
        else { return }
        let index = min(max(0, saved.page), doc.pageCount - 1)
        guard (try? doc.page(index)) != nil else { return }
        present(doc, access: access, index: index, reload: false)
    }

    func open(_ url: URL, reload: Bool = false, addToRecents: Bool = true) {
        launchHistory.skipLaunch()
        guard discard() else { return }
        do {
            let access = ScopedLocation(url)
            let doc = try Storage.read(url)
            present(doc, access: access, index: reload ? min(number, doc.pageCount - 1) : 0, reload: reload)
            if addToRecents { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
        } catch { message = error.localizedDescription }
    }

    private func present(_ doc: Notebook, access: ScopedLocation, index: Int, reload: Bool) {
        let url = access.url
        resetAutosave()
        meeting = false
        tool = .text
        resetTemplates(for: doc, retainingChoices: reload && source == url)
        notebookAccess = access
        source = url
        base = doc
        snapshot = Snapshot(note: doc)
        observedDate = date(url)
        undoStack = []
        redoStack = []
        conflict = false
        status = reload ? "Reloaded from disk" : "Watching local file"
        revision += 1
        show(index)
        if !reload {
            launchHistory.remember(url, fileID: doc.fileID, page: index)
            Housekeeping.removeAbandonedStagingFiles(in: url.deletingLastPathComponent())
        }
    }

    func newMeeting() {
        launchHistory.skipLaunch()
        guard discard() else { return }
        do {
            let fresh = try Notebook.newMeeting()
            resetAutosave()
            base = fresh
            source = nil
            notebookAccess = nil
            meeting = true
            resetTemplates(for: fresh)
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

    private func resetTemplates(for note: Notebook, retainingChoices: Bool = false) {
        let previous = retainingChoices ? templates : []
        let selected = retainingChoices ? newPageTemplate : .white
        templates = [.white]
        mergeTemplates(note.embeddedTemplates())
        mergeTemplates(previous)
        newPageTemplate = templates.contains(selected) ? selected : .white
    }

    private func mergeTemplates(_ choices: [PaperTemplate]) {
        let existing = Set(templates.map(\.id))
        let additions = choices.filter { !existing.contains($0.id) }
        guard !additions.isEmpty else { return }
        let papers = Array(templates.dropFirst()) + additions
        templates =
            [.white] + papers.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func chooseTemplates() {
        let panel = NSOpenPanel()
        guard prepareFolder(for: panel) else { return }
        panel.title = "Load Templates from Notebook"
        panel.prompt = "Load Templates"
        panel.message =
            "Choose a Manta notebook with the built-in backgrounds you want to use. InkRelay reads it without changing it. Your current notebook changes only when you apply a template or add a page."
        panel.allowedContentTypes = [UTType(filenameExtension: "note") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let count = try loadTemplates(from: url)
            message =
                count == 0
                ? "No new templates found. Choose a notebook with other built-in Manta backgrounds. Custom PNG and PDF templates stay on your Manta."
                : "Loaded \(count) new \(count == 1 ? "template" : "templates"). Choose a background from the Page Template menu."
        } catch { message = error.localizedDescription }
    }

    @discardableResult
    func loadTemplates(from url: URL) throws -> Int {
        let incoming = try Storage.read(url).embeddedTemplates()
        let before = templates.count
        mergeTemplates(incoming)
        return templates.count - before
    }

    func changeTemplate(on index: Int, to template: PaperTemplate) {
        guard let note = snapshot?.note, (0..<count).contains(index) else { return }
        do {
            guard try note.templateID(on: index) != template.id, leaveDraft(), let before = snapshot else {
                return
            }
            let updated = try before.note.changingTemplate(on: index, to: template)
            record(updated, replacing: before, destination: index, undoPage: index)
            readyToType()
        } catch {
            readyToType()
            message = error.localizedDescription
        }
    }

    func addPage() { insertPage(at: count) }

    func insertPage(at index: Int, template: PaperTemplate? = nil) {
        guard (0...count).contains(index), snapshot != nil, leaveDraft(), let before = snapshot else {
            return
        }
        do {
            let updated = try before.note.insertingPage(at: index, template: template ?? newPageTemplate)
            tool = .text
            record(updated, replacing: before, destination: index)
            readyToType()
            status = "New page • ready to type"
        } catch {
            readyToType()
            message = error.localizedDescription
        }
    }

    func requestDeletion(of index: Int) {
        guard count > 1, (0..<count).contains(index) else { return }
        let requested = revision
        let alert = NSAlert()
        alert.messageText = "Delete page \(index + 1) of \(count)?"
        alert.informativeText =
            "This removes the page and its contents from this notebook. You can undo this change."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete Page").hasDestructiveAction = true
        guard ask(alert) == .alertSecondButtonReturn else { return }
        guard requested == revision else {
            message = "The notebook changed. Select the page again before deleting."
            return
        }
        deletePage(at: index)
    }

    func deletePage(at index: Int) {
        guard count > 1, (0..<count).contains(index), leaveDraft(), let before = snapshot else { return }
        do {
            let updated = try before.note.deletingPage(at: index)
            // Keep the same visible page if another thumbnail was targeted.
            let next = min(number > index ? number - 1 : number, updated.pageCount - 1)
            record(updated, replacing: before, destination: next, undoPage: index)
            readyToType()
        } catch {
            readyToType()
            message = error.localizedDescription
        }
    }

    func search() {
        guard snapshot != nil, leaveDraft() else { return }
        readyToType()
        showingSearch = true
    }

    func showMatch(_ match: TextMatch) {
        guard (0..<count).contains(match.page), leaveDraft() else { return }
        showingSearch = false
        tool = .text
        show(match.page, ready: false)
        guard let box = page?.boxes.first(where: { $0.id == match.box }),
            match.range.isValid(in: box.text.utf16.count)
        else {
            readyToType()
            return
        }
        beginWriting(box.region, text: box.text, box: box)
        writing?.view.setSelectedRange(match.range)
        writing?.view.scrollRangeToVisible(match.range)
    }

    func navigate(_ index: Int) {
        guard (0..<count).contains(index), index != number, leaveDraft() else { return }
        show(index)
    }
    private func show(_ index: Int, ready: Bool = true) {
        clear()
        number = index
        if let source { launchHistory.updatePage(index, in: source) }
        pageError = nil
        guide = nil
        do {
            let rendered = try snapshot?.note.renderedPage(index)
            page = rendered?.page
            image = rendered?.image
            if let page { guide = try? snapshot?.note.writingGuide(for: page) }
            if ready { readyToType() }
        } catch {
            page = nil
            image = nil
            pageError = error.localizedDescription
        }
    }
    func leaveDraft() -> Bool {
        if writing != nil {
            // A queued page break can complete while a menu command still
            // refers to the previous page order. Never reuse a stale index.
            let pages = count
            guard finishWriting() else { return false }
            if count != pages {
                status = "Text continued onto a new page. Select the target page again."
                return false
            }
            return true
        }
        return !hasDraft
            || confirm(
                "Discard this text draft?", "Apply the line first to keep it in your notebook.", "Discard")
    }
    func clear() {
        writingPaper = nil
        movingText = false
        moveHint = nil
        writing?.historyChanged = nil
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
            if selection.isValid(in: box.text.utf16.count) { writing?.view.setSelectedRange(selection) }
        } else if page.boxes.count == 1, let box = page.boxes.first, page.styles(for: box.id) != nil {
            // A page of typed meeting notes continues from the end of its text.
            beginWriting(box.region, text: box.text, box: box)
        } else if let start = guide?.start {
            beginWriting(start, text: "")
        }
    }

    func select(start: CGPoint, end: CGPoint) {
        guard !inkProtected else { return }
        // Reject invalid gesture coordinates before any floating-point to Int
        // conversion, and before committing or clearing the current draft.
        guard (0...CGFloat(Canvas.width)).contains(start.x),
            (0...CGFloat(Canvas.height)).contains(start.y),
            end.x.isFinite, end.y.isFinite
        else { return }
        let end = CGPoint(
            x: min(CGFloat(Canvas.width), max(0, end.x)),
            y: min(CGFloat(Canvas.height), max(0, end.y)))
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
                scheduleRecovery()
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
        record(note, replacing: before)
    }

    private func record(
        _ note: Notebook, replacing before: Snapshot, destination: Int? = nil, undoPage: Int? = nil
    ) {
        undoStack.append(HistoryEntry(snapshot: before, page: undoPage ?? number, inversePage: destination))
        trimHistory()
        redoStack = []
        snapshot = Snapshot(note: note)
        refresh(at: destination)
    }

    private func trimHistory() {
        while undoStack.count > 1
            && (undoStack.count > 15
                || undoStack.reduce(0, { $0 + $1.snapshot.note.bytes.count }) > 192 << 20)
        {
            undoStack.removeFirst()
        }
    }
    enum HistoryCommand {
        case undo, redo

        /// ⌘Z or ⇧⌘Z with no other modifier.
        init?(_ event: NSEvent) {
            guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "z" else {
                return nil
            }
            switch event.modifierFlags.intersection([.command, .shift, .option, .control]) {
            case .command: self = .undo
            case [.command, .shift]: self = .redo
            default: return nil
            }
        }
    }

    /// ⌘Z and ⇧⌘Z step through typing and page changes, as the toolbar arrows
    /// do. Returns false to leave the key to AppKit: with nothing to step
    /// through, or while a sheet, a panel, another window or another text field
    /// has the keyboard, or while the page's text is being composed. The Edit
    /// menu's own items are not replaced, so a field in a save panel keeps its undo.
    func perform(_ command: HistoryCommand, in key: NSWindow? = NSApp.keyWindow) -> Bool {
        let field = key?.firstResponder as? NSText
        guard let key, key === window, key.attachedSheet == nil,
            field == nil || (field === writing?.view && writing?.view.hasMarkedText() != true),
            command == .undo ? canUndo : canRedo
        else { return false }
        if command == .undo { undo() } else { redo() }
        return true
    }

    func undo() {
        if let session = writing, session.history.canUndo {
            session.view.breakUndoCoalescing()
            session.history.undo()
            return
        }
        guard canUndo, leaveDraft(), let last = undoStack.popLast(), let current = snapshot else { return }
        redoStack.append(last.inverse(current))
        snapshot = last.snapshot
        refresh(at: last.page)
        readyToType()
    }
    func redo() {
        if let session = writing, session.history.canRedo {
            session.history.redo()
            return
        }
        guard canRedo, leaveDraft(), let next = redoStack.popLast(), let current = snapshot else { return }
        undoStack.append(next.inverse(current))
        trimHistory()
        snapshot = next.snapshot
        refresh(at: next.page)
        readyToType()
    }
    private func refresh(at index: Int? = nil) {
        revision += 1
        status = changed ? "Unsaved changes" : "Watching local file"
        show(min(index ?? number, count - 1), ready: false)
        scheduleAutosave()
    }
    private func beginWriting(
        _ area: Region, text: String, box: TextBox? = nil, point: CGPoint? = nil, recoveredStyles: Data? = nil
    ) {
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
            styles: recoveredStyles ?? box.flatMap { page?.styles(for: $0.id) }, position: point,
            ruleSpacing: box == nil ? guide?.spacing : nil)
        writing = session
        session.historyChanged = { [weak self] in self?.objectWillChange.send() }
        session.update = { [weak self, weak session] string in
            guard let self, let session, self.writing === session else { return }
            self.draft = string
            self.selection = session.anchor
            self.moveHint = nil
            if string.isEmpty { self.movingText = false }
            if !session.history.isUndoing && !session.history.isRedoing { self.redoStack.removeAll() }
            self.formattingChanged = session.changed && (session.styled || session.styleData != nil)
            self.scheduleAutosave()
            if self.autoContinue, session.overflows, !session.history.isUndoing, !session.history.isRedoing {
                // Wait for TextKit to finish updating the caret and undo group.
                DispatchQueue.main.async { [weak self, weak session] in
                    guard let self, let session, self.writing === session, self.shouldContinue else { return }
                    do { try self.paginate() } catch { self.status = error.localizedDescription }
                }
            }
        }
        session.finish = { [weak self, weak session] in
            guard let self, let session, self.finishWriting() else { return }
            self.readyToType(resuming: session)
        }
        session.cancel = { [weak self] in self?.cancelWriting() }
    }

    func cancelWriting() {
        if movingText {
            toggleMoveText()
            return
        }
        if !hasDraft
            || confirm("Discard these edits?", "This leaves the rest of your page unchanged.", "Discard")
        {
            clear()
            readyToType()
            scheduleAutosave()
        }
    }

    /// Shared by page navigation and saving. Build and verify an edit before
    /// changing the active session so failed writes leave the draft intact.
    private var shouldContinue: Bool {
        guard autoContinue, !conflict, !movingText, tool == .text, hasDraft,
            let session = writing, session.overflows, !session.moved,
            !session.view.hasMarkedText(), session.content.string == draft
        else { return false }
        return session.view.selectedRange() == NSRange(location: session.content.length, length: 0)
    }

    func continueOnNewPage() {
        do { try paginate() } catch { message = error.localizedDescription }
    }

    private func paginate() throws {
        guard let before = snapshot, let session = writing, session.overflows, hasDraft,
            !movingText, !session.view.hasMarkedText(), session.content.string == draft
        else { return }
        let result = try PageContinuation.apply(
            session.content, to: before.note, page: number, box: boxID, anchor: session.anchor)
        var previous = before
        if let fitting = session.lastFittingText, !fitting.isEqual(to: session.original),
            fitting.length > 0, !session.moved,
            let block = try? MeetingLayout.render(fitting, at: session.anchor),
            let checkpoint = try? before.note.applying(.meeting(box: boxID, text: block), to: number)
        {
            previous = Snapshot(note: checkpoint)
        }
        let typing = session.view.typingAttributes
        record(result.note, replacing: previous, destination: result.lastPage)
        readyToType()
        writing?.followCaretOnFocus = true
        if draft.isEmpty { writing?.view.typingAttributes = typing }
        status = "Continued on page " + String(number + 1)
    }

    private func applyingDraft(to note: Notebook) throws -> Notebook {
        guard hasDraft, let session = writing else { return note }
        if let boxID, draft.isEmpty {
            return try note.applying(.removeMeeting(box: boxID), to: number)
        }
        if let boxID, !session.moved, !session.styled, session.styleData == nil, !draft.contains("\n"),
            let updated = try? note.applying(.replace(box: boxID, text: draft), to: number)
        {
            return updated
        }
        let content =
            session.content.string == draft
            ? session.content : NSAttributedString(string: draft, attributes: session.current.attributes)
        let block = try MeetingLayout.render(content, at: session.anchor)
        return try note.applying(.meeting(box: boxID, text: block), to: number)
    }

    @discardableResult
    func finishWriting() -> Bool {
        guard writing != nil, let before = snapshot else { return !hasDraft }
        guard hasDraft else {
            clear()
            return true
        }
        do {
            if shouldContinue {
                try paginate()
                return true
            }
            let updated = try applyingDraft(to: before.note)
            record(updated, replacing: before)
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }

    func applyText() { finishWriting() }

    private var canAutosave: Bool {
        autosave.enabled && source != nil && !safeToClose && !conflict && !needsInkConfirmation
            && (!hasDraft || writing != nil)
    }

    private func scheduleAutosave() {
        scheduleRecovery()
        autosaveError = nil
        guard canAutosave else {
            autosave.cancel()
            return
        }
        autosave.schedule { [weak self] in self?.autosaveNow() }
    }

    func autosaveNow() {
        guard canAutosave else { return }
        guard questions == 0, writing?.view.hasMarkedText() != true else {
            scheduleAutosave()
            return
        }
        persist(automatic: true)
    }

    func save() {
        if source == nil {
            let previous = writing
            defer { readyToType(resuming: previous) }
            guard meeting, finishWriting() else { return }
            exportSnapshot()
            return
        }
        if needsInkConfirmation
            && !confirm(
                "Save flattened ink?",
                "Edited ink pages will lose their original stroke history and individual stroke erasing. A backup will be kept. Use Export Copy to preserve the original file.",
                "Back Up & Save")
        {
            return
        }
        persist(automatic: false)
    }

    /// The complete save runs serially on the workspace actor. No edit or
    /// external reload can interleave the disk checks and the new baseline.
    private func persist(automatic: Bool) {
        guard let source, let base, !safeToClose else { return }
        guard !conflict else {
            if !automatic { message = NoteError.conflict.localizedDescription }
            return
        }
        guard !hasDraft || writing != nil else {
            if !automatic { message = "Place the recognized text on a page before saving." }
            return
        }
        autosave.cancel()
        // Cover edits since the timer fired, before rendering or touching the file.
        // A recovery failure must not prevent saving to a writable destination.
        checkpointDraft()
        do {
            if shouldContinue { try paginate() }
            guard let current = snapshot else { return }
            let updated = try applyingDraft(to: current.note)
            // Each edit has already been parsed and verified. Start a new history
            // only when the user commits a destructive ink conversion.
            let saved = current.note.hasFlattenedInk ? try Notebook(updated.bytes) : updated
            // Prepare a fresh text baseline without resigning the first responder.
            let editing = hasDraft ? writing : nil
            var savedPage: Page?
            var savedImage: CGImage?
            var savedBox: TextBox?
            if let editing {
                let (page, preview) = try saved.renderedPage(number)
                savedPage = page
                savedImage = preview
                if !draft.isEmpty {
                    savedBox = page.boxes.first {
                        $0.region.x == editing.anchor.x && $0.region.y == editing.anchor.y && $0.text == draft
                    }
                    guard savedBox != nil else { throw NoteError.verification }
                }
            }
            let backup = try Storage.save(
                updated, base: base, to: source, backupFolder: backups, allowFlattenedInk: !automatic)
            if automatic { automaticBackups.record(backup, size: base.bytes.count) }
            clearRecovery()
            self.base = saved
            snapshot = Snapshot(note: saved)
            observedDate = date(source)
            if current.note.hasFlattenedInk {
                undoStack = []
                redoStack = []
            } else if let editing, editing !== checkpointed {
                // Keep one pre-edit snapshot when leaving a saved text session.
                // Repeated timer saves must not fill the document history.
                undoStack.append(HistoryEntry(snapshot: current, page: number))
                trimHistory()
                checkpointed = editing
            }
            if let editing, let savedPage, let savedImage {
                // The paper behind the live view still excludes this text.
                writingPaper = writingPaper ?? image
                page = savedPage
                image = savedImage
                guide = try? saved.writingGuide(for: savedPage)
                boxID = savedBox?.id
                editing.markSaved(styles: savedBox.flatMap { savedPage.styles(for: $0.id) })
                formattingChanged = false
                revision += 1
            }
            autosaveError = nil
            status =
                automatic
                ? "Autosaved at " + Date().formatted(date: .omitted, time: .standard)
                : "Saved locally • backup created"
        } catch {
            if let noteError = error as? NoteError, noteError == .conflict { conflict = true }
            autosaveError = error.localizedDescription
            if !automatic { message = error.localizedDescription }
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
        if snapshot.note.hasFlattenedInk
            && !confirm(
                "Export a flattened copy?",
                "Edited ink pages lose their stroke history and individual stroke erasing. The source stays unchanged.",
                "Export Copy", destructive: false)
        {
            return
        }
        let panel = NSSavePanel()
        guard prepareFolder(for: panel) else { return }
        panel.nameFieldStringValue =
            source.map { $0.deletingPathExtension().lastPathComponent + " – Edited.note" }
            ?? "Meeting notes.note"
        panel.message =
            meeting
            ? "Choose a location for this meeting. Future saves will update this file."
            : "Choose a new filename. This creates a separate notebook with a new ID."
        if panel.runModal() == .OK, let url = panel.url {
            do { try writeExport(to: url) } catch { message = error.localizedDescription }
        }
    }

    func writeExport(to url: URL, addToRecents: Bool = true) throws {
        guard let snapshot, url.pathExtension.lowercased() == "note" else {
            throw NoteError.invalid("Use the .note extension.")
        }
        if meeting { checkpointDraft() }
        try Storage.export(snapshot.note, to: url)
        guard meeting else {
            status = "Exported a copy • original still open"
            return
        }
        let saved = try Storage.read(url)
        resetAutosave()
        base = saved
        source = url
        notebookAccess = ScopedLocation(url)
        self.snapshot = Snapshot(note: saved)
        observedDate = date(url)
        meeting = false
        undoStack = []
        redoStack = []
        status = "Meeting saved"
        launchHistory.remember(url, fileID: saved.fileID, page: number)
        if addToRecents { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
    }

    private func date(_ url: URL) -> FileStamp? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return FileStamp(
            modified: attrs[.modificationDate] as? Date, size: attrs[.size] as? Int,
            inode: (attrs[.systemFileNumber] as? NSNumber)?.uint64Value)
    }
    func observeFile(verifyContents: Bool = false) {
        guard let source, let base, !conflict, !showingSearch else { return }
        let last = date(source)
        if last == observedDate {
            guard verifyContents, (try? Storage.matches(base, at: source)) != true else { return }
        }
        guard let latest = try? Storage.read(source) else {
            status = "Waiting for a readable file"
            return
        }
        if latest.bytes == base.bytes {
            observedDate = last
            return
        }
        guard safeToClose, !reading, latest.fileID == base.fileID else {
            conflict = true
            autosave.cancel()
            return
        }
        present(
            latest, access: notebookAccess ?? ScopedLocation(source),
            index: min(number, latest.pageCount - 1), reload: true)
    }
}
