import AppKit
import XCTest

@testable import InkRelay
@testable import MantaKit

final class ListNumberingTests: XCTestCase {
    /// Apply an edit and the renumbering it implies, as the editor does.
    private func edit(_ text: String, _ range: NSRange, _ replacement: String) -> String {
        let before = text as NSString
        let after = NSMutableString(string: before.replacingCharacters(in: range, with: replacement))
        for fix in ListNumbering.fixes(before: before, replacing: range, with: replacement).reversed() {
            after.replaceCharacters(in: fix.range, with: fix.digits)
        }
        return after as String
    }

    private func insert(_ addition: String, at location: Int, in text: String) -> String {
        edit(text, NSRange(location: location, length: 0), addition)
    }

    private func delete(_ fragment: String, in text: String) -> String {
        edit(text, (text as NSString).range(of: fragment), "")
    }

    func testNewItemShiftsTheItemsBelow() {
        XCTAssertEqual(insert("\n2. ", at: 4, in: "1. a\n2. b\n3. c"), "1. a\n2. \n3. b\n4. c")
        XCTAssertEqual(insert("\n2. ", at: 6, in: "1. agenda\n2. b"), "1. age\n2. nda\n3. b")
        XCTAssertEqual(insert("\n32. ", at: 5, in: "31. a\n32. b"), "31. a\n32. \n33. b")
        XCTAssertEqual(insert("\n10. ", at: 4, in: "9. a\n10. b\n11. c"), "9. a\n10. \n11. b\n12. c")
    }

    func testRemovedItemClosesTheGap() {
        XCTAssertEqual(delete("2. b\n", in: "1. a\n2. b\n3. c\n4. d"), "1. a\n2. c\n3. d")
        XCTAssertEqual(delete("5. a\n", in: "5. a\n6. b\n7. c"), "5. b\n6. c")
        XCTAssertEqual(delete("2. b\n3. c\n", in: "1. a\n2. b\n3. c\n4. d"), "1. a\n2. d")
        // Joining two items removes one of them.
        XCTAssertEqual(edit("1. a\n2. b\n3. c", NSRange(location: 4, length: 1), ""), "1. a2. b\n2. c")
        // Deleting the space after a marker takes the line out of the list.
        XCTAssertEqual(edit("1. a\n2. b\n3. c", NSRange(location: 7, length: 1), ""), "1. a\n2.b\n2. c")
        XCTAssertEqual(edit("1. a\n2. b\n3. c", NSRange(location: 2, length: 1), ""), "1.a\n1. b\n2. c")
    }

    func testARetypedMarkerRestoresTheItemsBelow() {
        // A slip of the Delete key inside a marker, then the correction.
        var text = edit("1. a\n2. b\n3. c", NSRange(location: 5, length: 1), "")
        XCTAssertEqual(text, "1. a\n. b\n2. c")
        text = insert("2", at: 5, in: text)
        XCTAssertEqual(text, "1. a\n2. b\n3. c")
        text = edit(text, NSRange(location: 7, length: 1), "")
        XCTAssertEqual(text, "1. a\n2.b\n2. c")
        text = insert(" ", at: 7, in: text)
        XCTAssertEqual(text, "1. a\n2. b\n3. c")
        // A marker typed above a list that starts with another number is the writer's own.
        XCTAssertEqual(insert(" ", at: 7, in: "1. a\n2.b\n5. c"), "1. a\n2. b\n5. c")
        XCTAssertEqual(insert(" ", at: 2, in: "7.b\n1. x\n2. y"), "7. b\n1. x\n2. y")
        XCTAssertEqual(insert(" ", at: 2, in: "2.b\n    2. x"), "2. b\n    2. x")
    }

    func testSeparatorsDigitWidthsAndLimits() {
        XCTAssertEqual(
            insert("\r\n2. ", at: 4, in: "1. a\r\n2. b\r\n3. c"), "1. a\r\n2. \r\n3. b\r\n4. c")
        XCTAssertEqual(insert("\u{2029}2. ", at: 4, in: "1. a\u{2029}2. b"), "1. a\u{2029}2. \u{2029}3. b")
        // Nine becomes ten, and the ranges after it still line up.
        XCTAssertEqual(insert("\n9. ", at: 4, in: "8. a\n9. b\n10. c"), "8. a\n9. \n10. b\n11. c")
        XCTAssertEqual(delete("9. b\n", in: "8. a\n9. b\n10. c\n11. d"), "8. a\n9. c\n10. d")
        // Pasted lines, and a selection across several items.
        XCTAssertEqual(insert("\n2. x\n3. y", at: 4, in: "1. a\n2. b"), "1. a\n2. x\n3. y\n4. b")
        XCTAssertEqual(edit("1. a\n2. b\n3. c\n4. d", NSRange(location: 3, length: 11), "z"), "1. z\n2. d")
        // A line separator before a marker is text. It is never taken for a digit.
        XCTAssertEqual(
            insert("\n2. ", at: 4, in: "1. a\n\u{2028}2. b\n3. c"), "1. a\n2. \n\u{2028}2. b\n3. c")
        // A marker holds seven digits. Past that nothing is renumbered.
        XCTAssertEqual(
            insert("\n9999999. ", at: 10, in: "9999998. a\n9999999. b"),
            "9999998. a\n9999999. \n9999999. b")
        // AppKit's missing range must not overflow.
        let missing = NSRange(location: NSNotFound, length: 1)
        XCTAssertEqual(ListNumbering.fixes(before: "1. a", replacing: missing, with: ""), [])
        XCTAssertFalse(ListNumbering.mayRenumber("1. a", replacing: missing, with: "\n"))
    }

    func testWriterChosenNumbersStay() {
        // Agenda numbers that never counted by one are not a sequence to repair.
        XCTAssertEqual(insert("\n4. ", at: 9, in: "3. Budget\n7. Hiring"), "3. Budget\n4. \n7. Hiring")
        XCTAssertEqual(delete("note\n", in: "3. Budget\nnote\n7. Hiring"), "3. Budget\n7. Hiring")
        // Retyping one number is deliberate, even in a counting list.
        XCTAssertEqual(edit("1. a\n2. b\n3. c", NSRange(location: 5, length: 1), "7"), "1. a\n7. b\n3. c")
        XCTAssertEqual(insert("0", at: 1, in: "1. a\n2. b"), "10. a\n2. b")
        // Zero-padded lists keep their width.
        XCTAssertEqual(insert("\n02. ", at: 5, in: "01. a\n02. b"), "01. a\n02. \n02. b")
    }

    func testListsStaySeparate() {
        // Typing above a list never joins it to an earlier one.
        XCTAssertEqual(insert("\n", at: 11, in: "5. e\nAgenda\n1. a\n2. b"), "5. e\nAgenda\n\n1. a\n2. b")
        XCTAssertEqual(insert("\n", at: 6, in: "Agenda\n1. a\n2. b"), "Agenda\n\n1. a\n2. b")
        // A blank line ends a list.
        XCTAssertEqual(
            insert("\n2. ", at: 4, in: "1. a\n2. b\n\n1. x\n2. y"), "1. a\n2. \n3. b\n\n1. x\n2. y")
        // Deleting the line between two lists leaves both as the writer numbered them.
        XCTAssertEqual(delete("plain\n", in: "1. a\n2. b\nplain\n1. x\n2. y"), "1. a\n2. b\n1. x\n2. y")
        // Bullets and plain text are never renumbered.
        XCTAssertEqual(insert("\n• ", at: 3, in: "• a\n• b"), "• a\n• \n• b")
        XCTAssertEqual(insert("\n", at: 1, in: "a\nb"), "a\n\nb")
    }

    func testNestedListsCountOnTheirOwn() {
        let nested = "1. a\n    1. x\n    2. y\n2. b\n3. c"
        XCTAssertEqual(insert("\n2. ", at: 4, in: nested), "1. a\n2. \n    1. x\n    2. y\n3. b\n4. c")
        XCTAssertEqual(
            insert("\n    2. ", at: 13, in: nested), "1. a\n    1. x\n    2. \n    3. y\n2. b\n3. c")
        XCTAssertEqual(delete("    1. x\n", in: nested), "1. a\n    1. y\n2. b\n3. c")
        // Indenting an item makes it part of the one above.
        XCTAssertEqual(
            edit("1. a\n2. b\n3. c", NSRange(location: 5, length: 5), "    2. b\n"), "1. a\n    2. b\n2. c")
        // One to three spaces do not nest a line.
        XCTAssertEqual(insert("\n 2. ", at: 4, in: "1. a\n 2. b"), "1. a\n 2. \n 3. b")
    }

    func testOnlyRelevantEditsCopyTheText() {
        let text = "1. first\n2. second\nplain" as NSString
        XCTAssertFalse(ListNumbering.mayRenumber(text, replacing: NSRange(location: 6, length: 0), with: "x"))
        XCTAssertFalse(
            ListNumbering.mayRenumber(text, replacing: NSRange(location: 20, length: 0), with: "x"))
        XCTAssertTrue(ListNumbering.mayRenumber(text, replacing: NSRange(location: 6, length: 0), with: "\n"))
        XCTAssertTrue(ListNumbering.mayRenumber(text, replacing: NSRange(location: 8, length: 1), with: ""))
        XCTAssertTrue(ListNumbering.mayRenumber(text, replacing: NSRange(location: 10, length: 1), with: ""))
        XCTAssertFalse(
            ListNumbering.mayRenumber(text, replacing: NSRange(location: 99, length: 0), with: "\n"))
        // Only the marker position of a plain line directly above an item matters.
        let above = "note here\n1. first" as NSString
        XCTAssertTrue(ListNumbering.mayRenumber(above, replacing: NSRange(location: 2, length: 0), with: " "))
        XCTAssertFalse(
            ListNumbering.mayRenumber(above, replacing: NSRange(location: 9, length: 0), with: "x"))
        XCTAssertEqual(
            ListNumbering.fixes(before: text, replacing: NSRange(location: 99, length: 1), with: ""), [])
        XCTAssertEqual(
            ListNumbering.fixes(before: "", replacing: NSRange(location: 0, length: 0), with: "\n"), [])
    }

    func testNextNumberContinuesTheListAbove() {
        let text = "1. a\n2. b\nc\n\nd\n    e" as NSString
        XCTAssertEqual(ListNumbering.nextNumber(in: text, before: 10, indent: ""), 3)
        XCTAssertEqual(ListNumbering.nextNumber(in: text, before: 13, indent: ""), 1)
        XCTAssertEqual(ListNumbering.nextNumber(in: text, before: 15, indent: "    "), 1)
        XCTAssertEqual(ListNumbering.nextNumber(in: text, before: 0, indent: ""), 1)
        // A nested line above belongs to the item before it.
        XCTAssertEqual(ListNumbering.nextNumber(in: "1. a\n    note\nb", before: 14, indent: ""), 2)
    }

    @MainActor
    private func session(_ text: String, caret: Int) throws -> WritingSession {
        let session = WritingSession(anchor: try Region(112, 96, 1696, 88), text: text)
        session.view.setSelectedRange(NSRange(location: caret, length: 0))
        return session
    }

    @MainActor
    func testReturnBeforeTheTextAddsAnItemAbove() async throws {
        // Each case put two markers on one line before this was fixed.
        var w = try session("• foo", caret: 0)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "• \n• foo")
        XCTAssertEqual(w.view.selectedRange(), NSRange(location: 3, length: 0))

        w = try session("1. foo\n2. bar", caret: 1)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "1. \n2. foo\n3. bar")

        w = try session("    ☑ done", caret: 2)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "    ☐ \n    ☑ done")

        // The new item keeps the writer's number style.
        w = try session("01. foo", caret: 0)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "01. \n01. foo")

        // Directly after the marker the item splits as before.
        w = try session("1. foo", caret: 3)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "1. \n2. foo")

        // An empty item still ends the list.
        w = try session("• a\n• ", caret: 4)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "• a\n")
    }

    @MainActor
    func testReturnKeepsTheWritersBullet() async throws {
        let w = try session("- first", caret: 7)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "- first\n- ")
    }

    @MainActor
    func testTypingKeepsANumberedListInOrder() async throws {
        let w = try session("1. a\n2. b\n3. c", caret: 4)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "1. a\n2. \n3. b\n4. c")
        // The caret stays in the new item, ready for its text.
        XCTAssertEqual(w.view.selectedRange(), NSRange(location: 8, length: 0))
        w.view.insertText("new", replacementRange: w.view.selectedRange())
        XCTAssertEqual(w.content.string, "1. a\n2. new\n3. b\n4. c")

        // Remove the new line again by selecting it.
        w.view.insertText("", replacementRange: (w.content.string as NSString).range(of: "2. new\n"))
        XCTAssertEqual(w.content.string, "1. a\n2. b\n3. c")

        // A retyped number is kept.
        w.view.insertText("7", replacementRange: NSRange(location: 5, length: 1))
        XCTAssertEqual(w.content.string, "1. a\n7. b\n3. c")
        w.view.setSelectedRange(NSRange(location: 4, length: 0))
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "1. a\n2. \n7. b\n3. c")
    }

    @MainActor
    func testTypingRestoresAMarkerInTheEditor() async throws {
        let w = try session("1. a\n2. b\n3. c", caret: 6)
        w.view.deleteBackward(nil)
        XCTAssertEqual(w.content.string, "1. a\n. b\n2. c")
        w.view.insertText("2", replacementRange: w.view.selectedRange())
        XCTAssertEqual(w.content.string, "1. a\n2. b\n3. c")
        XCTAssertEqual(w.view.selectedRange(), NSRange(location: 6, length: 0))
    }

    @MainActor
    func testCompositionIsNotFollowed() async throws {
        // Composing over a selection that joins two items. The text is not
        // final, so the items below wait. They stay as written afterwards.
        let w = try session("1. a\n2. b\n3. c", caret: 0)
        w.view.setMarkedText(
            "x", selectedRange: NSRange(location: 1, length: 0),
            replacementRange: NSRange(location: 3, length: 4))
        XCTAssertTrue(w.view.hasMarkedText())
        XCTAssertEqual(w.content.string, "1. x b\n3. c")
        w.view.unmarkText()
        XCTAssertEqual(w.content.string, "1. x b\n3. c")
    }

    @MainActor
    func testOneUndoReversesTheEditAndItsRenumbering() async throws {
        let w = try session("1. a\n2. b\n3. c", caret: 4)
        w.view.insertNewline(nil)
        XCTAssertEqual(w.content.string, "1. a\n2. \n3. b\n4. c")
        w.view.breakUndoCoalescing()
        w.history.undo()
        XCTAssertEqual(w.content.string, "1. a\n2. b\n3. c")
        w.history.redo()
        XCTAssertEqual(w.content.string, "1. a\n2. \n3. b\n4. c")
    }

    @MainActor
    func testNumberingCommandContinuesAndRejoinsAList() async throws {
        var w = try session("1. a\n2. b\nc", caret: 10)
        w.lines(.list(.numbers))
        XCTAssertEqual(w.content.string, "1. a\n2. b\n3. c")

        // A plain line between two halves of a list joins them when numbered.
        w = try session("1. a\nb\n2. c\n3. d", caret: 5)
        w.lines(.list(.numbers))
        XCTAssertEqual(w.content.string, "1. a\n2. b\n3. c\n4. d")

        // Turning an item into plain text or a bullet closes the gap below it.
        w.view.setSelectedRange(NSRange(location: 5, length: 0))
        w.lines(.list(.numbers))
        XCTAssertEqual(w.content.string, "1. a\nb\n2. c\n3. d")
        w.view.setSelectedRange(NSRange(location: 8, length: 0))
        w.lines(.list(.bullets))
        XCTAssertEqual(w.content.string, "1. a\nb\n• c\n2. d")

        // Indenting keeps the item's own marker and renumbers the items after it.
        w = try session("1. a\n2. b\n3. c", caret: 9)
        w.view.insertTab(nil)
        XCTAssertEqual(w.content.string, "1. a\n    2. b\n2. c")

        // Known limit: outdenting keeps the item's own number and leaves the
        // parent list as written. The writer renumbers the joined list.
        w = try session("1. a\n    1. x\n2. b", caret: 12)
        w.view.insertBacktab(nil)
        XCTAssertEqual(w.content.string, "1. a\n1. x\n2. b")
    }
}
