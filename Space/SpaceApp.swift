import AppKit
import SwiftUI

@main
struct SpaceApp: App {
    @NSApplicationDelegateAdaptor(SpaceAppDelegate.self)
    private var appDelegate
    @State private var registry: SpaceWindowRegistry

    init() {
        NSWindow.allowsAutomaticWindowTabbing = false
        #if DEBUG
        if let suiteName = ProcessInfo.processInfo.environment[
            "SPACE_UI_TEST_DEFAULTS_SUITE"
        ] {
            _registry = State(initialValue: SpaceWindowRegistry(
                defaults: UserDefaults(suiteName: suiteName) ?? .standard
            ))
            return
        }
        #endif
        _registry = State(initialValue: SpaceWindowRegistry())
    }

    var body: some Scene {
        WindowGroup("Space", id: "terminal", for: UUID.self) { $windowID in
            SpaceWindowRoot(
                id: windowID,
                registry: registry,
                appDelegate: appDelegate
            )
        } defaultValue: {
            registry.defaultWindowID()
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            ApplicationSettingsCommands(settings: registry.settings)
            TerminalWindowCommands(registry: registry)
        }
    }
}

private struct SpaceWindowRoot: View {
    let id: UUID
    let registry: SpaceWindowRegistry
    let appDelegate: SpaceAppDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var model: AppModel

    init(id: UUID, registry: SpaceWindowRegistry, appDelegate: SpaceAppDelegate) {
        self.id = id
        self.registry = registry
        self.appDelegate = appDelegate
        _model = State(initialValue: registry.model(for: id))
    }

    var body: some View {
        PreferredAppearanceView(settings: registry.settings) {
            ContentView()
                .environment(model)
                .background(SpaceWindowConfigurator(
                    model: model, registry: registry, id: id
                ))
                .onAppear {
                    model.startTerminalRuntimeMonitoring()
                    appDelegate.installApplicationHandlers(for: registry)
                    let openWindow = openWindow
                    registry.openWindowHandler = { id in
                        openWindow(id: "terminal", value: id)
                    }
                    registry.restoreOtherWindows(beside: id)
                }
        }
    }
}

private struct PreferredAppearanceView<Content: View>: View {
    @ObservedObject var settings: AppSettings
    let content: Content

    init(
        settings: AppSettings,
        @ViewBuilder content: () -> Content
    ) {
        self.settings = settings
        self.content = content()
    }

    var body: some View {
        content.preferredColorScheme(
            settings.appearance.colorScheme
        )
    }
}
