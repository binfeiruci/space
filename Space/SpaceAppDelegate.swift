import AppKit

@MainActor
final class SpaceAppDelegate: NSObject, NSApplicationDelegate {
    weak var windowRegistry: SpaceWindowRegistry?

    private var applicationShortcutMonitor: Any?
    private var terminationCheckTask: Task<Void, Never>?

    func installApplicationHandlers(for registry: SpaceWindowRegistry) {
        windowRegistry = registry
        guard applicationShortcutMonitor == nil else { return }

        applicationShortcutMonitor = NSEvent.addLocalMonitorForEvents(
            matching: .keyDown
        ) { [weak self] event in
            guard event.modifierFlags.contains(.command) else { return event }

            // TerminalView checks its own bindings before AppKit reaches the
            // main menu. Give Space's declared menu shortcuts first refusal.
            if NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
                return nil
            }

            guard let model = self?.windowRegistry?.model(for: event.window)
            else { return event }

            if let index = TerminalTabSelectionShortcut.index(for: event) {
                let selected = index == 8
                    ? model.selectLastTab()
                    : model.selectTab(at: index)
                if selected { return nil }
            }

            // Keep a physical-key fallback for shifted brackets because their
            // characters vary with the active keyboard layout.
            guard let offset = AdjacentTabShortcut.offset(for: event),
                  model.selectAdjacentTab(offset: offset)
            else { return event }
            return nil
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let applicationShortcutMonitor {
            NSEvent.removeMonitor(applicationShortcutMonitor)
        }
        applicationShortcutMonitor = nil
        terminationCheckTask?.cancel()
        terminationCheckTask = nil
        windowRegistry?.prepareForTermination()
    }

    func applicationDidResignActive(_ notification: Notification) {
        windowRegistry?.saveWorkspace()
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        if !flag, let windowRegistry {
            windowRegistry.openNewWindow()
            return false
        }
        return true
    }

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        let models = windowRegistry?.models ?? []
        guard !models.isEmpty else { return .terminateNow }
        guard terminationCheckTask == nil else {
            return .terminateLater
        }

        terminationCheckTask = Task { [weak self] in
            let prompt = await ApplicationTerminationCheck.prompt(for: models)
            guard !Task.isCancelled else { return }
            let shouldTerminate = self?.confirmApplicationTermination(
                prompt
            ) ?? true
            self?.terminationCheckTask = nil
            if shouldTerminate { self?.windowRegistry?.prepareForTermination() }
            sender.reply(toApplicationShouldTerminate: shouldTerminate)
        }
        return .terminateLater
    }

    private func confirmApplicationTermination(
        _ prompt: ApplicationTerminationPrompt
    ) -> Bool {
        guard prompt.requiresConfirmation else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Processes Are Still Running"
        alert.informativeText = prompt.informativeText
        alert.addButton(withTitle: "Quit Space")
        alert.addButton(withTitle: "Cancel")

        return alert.runModal() == .alertFirstButtonReturn
    }
}

enum ApplicationTerminationCheck {
    static func prompt(for models: [AppModel]) async -> ApplicationTerminationPrompt {
        for model in models { await model.refreshTerminalProcessStates() }
        return ApplicationTerminationPrompt(
            runningProgramNames: models.flatMap { model in
                model.terminalSessions.compactMap(\.runningForegroundProcessName)
            }
        )
    }
}

struct ApplicationTerminationPrompt {
    let runningProgramNames: [String]

    var requiresConfirmation: Bool {
        !runningProgramNames.isEmpty
    }

    var informativeText: String {
        guard requiresConfirmation else { return "" }

        let names = Array(Set(runningProgramNames)).sorted().joined(separator: ", ")
        let subject = runningProgramNames.count == 1
            ? "Running process in 1 terminal"
            : "Running processes in \(runningProgramNames.count) terminals"
        let object = runningProgramNames.count == 1 ? "it" : "them"
        return "\(subject): \(names)."
            + "\nQuitting Space will terminate \(object)."
    }
}
