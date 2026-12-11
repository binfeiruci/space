import AppKit
import SwiftUI

struct SpaceWindowConfigurator: NSViewRepresentable {
    let model: AppModel
    let registry: SpaceWindowRegistry
    let id: UUID

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, registry: registry, id: id)
    }

    func makeNSView(context: Context) -> NSView {
        let view = AttachmentView()
        view.onWindowChange = { [weak coordinator = context.coordinator] window in
            DispatchQueue.main.async { [weak window] in
                if let window { coordinator?.attach(to: window) }
            }
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class AttachmentView: NSView {
        var onWindowChange: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindowChange?(window) }
        }
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        private let model: AppModel
        private let registry: SpaceWindowRegistry
        private let id: UUID
        private weak var window: NSWindow?
        private weak var originalDelegate: (any NSWindowDelegate)?
        private var closeApproved = false
        private var closeCheckTask: Task<Void, Never>?

        init(model: AppModel, registry: SpaceWindowRegistry, id: UUID) {
            self.model = model
            self.registry = registry
            self.id = id
        }

        func attach(to window: NSWindow) {
            guard self.window !== window else { return }
            self.window = window
            originalDelegate = window.delegate
            window.delegate = self
            window.tabbingMode = .disallowed
            window.isRestorable = false
            window.setAccessibilityIdentifier(id.uuidString)
            if let frame = registry.savedFrame(for: id),
               NSScreen.screens.contains(where: {
                   $0.visibleFrame.intersects(frame)
               }) {
                window.setFrame(frame, display: false)
            }
            model.closeWindowHandler = { [weak self] in
                self?.closeApproved = true
                self?.closeWindowWhenReady()
            }
            if window.isKeyWindow { registry.activateWindow(id) }
            registry.updateFrame(window.frame, for: id)
            registry.attachWindow(window, id: id)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if closeApproved || registry.isTerminating {
                return originalDelegate?.windowShouldClose?(sender) ?? true
            }
            guard closeCheckTask == nil else { return false }
            closeCheckTask = Task { [weak self] in
                guard let self else { return }
                await model.refreshTerminalProcessStates()
                guard !Task.isCancelled else { return }
                model.requestCloseWindow()
                closeCheckTask = nil
            }
            return false
        }

        private func closeWindowWhenReady() {
            guard closeApproved else { return }
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window, window.attachedSheet == nil else { return }
                window.performClose(nil)
            }
        }

        func windowDidEndSheet(_ notification: Notification) {
            originalDelegate?.windowDidEndSheet?(notification)
            // SwiftUI dismisses its confirmation sheet after the action returns.
            closeWindowWhenReady()
        }

        func windowWillClose(_ notification: Notification) {
            window = nil
            closeCheckTask?.cancel()
            closeCheckTask = nil
            model.closeWindowHandler = nil
            originalDelegate?.windowWillClose?(notification)
            registry.closeWindow(id)
        }

        func windowDidBecomeKey(_ notification: Notification) {
            DispatchQueue.main.async { [weak self] in
                guard let self, window?.isKeyWindow == true else { return }
                registry.activateWindow(id)
            }
            originalDelegate?.windowDidBecomeKey?(notification)
        }

        func windowDidMove(_ notification: Notification) {
            if let window { registry.updateFrame(window.frame, for: id) }
            originalDelegate?.windowDidMove?(notification)
        }

        func windowDidResize(_ notification: Notification) {
            if let window { registry.updateFrame(window.frame, for: id) }
            originalDelegate?.windowDidResize?(notification)
        }

        // SwiftUI still receives the delegate callbacks it uses to manage
        // scenes, full screen, focus, and window restoration.
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector)
                || originalDelegate?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            if originalDelegate?.responds(to: selector) == true {
                return originalDelegate
            }
            return super.forwardingTarget(for: selector)
        }
    }
}
