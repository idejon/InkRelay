import AppKit
import XCTest

@testable import InkRelay
@testable import MantaKit

/// Return must never discard work, and a dialog must not let a save slip in
/// underneath the question it is asking.
final class ConfirmationTests: XCTestCase {
    @MainActor
    private func withWorkspace(
        _ test: @MainActor (Workspace, URL) async throws -> Void
    ) async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let workspace = Workspace(
            defaults: defaults, backups: folder.appendingPathComponent("Backups"),
            startupFile: folder.appendingPathComponent("Startup.json"), recoveryDelay: .milliseconds(30))
        defer {
            workspace.autosave.cancel()
            workspace.clearRecovery()
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: folder)
        }
        try await test(workspace, folder)
    }

    @MainActor
    func testDestructiveActionsNeedAClick() async {
        let discard = Workspace.confirmation("Discard these edits?", "Detail", "Discard", destructive: true)
        discard.layout()
        XCTAssertEqual(discard.buttons.map(\.title), ["Discard", "Cancel"])
        XCTAssertTrue(discard.buttons[0].hasDestructiveAction)
        // Return used to trigger Discard. Escape still cancels.
        XCTAssertEqual(discard.buttons[0].keyEquivalent, "")
        XCTAssertEqual(discard.buttons[1].keyEquivalent, "\u{1b}")
        XCTAssertNil(discard.window.defaultButtonCell)

        let export = Workspace.confirmation(
            "Export a flattened copy?", "Detail", "Export Copy", destructive: false)
        export.layout()
        XCTAssertFalse(export.buttons[0].hasDestructiveAction)
        XCTAssertEqual(export.buttons[0].keyEquivalent, "\r")
        XCTAssertEqual(export.buttons[1].keyEquivalent, "\u{1b}")
    }

    @MainActor
    func testEveryDiscardQuestionIsDestructive() async throws {
        try await withWorkspace { w, _ in
            var asked = [(title: String, action: NSButton)]()
            w.prompt = { alert in
                asked.append((alert.messageText, alert.buttons[0]))
                return .alertSecondButtonReturn
            }
            w.newMeeting()
            let view = try XCTUnwrap(w.writing?.view)
            view.insertText("Draft", replacementRange: view.selectedRange())

            view.cancelOperation(nil)
            XCTAssertFalse(w.discard())
            XCTAssertEqual(asked.map(\.title), ["Discard these edits?", "Discard unsaved changes?"])
            XCTAssertTrue(
                asked.allSatisfy { $0.action.hasDestructiveAction && $0.action.keyEquivalent.isEmpty })
            XCTAssertEqual(w.draft, "Draft")
        }
    }

    @MainActor
    func testDraftAndFlattenedInkQuestionsAreDestructive() async throws {
        try await withWorkspace { w, folder in
            let url = folder.appendingPathComponent("Ink.note")
            let original = try Fixture.make()
            try original.bytes.write(to: url)
            w.open(url, addToRecents: false)
            var asked = [(title: String, action: NSButton)]()
            w.prompt = { alert in
                asked.append((alert.messageText, alert.buttons[0]))
                return .alertSecondButtonReturn
            }

            // A draft without a text session, as after recognition.
            w.switchTo(.ink)
            w.draft = "Recognized"
            XCTAssertFalse(w.leaveDraft())
            XCTAssertEqual(w.draft, "Recognized")
            w.draft = ""

            w.apply(.erase(try Region(100, 100, 130, 130)))
            XCTAssertTrue(w.needsInkConfirmation)
            w.save()
            XCTAssertEqual(try Data(contentsOf: url), original.bytes)
            XCTAssertEqual(asked.map(\.title), ["Discard this text draft?", "Save flattened ink?"])
            XCTAssertTrue(
                asked.allSatisfy { $0.action.hasDestructiveAction && $0.action.keyEquivalent.isEmpty })

            // A deliberate click still saves.
            w.prompt = { _ in .alertFirstButtonReturn }
            w.save()
            XCTAssertNotEqual(try Data(contentsOf: url), original.bytes)
        }
    }

    @MainActor
    func testAutosaveWaitsWhileDeletingAPageIsConfirmed() async throws {
        try await withWorkspace { w, folder in
            let url = folder.appendingPathComponent("Pages.note")
            try Fixture.make(ruled: true).bytes.write(to: url)
            w.open(url, addToRecents: false)
            let view = try XCTUnwrap(w.writing?.view)
            view.insertText("Keep this", replacementRange: view.selectedRange())

            // A save during the question used to make the page look changed,
            // and the confirmed deletion was refused.
            w.prompt = { alert in
                XCTAssertEqual(alert.buttons.map(\.title), ["Cancel", "Delete Page"])
                w.autosaveNow()
                return .alertSecondButtonReturn
            }
            w.requestDeletion(of: 1)
            XCTAssertNil(w.message)
            XCTAssertEqual(w.count, 1)
            XCTAssertEqual(w.page?.boxes.first?.text, "Keep this")
        }
    }

    @MainActor
    func testCancellingEscapeKeepsTheDraftAndItsRecoveryCopy() async throws {
        try await withWorkspace { w, folder in
            w.newMeeting()
            let view = try XCTUnwrap(w.writing?.view)
            view.insertText("Decision: ship", replacementRange: view.selectedRange())
            w.checkpointDraft()
            let recovery = folder.appendingPathComponent("Recovery")
            let drafts = { (try? FileManager.default.subpathsOfDirectory(atPath: recovery.path)) ?? [] }
            XCTAssertTrue(drafts().contains { $0.hasSuffix("draft.json") })

            // Escape asks first. Cancel is the second button.
            w.prompt = { _ in .alertSecondButtonReturn }
            view.cancelOperation(nil)
            XCTAssertEqual(w.draft, "Decision: ship")
            XCTAssertTrue(w.writing?.view === view)
            XCTAssertTrue(drafts().contains { $0.hasSuffix("draft.json") })

            // A deliberate Discard still removes both.
            w.prompt = { _ in .alertFirstButtonReturn }
            view.cancelOperation(nil)
            XCTAssertEqual(w.draft, "")
            XCTAssertFalse(drafts().contains { $0.hasSuffix("draft.json") })
        }
    }

    @MainActor
    func testAutosaveWaitsWhileAQuestionIsOpen() async throws {
        try await withWorkspace { w, folder in
            let url = folder.appendingPathComponent("Review.note")
            w.newMeeting()
            try w.writeExport(to: url, addToRecents: false)
            let saved = try Data(contentsOf: url)
            let view = try XCTUnwrap(w.writing?.view)
            view.insertText("Not yet decided", replacementRange: view.selectedRange())

            // The timer can fire while the dialog is on screen. A second question
            // can open above the first and close again, as when quitting.
            var during: Data?
            var asked = [String]()
            w.prompt = { alert in
                asked.append(alert.messageText)
                guard asked.count == 1 else { return .alertSecondButtonReturn }
                XCTAssertFalse(w.discard())
                w.autosaveNow()
                during = try? Data(contentsOf: url)
                return .alertFirstButtonReturn
            }
            w.cancelWriting()
            XCTAssertEqual(asked, ["Discard these edits?", "Discard unsaved changes?"])
            XCTAssertEqual(during, saved)
            // Discard therefore discards. Nothing reached the file.
            XCTAssertEqual(w.draft, "")
            XCTAssertEqual(try Data(contentsOf: url), saved)
            XCTAssertTrue(w.safeToClose)

            // Outside a dialog the same call saves as before.
            let next = try XCTUnwrap(w.writing?.view)
            next.insertText("Decided", replacementRange: next.selectedRange())
            w.autosaveNow()
            XCTAssertNil(w.autosaveError)
            XCTAssertEqual(try Storage.read(url).page(0).boxes.first?.text, "Decided")
        }
    }
}
