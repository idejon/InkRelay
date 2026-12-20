import MantaKit
import SwiftUI

/// Gestures are measured in Manta pixels after removing the display zoom.
struct TextPlacement {
    let x: Int
    let y: Int
    let width: Int

    init?(anchor: Region, height: Int, start: CGPoint, end: CGPoint, grip: CGFloat) {
        guard (0...CGFloat(Canvas.width)).contains(start.x), (0...CGFloat(Canvas.height)).contains(start.y),
            end.x.isFinite, end.y.isFinite, grip.isFinite, grip > 0
        else { return nil }
        let endX = min(CGFloat(Canvas.width), max(0, end.x))
        let endY = min(CGFloat(Canvas.height), max(0, end.y))
        let dx = endX - start.x
        let dy = endY - start.y
        let bounds = CGRect(x: anchor.x, y: anchor.y, width: anchor.width, height: height)
        let resize = abs(start.x - bounds.maxX) <= grip && abs(start.y - bounds.midY) <= grip
        let minimum = min(128, anchor.width)
        if resize {
            x = anchor.x
            y = anchor.y
            width = max(minimum, min(Canvas.width - x, anchor.width + Int(dx.rounded())))
        } else {
            let inside = bounds.contains(start)
            let left = inside ? anchor.x + Int(dx.rounded()) : Int(min(start.x, endX))
            let top = inside ? anchor.y + Int(dy.rounded()) : Int(min(start.y, endY))
            x = min(Canvas.width - minimum, max(0, left))
            y = min(Canvas.height - min(height, Canvas.height), max(0, top))
            let requestedWidth = !inside && abs(dx) >= CGFloat(minimum) ? Int(abs(dx)) : anchor.width
            width = min(Canvas.width - x, requestedWidth)
        }
    }
}

extension Workspace {
    var canMoveText: Bool { tool == .text && writing != nil && !draft.isEmpty }
    var placementWarning: Bool {
        canMoveText && (message == NoteError.textOverlap.localizedDescription || writing?.overflows == true)
    }

    func toggleMoveText() {
        guard canMoveText else { return }
        movingText.toggle()
        moveHint = nil
        if !movingText, let view = writing?.view { view.window?.makeFirstResponder(view) }
    }

    func dropText(_ placement: TextPlacement) {
        guard movingText, canMoveText, let session = writing, let page else { return }
        let height = MeetingLayout.height(session.content, width: placement.width)
        guard height <= Canvas.height else {
            moveHint = "The text is too tall. Widen it or reduce the font size."
            return
        }
        do {
            let target = try Region(
                placement.x, min(placement.y, Canvas.height - height), placement.width, height)
            try page.validatePlacement(target, replacing: boxID)
            if target.x != session.anchor.x || target.y != session.anchor.y
                || target.width != session.anchor.width
            {
                session.relocate(to: target)
            }
            movingText = false
            moveHint = nil
            session.view.window?.makeFirstResponder(session.view)
        } catch {
            moveHint =
                (error as? NoteError) == .textOverlap
                ? "That spot is occupied. Drag across a blank area to set a narrower width."
                : error.localizedDescription
        }
    }
}

/// Capture a move above both the TextKit editor and the paper. An ordinary
/// click or drag still belongs to NSTextView when move mode is off.
struct MoveSurface: NSViewRepresentable {
    let session: WritingSession
    let scale: CGFloat
    @Binding var preview: TextPlacement?
    let drop: (TextPlacement) -> Void

    final class Surface: NSView {
        var input: MoveSurface?
        private var start: CGPoint?
        override var isFlipped: Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(visibleRect, cursor: .openHand)
        }

        private func point(_ event: NSEvent) -> CGPoint {
            let p = convert(event.locationInWindow, from: nil)
            return CGPoint(
                x: p.x * CGFloat(Canvas.width) / bounds.width,
                y: p.y * CGFloat(Canvas.height) / bounds.height)
        }
        private func target(_ event: NSEvent) -> TextPlacement? {
            guard let input, let start else { return nil }
            return TextPlacement(
                anchor: input.session.anchor, height: input.session.height,
                start: start, end: point(event), grip: 14 / input.scale)
        }
        override func mouseDown(with event: NSEvent) {
            start = point(event)
        }
        override func mouseDragged(with event: NSEvent) {
            autoscroll(with: event)
            input?.preview = target(event)
        }
        override func mouseUp(with event: NSEvent) {
            let destination = target(event)
            start = nil
            input?.preview = nil
            if let destination { input?.drop(destination) }
        }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.input = self }
}
