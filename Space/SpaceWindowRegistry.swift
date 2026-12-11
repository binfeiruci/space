import AppKit
import Combine
import Foundation

@MainActor
final class SpaceWindowRegistry: ObservableObject {
    private struct WindowState {
        let id: UUID
        let model: AppModel
        var frame: String?
        weak var window: NSWindow?
    }

    private struct SavedWindow: Codable {
        let id: UUID
        let workspace: TerminalWorkspaceStore.Snapshot
        let frame: String?
    }

    private struct Snapshot: Codable {
        let windows: [SavedWindow]
        let activeWindowID: UUID?
    }

    let settings: AppSettings
    @Published private(set) var activeWindowID: UUID?
    private(set) var isTerminating = false
    var openWindowHandler: ((UUID) -> Void)?

    private var windows: [WindowState] = []
    private let defaults: any PreferencesStoring
    private var restoringWindowIDs: Set<UUID> = []
    private var restoringActiveWindowID: UUID?
    private var initialWindowRequested = false
    private var restorationStarted = false

    init(defaults: any PreferencesStoring = UserDefaults.standard) {
        self.defaults = defaults
        settings = AppSettings(defaults: defaults)
        if let data = defaults.data(forKey: Self.key),
           let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            for saved in snapshot.windows where windowState(for: saved.id) == nil {
                addWindow(id: saved.id, workspace: saved.workspace, frame: saved.frame)
            }
            activeWindowID = snapshot.activeWindowID
        } else if let legacy = TerminalWorkspaceStore(defaults: defaults).load() {
            addWindow(id: UUID(), workspace: legacy)
        }
        if windows.isEmpty { addWindow(id: UUID(), workspace: nil) }
        if activeModel == nil { activeWindowID = windows.first?.id }
        restoringWindowIDs = Set(windowIDs)
        restoringActiveWindowID = activeWindowID
    }

    var windowIDs: [UUID] { windows.map(\.id) }
    var models: [AppModel] { windows.map(\.model) }

    var activeModel: AppModel? {
        activeWindowID.flatMap { windowState(for: $0)?.model }
    }

    func defaultWindowID() -> UUID {
        guard !initialWindowRequested else { return UUID() }
        initialWindowRequested = true
        return activeWindowID ?? windows.first?.id ?? UUID()
    }

    func model(for id: UUID) -> AppModel {
        windowState(for: id)?.model ?? addWindow(id: id, workspace: nil)
    }

    func model(for window: NSWindow?) -> AppModel? {
        guard let window else { return nil }
        return windows.first { $0.window === window }?.model
    }

    func restoreOtherWindows(beside id: UUID) {
        guard !restorationStarted else { return }
        restorationStarted = true
        for otherID in windowIDs where otherID != id {
            openWindowHandler?(otherID)
        }
    }

    func createWindow() -> UUID {
        let id = UUID()
        addWindow(id: id, workspace: nil)
        return id
    }

    func openNewWindow() {
        openWindowHandler?(createWindow())
    }

    func requestCloseActiveWindow() {
        activeWindowID.flatMap { windowState(for: $0)?.window }?.performClose(nil)
    }

    func activateWindow(_ id: UUID) {
        guard activeWindowID != id, windowState(for: id) != nil else { return }
        activeWindowID = id
    }

    func attachWindow(_ window: NSWindow, id: UUID) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[index].window = window
        guard let activeID = restoringActiveWindowID,
              restoringWindowIDs.allSatisfy({ windowState(for: $0)?.window != nil })
        else { return }
        restoringActiveWindowID = nil
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.windowState(for: activeID)?.window else { return }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func savedFrame(for id: UUID) -> NSRect? {
        guard let value = windowState(for: id)?.frame else { return nil }
        let frame = NSRectFromString(value)
        guard frame.width.isFinite, frame.height.isFinite,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width >= 300, frame.height >= 200
        else { return nil }
        return frame
    }

    func updateFrame(_ frame: NSRect, for id: UUID) {
        guard !isTerminating,
              let index = windows.firstIndex(where: { $0.id == id })
        else { return }
        windows[index].frame = NSStringFromRect(frame)
    }

    func closeWindow(_ id: UUID) {
        guard !isTerminating,
              let index = windows.firstIndex(where: { $0.id == id })
        else { return }
        let closed = windows.remove(at: index)
        if activeWindowID == id { activeWindowID = windows.last?.id }
        closed.model.dispose()
        saveWorkspace()
    }

    func saveWorkspace() {
        let snapshot = Snapshot(
            windows: windows.map {
                SavedWindow(id: $0.id, workspace: $0.model.workspaceSnapshot(), frame: $0.frame)
            },
            activeWindowID: activeWindowID
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: Self.key)
    }

    func prepareForTermination() {
        saveWorkspace()
        isTerminating = true
        for model in models { model.stopTerminalRuntimeMonitoring() }
    }

    private func windowState(for id: UUID) -> WindowState? {
        windows.first { $0.id == id }
    }

    @discardableResult
    private func addWindow(
        id: UUID,
        workspace: TerminalWorkspaceStore.Snapshot?,
        frame: String? = nil
    ) -> AppModel {
        let model = AppModel(
            defaults: defaults,
            settings: settings,
            initialWorkspace: workspace,
            restoresSavedWorkspace: false
        )
        windows.append(WindowState(id: id, model: model, frame: frame))
        model.workspaceSaveHandler = { [weak self] in self?.saveWorkspace() }
        return model
    }

    private static let key = "terminal.windows"
}
