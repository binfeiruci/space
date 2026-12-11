import AppKit
import SwiftUI

enum AdjacentTabShortcut {
    private static let leftBracketKeyCode: UInt16 = 33
    private static let rightBracketKeyCode: UInt16 = 30
    private static let relevantModifiers: NSEvent.ModifierFlags = [
        .command, .shift, .control, .option,
    ]

    static func offset(for event: NSEvent) -> Int? {
        offset(
            keyCode: event.keyCode,
            characters: event.charactersIgnoringModifiers,
            modifierFlags: event.modifierFlags
        )
    }

    static func offset(
        keyCode: UInt16,
        characters: String?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Int? {
        guard modifierFlags.intersection(relevantModifiers)
            == [.command, .shift] else { return nil }

        switch keyCode {
        case leftBracketKeyCode:
            return -1
        case rightBracketKeyCode:
            return 1
        default:
            switch characters {
            case "[", "{":
                return -1
            case "]", "}":
                return 1
            default:
                return nil
            }
        }
    }
}

enum TerminalTabSelectionShortcut {
    private static let relevantModifiers: NSEvent.ModifierFlags = [
        .command, .shift, .control, .option,
    ]

    static func index(for event: NSEvent) -> Int? {
        index(
            characters: event.charactersIgnoringModifiers,
            modifierFlags: event.modifierFlags
        )
    }

    static func index(
        characters: String?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Int? {
        guard modifierFlags.intersection(relevantModifiers) == .command,
              let characters,
              characters.count == 1,
              let digit = Int(characters),
              (1 ... 9).contains(digit) else { return nil }
        return digit - 1
    }
}

struct TerminalWindowCommands: Commands {
    @ObservedObject var registry: SpaceWindowRegistry
    private var model: AppModel? { registry.activeModel }
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appTermination) {
            Button("Quit Space") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Window") {
                openWindow(id: "terminal", value: registry.createWindow())
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("New Tab") {
                if let model { model.openNewTerminal() }
                else { openWindow(id: "terminal", value: registry.createWindow()) }
            }
            .keyboardShortcut("t", modifiers: .command)

            Divider()

            Button("Split Right") {
                model?.splitActiveTerminal(direction: .right)
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(model?.activeTerminalSession == nil)

            Button("Split Left") {
                model?.splitActiveTerminal(direction: .left)
            }
            .disabled(model?.activeTerminalSession == nil)

            Button("Split Down") {
                model?.splitActiveTerminal(direction: .down)
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(model?.activeTerminalSession == nil)

            Button("Split Up") {
                model?.splitActiveTerminal(direction: .up)
            }
            .disabled(model?.activeTerminalSession == nil)

            Divider()

            Button("Close Terminal") {
                model?.requestCloseActiveTerminal()
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(model?.activeTerminalSession == nil)

            Button("Close Window") {
                registry.requestCloseActiveWindow()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(model == nil)
        }

        CommandGroup(replacing: .saveItem) { }

        CommandGroup(after: .pasteboard) {
            Button("Find…") {
                model?.activeTerminalSession?.presentSearch()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(model?.activeTerminalSession == nil)

            Button("Find Next") {
                model?.activeTerminalSession?.navigateSearch(forward: true)
            }
            .keyboardShortcut("g", modifiers: .command)
            .disabled(model?.activeTerminalSession == nil)

            Button("Find Previous") {
                model?.activeTerminalSession?.navigateSearch(forward: false)
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(model?.activeTerminalSession == nil)
        }

        CommandGroup(replacing: .sidebar) {
            Button(model?.isSidebarVisible == true
                ? "Hide Sidebar"
                : "Show Sidebar") {
                model?.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.command, .option])
            .disabled(model?.terminalTabs.isEmpty ?? true)
        }

        CommandGroup(before: .windowArrangement) {
            Button("Previous Tab") {
                _ = model?.selectAdjacentTab(offset: -1)
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled((model?.terminalTabs.count ?? 0) < 2)

            Button("Next Tab") {
                _ = model?.selectAdjacentTab(offset: 1)
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled((model?.terminalTabs.count ?? 0) < 2)

            Divider()

            Button("Select Split Left") {
                _ = model?.selectSplit(in: .left)
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            .disabled(model?.canSelectSplit(in: .left) != true)

            Button("Select Split Right") {
                _ = model?.selectSplit(in: .right)
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled(model?.canSelectSplit(in: .right) != true)

            Button("Select Split Above") {
                _ = model?.selectSplit(in: .up)
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(model?.canSelectSplit(in: .up) != true)

            Button("Select Split Below") {
                _ = model?.selectSplit(in: .down)
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(model?.canSelectSplit(in: .down) != true)
        }
    }
}

struct ApplicationSettingsCommands: Commands {
    @ObservedObject var settings: AppSettings

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Menu("Appearance") {
                ForEach(AppearancePreference.allCases) { appearance in
                    Button {
                        settings.appearance = appearance
                    } label: {
                        if settings.appearance == appearance {
                            Label(appearance.title, systemImage: "checkmark")
                        } else {
                            Text(appearance.title)
                        }
                    }
                }
            }

            Divider()

            Button("Settings…") {
                GhosttyConfigurationFile.system.open()
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(!GhosttyConfigurationFile.system.isAvailable)
        }
    }
}
