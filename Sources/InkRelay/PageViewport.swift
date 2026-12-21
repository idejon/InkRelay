import MantaKit
import SwiftUI

/// All zoom values are relative to fitting one portrait page in the available space.
/// This state belongs to the editor window and never enters a notebook snapshot.
struct PageViewport: Equatable {
    enum Zoom: Equatable {
        case writing, page, width
        case manual(CGFloat)
    }

    static let margin: CGFloat = 18
    var size: CGSize = .zero
    var zoom: Zoom = .writing
    var fullScreen = false
    private var windowPages = true
    private var fullScreenPages = false

    var showsPages: Bool {
        get { fullScreen ? fullScreenPages : windowPages }
        set {
            if fullScreen { fullScreenPages = newValue } else { windowPages = newValue }
        }
    }

    private var widthScale: CGFloat { usable(size.width) / CGFloat(Canvas.width) }
    private var pageScale: CGFloat { min(widthScale, usable(size.height) / CGFloat(Canvas.height)) }

    private func usable(_ dimension: CGFloat) -> CGFloat {
        // A window can briefly have no drawable area during a transition.
        dimension.isFinite ? max(32, dimension - 2 * Self.margin) : 32
    }

    var factor: CGFloat {
        switch zoom {
        case .writing: min(fullScreen ? 1.6 : 1.25, widthScale / pageScale)
        case .page: 1
        case .width: widthScale / pageScale
        case .manual(let value): limited(value)
        }
    }

    private func limited(_ value: CGFloat) -> CGFloat {
        value.isFinite ? min(max(4, widthScale / pageScale), max(0.5, value)) : 1
    }

    func scale(in area: CGSize, pinch: CGFloat = 1) -> CGFloat {
        var layout = self
        layout.size = area
        if pinch != 1 { layout.magnify(pinch) }
        return layout.pageScale * layout.factor
    }

    mutating func magnify(_ multiplier: CGFloat) {
        guard multiplier.isFinite, multiplier > 0 else { return }
        zoom = .manual(limited(factor * multiplier))
    }

    mutating func step(_ direction: CGFloat) {
        zoom = .manual(limited(factor + direction * 0.1))
    }

    var label: String {
        switch zoom {
        case .writing: "Writing"
        case .page: "Fit Page"
        case .width: "Fit Width"
        case .manual: Double(factor).formatted(.percent.precision(.fractionLength(0)))
        }
    }
}

/// Follow only the editor, including windows restored directly into full screen.
struct WindowModeReader: NSViewRepresentable {
    let model: Workspace

    final class Reader: NSView {
        weak var model: Workspace?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            model?.window = window
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                center.addObserver(self, selector: #selector(modeChanged(_:)), name: name, object: window)
            }
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window else { return }
                self?.setFullScreen(window.styleMask.contains(.fullScreen))
            }
        }

        @objc private func modeChanged(_ event: Notification) {
            setFullScreen(event.name == NSWindow.didEnterFullScreenNotification)
        }

        private func setFullScreen(_ enabled: Bool) {
            guard let model, model.viewport.fullScreen != enabled else { return }
            model.viewport.fullScreen = enabled
        }
    }

    func makeNSView(context: Context) -> Reader {
        let reader = Reader()
        reader.model = model
        return reader
    }

    func updateNSView(_ view: Reader, context: Context) {}
}
