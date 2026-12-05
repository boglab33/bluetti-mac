// Tells a SwiftUI view whether its window is on screen.
//
// The MenuBarExtra window is kept alive while the menu is closed, so its
// views keep updating. Animations must stop when nobody can see them,
// otherwise the app burns CPU in the background.

import AppKit
import SwiftUI

extension View {
    /// Sets `visible` to whether the window holding this view is on screen.
    func windowVisible(_ visible: Binding<Bool>) -> some View {
        background(WindowVisibilityReader(visible: visible))
    }
}

private struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var visible: Bool

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onChange = { visible = $0 }
        return view
    }

    func updateNSView(_ view: VisibilityView, context: Context) {
        view.onChange = { visible = $0 }
    }
}

private final class VisibilityView: NSView {
    var onChange: (Bool) -> Void = { _ in }
    private var observer: NSObjectProtocol?
    private var last: Bool?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let window else { report(false); return }
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    private func update() {
        report(window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false)
    }

    private func report(_ visible: Bool) {
        guard visible != last else { return }
        last = visible
        // Not during a SwiftUI update pass.
        DispatchQueue.main.async { [onChange] in onChange(visible) }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

// MARK: - Window size

extension View {
    /// Keeps the menu window exactly as big as this view. MenuBarExtra grows
    /// its window when the content gets taller but never shrinks it back, which
    /// leaves an empty band around the content.
    func fitsWindow() -> some View {
        background(GeometryReader { geometry in WindowFitter(size: geometry.size) })
    }
}

private struct WindowFitter: NSViewRepresentable {
    let size: CGSize

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let size = self.size
        // After the layout pass that produced `size`.
        DispatchQueue.main.async {
            guard let window = view.window, size.width > 0, size.height > 0 else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            guard abs(content.height - size.height) > 0.5 || abs(content.width - size.width) > 0.5 else { return }
            // Keep the top edge under the menu bar; the bottom moves.
            let target = NSRect(x: content.minX, y: content.maxY - size.height, width: size.width, height: size.height)
            window.setFrame(window.frameRect(forContentRect: target), display: true)
        }
    }
}
