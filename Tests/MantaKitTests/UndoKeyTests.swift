import AppKit
import XCTest

@testable import InkRelay
@testable import MantaKit

/// ⌘Z and ⇧⌘Z reach page changes, as the toolbar arrows do. The Edit menu is
/// not replaced, so every other place that takes the key keeps its own undo.
final class UndoKeyTests: XCTestCase {
    /// A window that reports a sheet without putting one on the screen.
    private final class Sheeted: NSWindow {
        var pretend: NSWindow?
        override var attachedSheet: NSWindow? { pretend }
    }

    @MainActor
    private func editor() -> (Workspace, Sheeted) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let w = Workspace(defaults: ScratchDefaults(), backups: folder.appendingPathComponent("Backups"))
        let window = Sheeted(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        w.window = window
        return (w, window)
    }

    private func key(
        _ characters: String, _ flags: NSEvent.ModifierFlags, type: NSEvent.EventType = .keyDown
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 6)
        )
    }

    @MainActor
    func testUndoAndRedoKeysReachPageChanges() async throws {
        let (w, window) = editor()
        XCTAssertFalse(w.perform(.undo, in: window), "nothing to undo yet")
        w.newMeeting()
        w.addPage()
        XCTAssertEqual(w.count, 2)
        // Nothing was typed, so the text view has nothing to undo. ⌘Z used to stop there.
        XCTAssertNotEqual(w.writing?.history.canUndo, true)
        XCTAssertFalse(w.perform(.redo, in: window), "nothing to redo yet")

        XCTAssertTrue(w.perform(.undo, in: window))
        XCTAssertEqual(w.count, 1)
        XCTAssertTrue(w.perform(.redo, in: window))
        XCTAssertEqual(w.count, 2)

        // The caret is in the page's own text. Typing is undone first, then the page change.
        let view = try XCTUnwrap(w.writing?.view)
        window.contentView?.addSubview(view)
        XCTAssertTrue(window.makeFirstResponder(view))
        view.insertText("Agenda", replacementRange: view.selectedRange())
        XCTAssertEqual(w.draft, "Agenda")
        XCTAssertTrue(w.perform(.undo, in: window))
        XCTAssertEqual(w.draft, "")
        XCTAssertEqual(w.count, 2)
        XCTAssertTrue(w.perform(.redo, in: window))
        XCTAssertEqual(w.draft, "Agenda")

        // A character is still being composed. The key belongs to the input method.
        view.setMarkedText(
            "あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: view.selectedRange())
        XCTAssertTrue(view.hasMarkedText())
        XCTAssertFalse(w.perform(.undo, in: window))
        view.unmarkText()
        XCTAssertFalse(view.hasMarkedText())

        for _ in 0..<4 where w.count > 1 { XCTAssertTrue(w.perform(.undo, in: window)) }
        XCTAssertEqual(w.count, 1)
    }

    @MainActor
    func testOtherFieldsSheetsAndWindowsKeepTheKey() async throws {
        let (w, window) = editor()
        w.newMeeting()
        w.addPage()

        // A text field in the editor window, such as a font size.
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertFalse(w.perform(.undo, in: window))
        XCTAssertFalse(w.perform(.redo, in: window))

        // A sheet over the editor.
        XCTAssertTrue(window.makeFirstResponder(nil))
        window.pretend = NSWindow()
        XCTAssertFalse(w.perform(.undo, in: window))
        window.pretend = nil

        // Settings or a save panel has the keyboard, or no window does.
        XCTAssertFalse(w.perform(.undo, in: NSWindow()))
        XCTAssertFalse(w.perform(.undo, in: nil))

        // The editor has not said which window is its own.
        w.window = nil
        XCTAssertFalse(w.perform(.undo, in: window))
        w.window = window
        XCTAssertEqual(w.count, 2)

        // Back on the page, the same key undoes the page change.
        XCTAssertTrue(w.perform(.undo, in: window))
        XCTAssertEqual(w.count, 1)
    }

    func testOnlyTheTwoShortcutsAreTaken() throws {
        typealias Command = Workspace.HistoryCommand
        XCTAssertEqual(Command(try key("z", .command)), .undo)
        XCTAssertEqual(Command(try key("Z", [.command, .shift])), .redo)
        XCTAssertEqual(Command(try key("Z", [.command, .capsLock])), .undo)
        XCTAssertEqual(Command(try key("z", [.command, .numericPad, .function])), .undo)
        XCTAssertNil(Command(try key("z", [])))
        XCTAssertNil(Command(try key("Z", .shift)))
        XCTAssertNil(Command(try key("z", [.command, .option])))
        XCTAssertNil(Command(try key("z", [.command, .control])))
        XCTAssertNil(Command(try key("Z", [.command, .shift, .option])))
        XCTAssertNil(Command(try key("y", .command)))
        XCTAssertNil(Command(try key("z", .command, type: .keyUp)))
    }
}
