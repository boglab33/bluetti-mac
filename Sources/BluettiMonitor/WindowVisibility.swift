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
