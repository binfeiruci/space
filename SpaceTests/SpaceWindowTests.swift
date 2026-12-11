import AppKit
import Foundation
import Testing
@testable import GhosttyTerminal
@testable import Space

@Suite(.serialized) @MainActor
struct SpaceWindowTests {
    @Test
    func windowsHaveIndependentWorkspacesAndSharedSettings() {
        let registry = SpaceWindowRegistry(defaults: TestDefaults())
        let firstID = registry.defaultWindowID()
        let first = registry.model(for: firstID)
        let secondID = UUID()
        let second = registry.model(for: secondID)
        first.openNewTerminal()
        first.splitActiveTerminal(direction: .right)
        first.setSidebarVisible(false)

        #expect(first !== second)
        #expect(first.terminalTabs.count == 2)
        #expect(first.terminalSessions.count == 3)
        #expect(second.terminalTabs.count == 1)
        #expect(second.terminalSessions.count == 1)
        #expect(second.isSidebarVisible)
        #expect(first.settings === second.settings)
        first.settings.appearance = .dark
        #expect(second.settings.appearance == .dark)

        registry.activateWindow(secondID)
        #expect(registry.activeModel === second)
        registry.activeModel?.openNewTerminal()
        #expect(second.terminalTabs.count == 2)
        registry.activateWindow(firstID)
        #expect(registry.activeModel === first)
    }

    @Test
    func restoresEachWindowsTabsSplitsFocusDirectoriesAndFrame() throws {
        let defaults = TestDefaults()
        let registry = SpaceWindowRegistry(defaults: defaults)
        let firstID = registry.defaultWindowID()
        let first = registry.model(for: firstID)
        let firstTabID = try #require(first.activeTabID)
        first.splitActiveTerminal(direction: .left)
        first.splitActiveTerminal(direction: .down)
        let splitTab = try #require(first.activeTerminalTab)
        if case let .split(id, _, _, _, _) = splitTab.root {
            first.updateSplitRatio(0.3, for: id)
        }
        let paths = ["/tmp", "/", FileManager.default.homeDirectoryForCurrentUser.path]
        for (session, path) in zip(first.terminalSessions, paths) {
            session.terminal.terminalDidChangeWorkingDirectory(path)
        }
        let savedDirectories = Dictionary(uniqueKeysWithValues:
            first.terminalSessions.map { ($0.id, $0.currentWorkingDirectoryURL) }
        )
        let savedRoot = try #require(first.activeTerminalTab?.root)
        let savedFocus = first.activeTerminalID
        first.openNewTerminal()
        first.addTabDivider(after: firstTabID)
        first.selectTab(firstTabID)
        first.setSidebarVisible(false)

        let secondID = UUID()
        let second = registry.model(for: secondID)
        second.activeTerminalSession?.terminal.terminalDidChangeWorkingDirectory("/")
        registry.activateWindow(secondID)
        let frame = NSRect(x: 100, y: 200, width: 900, height: 600)
        registry.updateFrame(frame, for: firstID)
        // Saving from one model must save every window without overwriting them.
        second.saveWorkspace()

        let restored = SpaceWindowRegistry(defaults: defaults)
        #expect(restored.windowIDs == [firstID, secondID])
        #expect(restored.activeWindowID == secondID)
        let restoredFirst = restored.model(for: firstID)
        #expect(restoredFirst.terminalTabs.count == 2)
        #expect(restoredFirst.terminalSessions.count == 4)
        #expect(restoredFirst.tabSidebarItems[1].dividerID != nil)
        #expect(restoredFirst.activeTerminalTab?.root == savedRoot)
        #expect(restoredFirst.activeTerminalID == savedFocus)
        #expect(!restoredFirst.isSidebarVisible)
        #expect(restored.savedFrame(for: firstID) == frame)
        for (id, directory) in savedDirectories {
            #expect(restoredFirst.terminalSession(id: id)?.currentWorkingDirectoryURL
                == directory)
        }
        let restoredSecond = restored.model(for: secondID)
        #expect(restoredSecond.terminalTabs.count == 1)
        #expect(restoredSecond.activeTerminalSession?.currentWorkingDirectoryURL.path == "/")
    }

    @Test
    func migratesLegacyWorkspaceWithoutDuplicatingItInNewWindows() {
        let defaults = TestDefaults()
        // This is the original on-disk schema, without split or window fields.
        defaults.set(Data("""
            {"items":[{"kind":"tab","workingDirectoryPath":"/tmp","isActive":true},
            {"kind":"divider","isActive":false},
            {"kind":"tab","workingDirectoryPath":"/","isActive":false}]}
            """.utf8), forKey: "terminal.workspace")
        let registry = SpaceWindowRegistry(defaults: defaults)
        let first = registry.model(for: registry.defaultWindowID())
        #expect(first.terminalTabs.count == 2)
        #expect(first.activeTerminalSession?.currentWorkingDirectoryURL.path == "/tmp")
        #expect(first.tabSidebarItems[1].dividerID != nil)
        let second = registry.model(for: UUID())
        #expect(second.terminalTabs.count == 1)
        #expect(second.activeTerminalSession?.currentWorkingDirectoryURL
            == FileManager.default.homeDirectoryForCurrentUser)
    }

    @Test
    func closingWindowOnlyChecksItsOwnProcessesAndAllowsCancellation() throws {
        let registry = SpaceWindowRegistry(defaults: TestDefaults())
        let first = registry.model(for: registry.defaultWindowID())
        let second = registry.model(for: UUID())
        first.activeTerminalSession?.updateProcessState(.init(name: "ssh", workingDirectory: nil))
        var firstClosed = false
        var secondClosed = false
        first.closeWindowHandler = { firstClosed = true }
        second.closeWindowHandler = { secondClosed = true }
        second.requestCloseWindow()
        #expect(secondClosed)
        #expect(second.alertRequest == nil)
        #expect(!firstClosed)
        first.requestCloseWindow()
        #expect(first.alertRequest?.message.contains("ssh") == true)
        first.dismissAlert()
        #expect(!firstClosed)
        first.requestCloseWindow()
        let alert = try #require(first.alertRequest)
        first.confirmAlert(alert)
        #expect(firstClosed)
    }

    @Test
    func closedWindowsAreRemovedAndTerminatingWindowsArePreserved() {
        let defaults = TestDefaults()
        let registry = SpaceWindowRegistry(defaults: defaults)
        let firstID = registry.defaultWindowID()
        let first = registry.model(for: firstID)
        let secondID = UUID()
        _ = registry.model(for: secondID)
        registry.closeWindow(firstID)
        #expect(first.terminalSessions.isEmpty)
        #expect(registry.windowIDs == [secondID])
        #expect(SpaceWindowRegistry(defaults: defaults).windowIDs == [secondID])
        registry.prepareForTermination()
        registry.closeWindow(secondID)
        #expect(SpaceWindowRegistry(defaults: defaults).windowIDs == [secondID])
    }

    @Test
    func startupRestoresOtherWindowsOnceAndReopenCreatesAFreshWindow() {
        let registry = SpaceWindowRegistry(defaults: TestDefaults())
        let firstID = registry.defaultWindowID()
        let secondID = UUID()
        _ = registry.model(for: secondID)
        var opened: [UUID] = []
        registry.openWindowHandler = { opened.append($0) }
        registry.restoreOtherWindows(beside: firstID)
        registry.restoreOtherWindows(beside: secondID)
        #expect(opened == [secondID])
        registry.closeWindow(firstID)
        registry.closeWindow(secondID)
        registry.openNewWindow()
        #expect(opened.count == 2)
        #expect(![firstID, secondID].contains(opened[1]))
        #expect(registry.model(for: opened[1]).terminalTabs.count == 1)
    }
}
