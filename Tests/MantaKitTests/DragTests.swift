import SwiftUI
import XCTest

@testable import InkRelay
@testable import MantaKit

final class DragTests: XCTestCase {
    @MainActor
    func testDragFromText() async throws {
        let editor = Workspace()
        editor.newMeeting()
        let host = NSHostingView(rootView: Editor(model: editor))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        let session = try XCTUnwrap(editor.writing)
        let view = session.view
        view.insertText("Meeting", replacementRange: view.selectedRange())
        let old = session.anchor
        editor.toggleMoveText()
        try await Task.sleep(for: .milliseconds(120))
        if let path = ProcessInfo.processInfo.environment["INKRELAY_MOVE_PREVIEW"] {
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: path))
        }
        let start = view.convert(NSPoint(x: 14, y: 9), to: nil)
        let end = CGPoint(x: start.x, y: start.y - 100)
        let surface = try XCTUnwrap(host.hitTest(host.convert(start, from: nil)) as? MoveSurface.Surface)
        for (type, point) in [
            (NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end),
        ] {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: surface.mouseDown(with: event)
            case .leftMouseDragged: surface.mouseDragged(with: event)
            default: surface.mouseUp(with: event)
            }
        }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertFalse(editor.movingText)
        let scale = editor.viewport.scale(in: editor.viewport.size)
        XCTAssertEqual(CGFloat(session.anchor.y - old.y), 100 / scale, accuracy: 1.0)
        XCTAssertEqual(session.anchor.x, old.x)
        editor.undo()
        XCTAssertEqual(editor.draft, "Meeting")
        XCTAssertEqual(session.anchor, old)
    }
}
