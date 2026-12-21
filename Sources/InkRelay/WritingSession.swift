import MantaKit
import SwiftUI

extension NSRange {
    /// Validate both ends without adding a length to NSNotFound.
    func isValid(in count: Int) -> Bool {
        location != NSNotFound && location >= 0 && location <= count && length >= 0
            && length <= count - location
    }
}

final class MeetingView: NSTextView {
    weak var session: WritingSession?
    private var revealPending = false

    /// NSTextView scrolls its own clip view. The zoomed paper lives one scroll
    /// view farther out, so reveal just the insertion point there after layout.
    func followInsertion() {
        guard !revealPending, window?.firstResponder === self else { return }
        revealPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.revealPending = false
            self.revealInsertion()
        }
    }

    private func revealInsertion() {
        let range = selectedRange()
        guard let window, window.firstResponder === self, range.length == 0,
            range.isValid(in: (string as NSString).length),
            let page = enclosingScrollView?.enclosingScrollView?.documentView,
            let layoutManager, let textContainer
        else { return }
        page.layoutSubtreeIfNeeded()
        layoutManager.ensureLayout(for: textContainer)
        var caret: CGRect
        let atEnd = range.location == (string as NSString).length
        if atEnd && layoutManager.extraLineFragmentRect.height > 0 {
            caret = layoutManager.extraLineFragmentUsedRect
        } else {
            guard range.location > 0 || !atEnd else { return }
            let glyph = layoutManager.glyphIndexForCharacter(at: atEnd ? range.location - 1 : range.location)
            guard glyph < layoutManager.numberOfGlyphs else { return }
            caret = layoutManager.boundingRect(
                forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        }
        guard !caret.isNull, caret.height > 0 else { return }
        caret.origin.x += textContainerOrigin.x
        caret.origin.y += textContainerOrigin.y
        let target = convert(caret, to: page).insetBy(dx: -16, dy: -20)
        page.scrollToVisible(target)
    }
    override func insertNewline(_ sender: Any?) {
        if session?.continueList() != true { super.insertNewline(sender) }
    }
    override func insertTab(_ sender: Any?) { session?.lines(.indent) }
    override func insertBacktab(_ sender: Any?) { session?.lines(.outdent) }
    override func cancelOperation(_ sender: Any?) { session?.cancel?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), !event.modifierFlags.contains(.option) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "b": session?.change { $0.bold.toggle() }
            case "i": session?.change { $0.italic.toggle() }
            case "u": session?.change { $0.underline.toggle() }
            case "\r": session?.finish?()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}

@MainActor
final class WritingSession: NSObject, ObservableObject, NSTextViewDelegate {
    private let storage: NSTextStorage
    let view: MeetingView
    @Published private(set) var anchor: Region
    private var savedAnchor: Region
    var moved: Bool { anchor != savedAnchor }
    let history = UndoManager()
    var historyChanged: (() -> Void)?
    private(set) var original: NSAttributedString
    private(set) var styleData: Data?
    let position: CGPoint?
    var update: ((String) -> Void)?
    var cancel: (() -> Void)?
    var finish: (() -> Void)?
    @Published var current: TypeRun
    @Published var list: ListKind?
    @Published var height: Int
    private(set) var styled = false
    private var listEdit: (before: NSString, range: NSRange, replacement: String)?
    private var renumbering = false
    private var focused = false
    var followCaretOnFocus = false
    var content: NSAttributedString { view.attributedString() }
    // One local checkpoint lets Undo reverse a page break without discarding
    // the rest of a meeting typed since the last autosave.
    private(set) var lastFittingText: NSAttributedString?
    var changed: Bool { !content.isEqual(to: original) }
    var overflows: Bool { height > Canvas.height - anchor.y }
    var displayedHeight: Int { min(Canvas.height - anchor.y, max(height, anchor.height)) }

    init(
        anchor: Region, text: String, size: Double = 14, styles: Data? = nil, position: CGPoint? = nil,
        ruleSpacing: Int? = nil
    ) {
        self.anchor = anchor
        savedAnchor = anchor
        self.position = position
        styleData = styles
        original = TypeRun.restore(text, size: size, style: styles)
        var defaults = TypeRun.body(size: size)
        defaults.lineHeight = ruleSpacing.map { CGFloat($0) / MeetingLayout.density }
        current = defaults
        let width = CGFloat(anchor.width) / MeetingLayout.density
        height = MeetingLayout.height(original, width: anchor.width)
        let layout = MeetingLayout.layout(original, width: width)
        if ruleSpacing != nil { layout.1.usesFontLeading = false }
        storage = layout.0
        view = MeetingView(
            frame: NSRect(x: 0, y: 0, width: width, height: CGFloat(anchor.height) / 4),
            textContainer: layout.2)
        super.init()
        view.session = self
        view.appearance = NSAppearance(named: .aqua)
        view.textContainerInset = NSSize(width: MeetingLayout.inset, height: MeetingLayout.inset)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.heightTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: width - 4, height: 100000)
        view.minSize = NSSize(width: width, height: 1)
        view.maxSize = NSSize(width: width, height: 100000)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.isRichText = true
        view.importsGraphics = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = true
        view.isAutomaticTextCompletionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.drawsBackground = false
        view.allowsUndo = true
        view.insertionPointColor = NSColor.systemTeal
        view.setSelectedRange(NSRange(location: original.length, length: 0))
        if original.length == 0 { view.typingAttributes = defaults.attributes }
        view.delegate = self
        for name in [
            Notification.Name.NSUndoManagerDidCloseUndoGroup, Notification.Name.NSUndoManagerDidUndoChange,
            Notification.Name.NSUndoManagerDidRedoChange,
        ] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(refreshHistory(_:)),
                name: name, object: history)
        }
        syncSelection()
    }

    // Window-wide undo actions can outlive a page or target a different notebook.
    func undoManager(for view: NSTextView) -> UndoManager? { history }

    @objc private func refreshHistory(_ notification: Notification) {
        historyChanged?()
    }

    /// Register only the final drop, so one undo reverses the entire drag.
    func relocate(to destination: Region) {
        guard destination != anchor else { return }
        let previous = anchor
        view.breakUndoCoalescing()
        history.registerUndo(withTarget: self) { session in session.relocate(to: previous) }
        history.setActionName("Move Text")
        anchor = destination
        if previous.width != destination.width {
            let width = CGFloat(destination.width) / MeetingLayout.density
            view.minSize = NSSize(width: 1, height: 1)
            view.maxSize = NSSize(width: width, height: 100000)
            view.minSize = NSSize(width: width, height: 1)
            view.textContainer?.containerSize = NSSize(
                width: max(1, width - 2 * MeetingLayout.inset), height: 100000)
            view.setFrameSize(NSSize(width: width, height: view.frame.height))
            height = MeetingLayout.height(content, width: destination.width)
        }
        update?(content.string)
    }

    /// Keep the live text view, typing attributes, selection and undo manager.
    func markSaved(styles: Data?) {
        savedAnchor = anchor
        original = NSAttributedString(attributedString: content)
        styleData = styles
        styled = false
    }

    func focus() {
        guard let window = view.window, !focused else { return }
        focused = true
        window.makeFirstResponder(view)
        if let position {
            let p = CGPoint(x: (position.x - CGFloat(anchor.x)) / 4, y: (position.y - CGFloat(anchor.y)) / 4)
            let index = view.characterIndexForInsertion(at: p)
            view.setSelectedRange(NSRange(location: min(index, content.length), length: 0))
        }
        syncSelection()
        if followCaretOnFocus { view.followInsertion() }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        syncSelection()
        view.followInsertion()
    }
    func textDidChange(_ notification: Notification) { didEdit() }

    /// Remember an edit that can add or remove a numbered item. Undo and redo
    /// restore exact text, and input method composition is not final yet.
    func textView(
        _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?
    ) -> Bool {
        listEdit = nil
        guard !renumbering, !history.isUndoing, !history.isRedoing, !view.hasMarkedText(),
            let replacementString,
            ListNumbering.mayRenumber(
                storage.mutableString, replacing: affectedCharRange, with: replacementString)
        else { return true }
        listEdit = (NSString(string: storage.string), affectedCharRange, replacementString)
        return true
    }

    /// Renumber the items below the change in the same undo group as the edit.
    private func renumberList() -> Bool {
        guard let edit = listEdit else { return false }
        listEdit = nil
        // The first keystroke of a composition is not marked text yet when it is proposed.
        guard !view.hasMarkedText() else { return false }
        let fixes = ListNumbering.fixes(before: edit.before, replacing: edit.range, with: edit.replacement)
        // Only follow the change that was proposed. Leave anything else alone.
        guard !fixes.isEmpty,
            edit.before.replacingCharacters(in: edit.range, with: edit.replacement) == storage.string
        else { return false }
        let selection = view.selectedRange()
        renumbering = true
        defer { renumbering = false }
        guard
            view.shouldChangeText(
                inRanges: fixes.map { NSValue(range: $0.range) }, replacementStrings: fixes.map(\.digits))
        else { return false }
        storage.beginEditing()
        for fix in fixes.reversed() { storage.replaceCharacters(in: fix.range, with: fix.digits) }
        storage.endEditing()
        // The notification runs didEdit again with the final text.
        view.didChangeText()
        if selection.isValid(in: storage.length) { view.setSelectedRange(selection) }
        return true
    }

    private func didEdit() {
        if renumberList() { return }
        MeetingLayout.indentContinuations(storage)
        let value = content
        let h = MeetingLayout.height(value, width: anchor.width)
        if height != h { height = h }
        if !overflows && !view.hasMarkedText() {
            lastFittingText = NSAttributedString(attributedString: value)
        }
        syncSelection()
        update?(value.string)
        view.followInsertion()
    }
    private func syncSelection() {
        let range = view.selectedRange()
        guard range.isValid(in: content.length) else { return }
        let style =
            range.length > 0
            ? TypeRun(content.attributes(at: range.location, effectiveRange: nil))
            : TypeRun(view.typingAttributes)
        if current != style { current = style }
        let string = view.string as NSString
        let line = string.paragraphRange(for: NSRange(location: range.location, length: 0))
        let kind = MeetingLine(string.substring(with: line)).kind
        if list != kind { list = kind }
    }

    func change(paragraph: Bool = false, _ mutation: (inout TypeRun) -> Void) {
        let selection = view.selectedRange()
        guard selection.isValid(in: content.length) else { return }
        let range = paragraph ? (view.string as NSString).paragraphRange(for: selection) : selection
        var typing = TypeRun(view.typingAttributes)
        mutation(&typing)
        styled = true
        if range.length > 0 {
            let fragment = NSMutableAttributedString(
                attributedString: content.attributedSubstring(from: range))
            let snapshot = NSAttributedString(attributedString: fragment)
            snapshot.enumerateAttributes(in: NSRange(location: 0, length: snapshot.length)) { attrs, r, _ in
                var style = TypeRun(attrs)
                mutation(&style)
                fragment.setAttributes(style.attributes, range: r)
            }
            replace(range, with: fragment, select: selection)
        }
        if selection.length == 0 { view.typingAttributes = typing.attributes }
        view.window?.makeFirstResponder(view)
        syncSelection()
    }

    private func replace(_ range: NSRange, with value: NSAttributedString, select selection: NSRange) {
        view.breakUndoCoalescing()
        // insertText can normalize pasted font sizes to the surrounding text.
        guard let storage = view.textStorage,
            view.shouldChangeText(in: range, replacementString: value.string)
        else { return }
        storage.replaceCharacters(in: range, with: value)
        view.didChangeText()
        if selection.isValid(in: content.length) { view.setSelectedRange(selection) }
        view.window?.makeFirstResponder(view)
        didEdit()
    }

    func lines(_ change: LineChange) {
        let selection = view.selectedRange()
        guard selection.isValid(in: content.length) else { return }
        let full = view.string as NSString
        let range = full.paragraphRange(for: selection)
        let snippet = content.attributedSubstring(from: range)
        let text = snippet.string as NSString
        var starts = [NSRange]()
        var cursor = 0
        repeat {
            let paragraph = text.paragraphRange(for: NSRange(location: cursor, length: 0))
            starts.append(paragraph)
            cursor = NSMaxRange(paragraph)
        } while cursor < text.length
        let items = starts.map { MeetingLine(text.substring(with: $0)) }
        var remove = false
        if case .list(let kind) = change { remove = items.allSatisfy { $0.kind == kind } }
        // New numbers continue the list directly above the selection.
        var first = 1
        if case .list(.numbers) = change, !remove {
            first = ListNumbering.nextNumber(in: full, before: range.location, indent: items[0].indent)
        }
        let edited = NSMutableAttributedString(attributedString: snippet)
        for i in starts.indices.reversed() {
            let line = items[i]
            let start = starts[i].location
            let attrs =
                start < snippet.length
                ? snippet.attributes(at: start, effectiveRange: nil) : view.typingAttributes
            let prefix = change.prefix(for: line, index: i, remove: remove, first: first)
            let marker = NSAttributedString(string: prefix, attributes: attrs)
            edited.replaceCharacters(
                in: NSRange(location: start, length: (line.indent + line.marker).utf16.count), with: marker)
        }
        let next: NSRange
        if selection.length == 0 {
            let adjustment = edited.length - range.length
            let prefix = change.prefix(for: items[0], index: 0, remove: remove, first: first).utf16.count
            next = NSRange(location: max(range.location + prefix, selection.location + adjustment), length: 0)
        } else {
            next = NSRange(location: range.location, length: edited.length)
        }
        replace(range, with: edited, select: next)
    }

    func continueList() -> Bool {
        let selected = view.selectedRange()
        guard selected.isValid(in: content.length), selected.length == 0 else { return false }
        let text = view.string as NSString
        let range = text.paragraphRange(for: selected)
        let line = MeetingLine(text.substring(with: range).trimmingCharacters(in: .newlines))
        guard let addition = line.continuation else { return false }
        let prefix = (line.indent + line.marker).utf16.count
        if !addition.isEmpty, selected.location < range.location + prefix {
            // Return before the text adds an empty item above, as list editors do.
            // Splitting inside the marker would leave two markers on one line.
            view.insertText(
                line.indent + line.fresh + "\n",
                replacementRange: NSRange(location: range.location, length: 0))
            return true
        }
        let target = addition.isEmpty ? NSRange(location: range.location, length: prefix) : selected
        view.insertText(addition, replacementRange: target)
        return true
    }
}

/// A fixed logical width keeps line wraps stable when zooming the page.
private final class TypingHost: NSView {
    let scroll = NSScrollView()
    var scale: CGFloat = 1
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            (self?.scroll.documentView as? MeetingView)?.session?.focus()
        }
    }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        guard scale.isFinite, scale > 0, bounds.width > 0, bounds.height > 0 else { return }
        scroll.frame = CGRect(origin: .zero, size: bounds.size)
        scroll.bounds.size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
    }
}

struct InlineWriter: NSViewRepresentable {
    let session: WritingSession
    let scale: CGFloat
    func makeNSView(context: Context) -> NSView {
        let host = TypingHost()
        host.scroll.drawsBackground = false
        host.scroll.contentView.drawsBackground = false
        host.scroll.borderType = .noBorder
        host.scroll.hasHorizontalScroller = false
        host.scroll.hasVerticalScroller = false
        host.addSubview(host.scroll)
        host.scroll.documentView = session.view
        return host
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        guard let host = nsView as? TypingHost else { return }
        let newScale = scale * MeetingLayout.density
        if host.scale != newScale, session.changed { session.view.followInsertion() }
        host.scale = newScale
        host.needsLayout = true
        DispatchQueue.main.async { [weak session] in session?.focus() }
    }
}
