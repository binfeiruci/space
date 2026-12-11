import AppKit
import Foundation
import GhosttyKit
@testable import GhosttyTerminal
import Testing
@testable import Space

private actor StubProcessInspector: TerminalProcessInspecting {
    private var statesBySessionID: [UUID: TerminalProcessState] = [:]
    private var requestCount = 0

    func processStates(
        for requests: [TerminalProcessInspector.Request]
    ) -> [UUID: TerminalProcessState] {
        requestCount += 1
        return statesBySessionID
    }

    func setStates(_ states: [UUID: TerminalProcessState]) {
        statesBySessionID = states
    }

    func requestsReceived() -> Int { requestCount }
}

@MainActor
private final class CloseCallbackDelegate: TerminalSurfaceCloseDelegate {
    var processAliveValues: [Bool] = []

    func terminalDidClose(processAlive: Bool) {
        processAliveValues.append(processAlive)
    }
}

@Suite(.serialized)
struct SpaceTests {
    @Test
    func scrollbarMetricsClampTheVisibleScrollbackRange() {
        let middle = TerminalScrollbarMetrics(total: 200, offset: 75, visible: 50)
        #expect(middle.offset == 75)
        #expect(middle.visible == 50)
        #expect(middle.maximumOffset == 150)

        let bottom = TerminalScrollbarMetrics(total: 200, offset: 200, visible: 50)
        #expect(bottom.offset == 150)

        let empty = TerminalScrollbarMetrics(total: 0, offset: 0, visible: 50)
        #expect(empty.maximumOffset == 0)
        #expect(empty.offset == 0)
        #expect(empty.visible == 0)
    }

    @Test @MainActor
    func scrollbarCallbacksUpdateAndResetTheViewsCachedMetrics() {
        let view = TerminalView(frame: .zero)
        var lastUpdate: TerminalScrollbarMetrics?
        view.onScrollbarChange = { lastUpdate = $0 }
        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_SCROLLBAR
        action.action.scrollbar = ghostty_action_scrollbar_s(
            total: 200, offset: 75, len: 50
        )

        view.core.bridge.handleAction(action)

        let expected = TerminalScrollbarMetrics(total: 200, offset: 75, visible: 50)
        #expect(view.scrollbarMetrics == expected)
        #expect(lastUpdate == expected)

        view.core.freeSurface()

        #expect(view.scrollbarMetrics.total == 0)
        #expect(lastUpdate?.total == 0)
    }

    @Test @MainActor
    func terminalScrollbarOverlaysTheFullWidthViewport() async throws {
        let session = TerminalSession(
            workingDirectoryURL: FileManager.default.homeDirectoryForCurrentUser
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [], backing: .buffered, defer: false
        )
        let container = SpaceTerminalContainerView(frame: window.contentView!.bounds)
        window.contentView = container
        let terminal = NSView()
        container.attach(terminal, for: session)
        await nextMainRunLoop()
        container.layoutSubtreeIfNeeded()

        let overlay = try #require(container.subviews.compactMap { $0 as? NSScrollView }.first)
        #expect(overlay.scrollerStyle == .overlay)
        #expect(!overlay.drawsBackground)
        #expect(overlay.frame == container.bounds)
        #expect(terminal.frame == container.bounds)
        #expect(overlay.hitTest(NSPoint(x: 200, y: 150)) == nil)
        #expect(overlay.verticalScroller != nil)

        container.setFrameSize(NSSize(width: 600, height: 450))
        container.layoutSubtreeIfNeeded()
        #expect(overlay.frame == container.bounds)
        #expect(terminal.frame == container.bounds)
        window.contentView = nil
    }

    private func isolatedDefaults() -> TestDefaults {
        TestDefaults()
    }

    @MainActor
    private func nextMainRunLoop() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    @Test @MainActor
    func wakeupCallbackDoesNotReenterTheRuntime() async {
        let controller = TerminalController(configSource: .none)
        var wakeupHandled = false
        controller.shouldProcessWakeup = {
            wakeupHandled = true
            return false
        }

        terminalControllerWakeupCallback(
            userdata: Unmanaged.passUnretained(controller).toOpaque()
        )

        #expect(!wakeupHandled)
        await nextMainRunLoop()
        #expect(wakeupHandled)
    }

    @Test @MainActor
    func closeCallbackWaitsForTheRuntimeToReturn() async {
        let delegate = CloseCallbackDelegate()
        let bridge = TerminalCallbackBridge(delegate: delegate)
        // An identity token only: this test never passes the pointer to Ghostty.
        bridge.rawSurface = UnsafeMutableRawPointer(bitPattern: 1)

        terminalControllerCloseSurfaceCallback(
            userdata: Unmanaged.passUnretained(bridge).toOpaque(),
            processAlive: false
        )

        #expect(delegate.processAliveValues.isEmpty)
        await nextMainRunLoop()
        #expect(delegate.processAliveValues == [false])
    }

    @Test @MainActor
    func queuedCloseDoesNotCloseAReplacementSurface() async {
        let delegate = CloseCallbackDelegate()
        let bridge = TerminalCallbackBridge(delegate: delegate)
        bridge.rawSurface = UnsafeMutableRawPointer(bitPattern: 1)

        terminalControllerCloseSurfaceCallback(
            userdata: Unmanaged.passUnretained(bridge).toOpaque(),
            processAlive: true
        )
        // Simulate teardown and an allocator reusing the old surface's address.
        bridge.rawSurface = nil
        bridge.rawSurface = UnsafeMutableRawPointer(bitPattern: 1)

        await nextMainRunLoop()
        #expect(delegate.processAliveValues.isEmpty)
    }

    @Test
    func quitPromptOnlyAppearsForRunningPrograms() {
        let idle = ApplicationTerminationPrompt(runningProgramNames: [])
        let active = ApplicationTerminationPrompt(
            runningProgramNames: ["vim", "top", "top"]
        )

        #expect(!idle.requiresConfirmation)
        #expect(idle.informativeText.isEmpty)
        #expect(active.requiresConfirmation)
        #expect(active.informativeText.contains("3 terminals"))
        #expect(active.informativeText.contains("top, vim"))
    }

    @Test @MainActor
    func quittingChecksProcessesInEveryWindow() async throws {
        let firstInspector = StubProcessInspector()
        let secondInspector = StubProcessInspector()
        let first = AppModel(defaults: isolatedDefaults(), processInspector: firstInspector)
        let second = AppModel(defaults: isolatedDefaults(), processInspector: secondInspector)
        let firstSession = try #require(first.activeTerminalSession)
        let secondSession = try #require(second.activeTerminalSession)
        await firstInspector.setStates([
            firstSession.id: .init(name: "ssh", workingDirectory: nil),
        ])
        await secondInspector.setStates([
            secondSession.id: .init(name: "vim", workingDirectory: nil),
        ])

        let prompt = await ApplicationTerminationCheck.prompt(for: [first, second])
        #expect(prompt.runningProgramNames == ["ssh", "vim"])
        #expect(prompt.informativeText.contains("2 terminals"))
        #expect(await firstInspector.requestsReceived() == 1)
        #expect(await secondInspector.requestsReceived() == 1)
    }


    @Test @MainActor
    func shortcutsRecognizeTabsAndAdjacentNavigation() {
        #expect(TerminalTabSelectionShortcut.index(
            characters: "1",
            modifierFlags: .command
        ) == 0)
        #expect(TerminalTabSelectionShortcut.index(
            characters: "9",
            modifierFlags: .command
        ) == 8)
        #expect(AdjacentTabShortcut.offset(
            keyCode: 33,
            characters: "{",
            modifierFlags: [.command, .shift]
        ) == -1)
        #expect(AdjacentTabShortcut.offset(
            keyCode: 30,
            characters: "}",
            modifierFlags: [.command, .shift]
        ) == 1)
    }

    @Test
    func terminalSearchActionsUseGhosttyBindingSyntax() {
        #expect(TerminalSearchAction.update(query: "needle") == "search:needle")
        #expect(TerminalSearchAction.navigate(forward: true)
            == "navigate_search:next")
        #expect(TerminalSearchAction.navigate(forward: false)
            == "navigate_search:previous")
        #expect(TerminalSearchAction.end == "end_search")
    }

    @Test
    func terminalURLLauncherAllowsWebLinksAndRejectsUnsafeOSC8Targets() throws {
        let webURL = try #require(TerminalURLLauncher.resolve(
            "https://example.com/path",
            kind: .osc8
        ))
        #expect(webURL.absoluteString == "https://example.com/path")
        #expect(TerminalURLLauncher.resolve(
            "file:///tmp/payload.command",
            kind: .osc8
        ) == nil)
        #expect(TerminalURLLauncher.resolve(
            "custom-handler://payload",
            kind: .osc8
        ) == nil)
        #expect(TerminalURLLauncher.resolve(
            "https://example.com/a\u{202E}b",
            kind: .osc8
        ) == nil)
    }

    @Test
    func foregroundProcessIgnoresXtermServerPTYs() {
        typealias Snapshot = TerminalProcessInspector.ProcessSnapshot
        let serverProcesses = [
            Snapshot(processID: 10, parentProcessID: 1,
                     processGroupID: 10, ttyDevice: 1, name: "zsh"),
            Snapshot(processID: 20, parentProcessID: 10,
                     processGroupID: 20, ttyDevice: 1, name: "npm"),
            Snapshot(processID: 21, parentProcessID: 20,
                     processGroupID: 20, ttyDevice: 1, name: "node"),
        ]
        let browserProcesses = [
            Snapshot(processID: 30, parentProcessID: 21,
                     processGroupID: 30, ttyDevice: 2, name: "zsh"),
            Snapshot(processID: 40, parentProcessID: 30,
                     processGroupID: 40, ttyDevice: 2, name: "vim"),
            Snapshot(processID: 50, parentProcessID: 21,
                     processGroupID: 50, ttyDevice: 3, name: "bash"),
        ]

        // Opening browser terminals, running commands, or closing them must
        // leave the hosting terminal's selected process unchanged.
        for children in [[], [browserProcesses[0]], browserProcesses] {
            let selected = TerminalProcessInspector.resolveForegroundProcess(
                processGroupID: 20, ttyDevice: 1,
                processes: serverProcesses + children
            )
            #expect(selected?.processID == 20)
            #expect(selected?.name == "npm")
        }
    }

    @Test
    func foregroundProcessRequiresMatchingTTYAndProcessGroup() {
        typealias Snapshot = TerminalProcessInspector.ProcessSnapshot
        let processes = [
            Snapshot(processID: 20, parentProcessID: 1,
                     processGroupID: 20, ttyDevice: 2, name: "node"),
            Snapshot(processID: 21, parentProcessID: 20,
                     processGroupID: 20, ttyDevice: nil, name: "zsh"),
            Snapshot(processID: 30, parentProcessID: 1,
                     processGroupID: 30, ttyDevice: 1, name: "sleep"),
        ]

        for groupID: Int32 in [0, -1, 20] {
            #expect(TerminalProcessInspector.resolveForegroundProcess(
                processGroupID: groupID, ttyDevice: 1, processes: processes
            ) == nil)
        }
    }

    @Test
    func foregroundProcessResolvesShellInsideLoginGroup() {
        typealias Snapshot = TerminalProcessInspector.ProcessSnapshot
        let selected = TerminalProcessInspector.resolveForegroundProcess(
            processGroupID: 10, ttyDevice: 1, processes: [
                Snapshot(processID: 10, parentProcessID: 1,
                         processGroupID: 10, ttyDevice: 1, name: "login"),
                Snapshot(processID: 11, parentProcessID: 10,
                         processGroupID: 10, ttyDevice: 1, name: "zsh"),
                Snapshot(processID: 12, parentProcessID: 11,
                         processGroupID: 10, ttyDevice: 1, name: ""),
            ]
        )
        #expect(selected?.processID == 11)
    }

    @Test
    func foregroundProcessResolvesRemainingPipelineProcess() {
        typealias Snapshot = TerminalProcessInspector.ProcessSnapshot
        let selected = TerminalProcessInspector.resolveForegroundProcess(
            processGroupID: 20, ttyDevice: 1, processes: [
                Snapshot(processID: 21, parentProcessID: 20,
                         processGroupID: 20, ttyDevice: 1, name: "cat"),
            ]
        )
        #expect(selected?.processID == 21)
    }

    @Test @MainActor
    func sshRetainsForegroundIdentityAndRemoteTitle() throws {
        typealias Snapshot = TerminalProcessInspector.ProcessSnapshot
        let selected = try #require(
            TerminalProcessInspector.resolveForegroundProcess(
                processGroupID: 20, ttyDevice: 1, processes: [
                    Snapshot(processID: 10, parentProcessID: 1,
                             processGroupID: 10, ttyDevice: 1, name: "zsh"),
                    Snapshot(processID: 20, parentProcessID: 10,
                             processGroupID: 20, ttyDevice: 1, name: "ssh"),
                    Snapshot(processID: 21, parentProcessID: 20,
                             processGroupID: 20, ttyDevice: 1, name: "ssh"),
                    Snapshot(processID: 30, parentProcessID: 21,
                             processGroupID: 30, ttyDevice: 2, name: "zsh"),
                ]
            )
        )
        #expect(selected.processID == 20)

        let session = TerminalSession(
            workingDirectoryURL: URL(fileURLWithPath: "/tmp/local-project"),
            defaultShellPath: "/bin/zsh"
        )
        session.updateProcessState(.init(
            name: selected.name, workingDirectory: "/tmp/local-project"
        ))
        #expect(session.runningForegroundProcessName == "ssh")
        #expect(session.displayTitle() == "ssh")
        #expect(session.displayTitle(
            terminalTitle: "deploy@server: ~/remote-project"
        ) == "deploy@server: ~/remote-project")
        #expect(session.displayTitle(terminalTitle: "/srv/app") == "ssh")

        session.updateProcessState(.init(
            name: "zsh", workingDirectory: "/tmp/local-project"
        ))
        #expect(session.displayTitle(
            terminalTitle: "deploy@server: ~/remote-project"
        ) == "local-project")
    }

    @Test @MainActor
    func directlyLaunchedBashTracksItsDirectoryAndForegroundCommands() throws {
        typealias Snapshot = TerminalProcessInspector.ProcessSnapshot
        let processes = [
            Snapshot(processID: 10, parentProcessID: 1,
                     processGroupID: 10, ttyDevice: 1, name: "zsh"),
            Snapshot(processID: 20, parentProcessID: 10,
                     processGroupID: 20, ttyDevice: 1, name: "bash"),
            Snapshot(processID: 30, parentProcessID: 20,
                     processGroupID: 30, ttyDevice: 1, name: "vim"),
        ]
        let session = TerminalSession(
            workingDirectoryURL: URL(fileURLWithPath: "/tmp/initial"),
            defaultShellPath: "/bin/zsh"
        )

        // Enter bash, run a command, return to bash, then exit to zsh.
        for (groupID, expectedName, directory, title) in [
            (Int32(20), "bash", "/tmp/bash-project", "bash-project"),
            (Int32(30), "vim", "/tmp/bash-project", "vim"),
            (Int32(20), "bash", "/tmp/another-project", "another-project"),
            (Int32(10), "zsh", "/tmp/initial", "initial"),
        ] {
            let selected = try #require(
                TerminalProcessInspector.resolveForegroundProcess(
                    processGroupID: groupID, ttyDevice: 1,
                    processes: processes
                )
            )
            #expect(selected.name == expectedName)
            session.updateProcessState(.init(
                name: selected.name, workingDirectory: directory
            ))
            #expect(session.displayTitle() == title)
        }
    }

    @Test @MainActor
    func shellTitleUsesCurrentDirectoryName() {
        let session = TerminalSession(
            workingDirectoryURL: URL(fileURLWithPath: "/tmp/initial"),
            defaultShellPath: "/bin/zsh"
        )

        session.updateProcessState(.init(
            name: "zsh",
            workingDirectory: "/tmp/current/project"
        ))
        #expect(session.displayTitle() == "project")

        session.updateProcessState(.init(name: "zsh", workingDirectory: "/"))
        #expect(session.displayTitle() == "/")

        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        session.updateProcessState(.init(
            name: "zsh",
            workingDirectory: homePath
        ))
        #expect(session.displayTitle() == "~")
    }

    @Test @MainActor
    func anyKnownShellUsesCurrentDirectoryName() {
        let session = TerminalSession(
            workingDirectoryURL: URL(fileURLWithPath: "/tmp/initial"),
            defaultShellPath: "/bin/zsh"
        )

        session.updateProcessState(.init(
            name: "bash",
            workingDirectory: "/tmp/bash-project"
        ))
        #expect(session.displayTitle(
            terminalTitle: "Editing README.md"
        ) == "bash-project")

        session.updateProcessState(.init(
            name: "fish",
            workingDirectory: "/tmp/fish-project"
        ))
        #expect(session.displayTitle() == "fish-project")
    }

    @Test @MainActor
    func nonShellPathTitlesUseProcessName() {
        let session = TerminalSession(
            workingDirectoryURL: URL(fileURLWithPath: "/tmp"),
            defaultShellPath: "/bin/zsh"
        )
        let homeURL = FileManager.default.homeDirectoryForCurrentUser
        session.updateProcessState(.init(name: "vim", workingDirectory: nil))

        let pathTitles = [
            "file:///tmp/project",
            "/Users/example/code/project",
            "~/code/project",
            "/",
            homeURL.path,
            homeURL.absoluteString,
            "~",
        ]
        for title in pathTitles {
            #expect(session.displayTitle(terminalTitle: title) == "vim")
        }
        #expect(session.displayTitle() == "vim")
        #expect(session.displayTitle(
            terminalTitle: "Editing README.md"
        ) == "Editing README.md")
    }

    @Test @MainActor
    func pathTitlesUseDirectoryNameWithoutAProcess() {
        let session = TerminalSession(
            workingDirectoryURL: URL(fileURLWithPath: "/tmp"),
            defaultShellPath: "/bin/zsh"
        )
        let homeURL = FileManager.default.homeDirectoryForCurrentUser

        let expectedTitles = [
            ("/Users/example/code/project", "project"),
            (homeURL.path, "~"),
            ("/", "/"),
        ]
        for (title, expected) in expectedTitles {
            #expect(session.displayTitle(terminalTitle: title) == expected)
        }
    }

    @Test @MainActor
    func appStartsWithOneHomeTab() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let session = try #require(model.activeTerminalSession)

        #expect(model.terminalTabs.count == 1)
        #expect(session.workingDirectoryURL
            == FileManager.default.homeDirectoryForCurrentUser)
        #expect(session.terminal.theme == .init())
        #expect(session.terminal.controller.currentConfigSource == .defaultFiles)
    }

    @Test @MainActor
    func staleSplitContainerCannotStealTerminalView() async throws {
        let model = AppModel(defaults: isolatedDefaults())
        let session = try #require(model.activeTerminalSession)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let liveContainer = SpaceTerminalContainerView(
            frame: window.contentView!.bounds
        )
        window.contentView?.addSubview(liveContainer)
        let terminalView = NSView(frame: .zero)
        liveContainer.attach(terminalView, for: session)
        await nextMainRunLoop()
        #expect(terminalView.superview === liveContainer)

        let replacementContainer = SpaceTerminalContainerView(
            frame: liveContainer.frame
        )
        replacementContainer.attach(terminalView, for: session)
        await nextMainRunLoop()
        #expect(terminalView.superview === liveContainer)

        window.contentView?.addSubview(replacementContainer)
        await nextMainRunLoop()
        #expect(terminalView.superview === liveContainer)

        liveContainer.removeFromSuperview()
        replacementContainer.attach(terminalView, for: session)
        await nextMainRunLoop()
        #expect(terminalView.superview === replacementContainer)

        liveContainer.attach(terminalView, for: session)
        await nextMainRunLoop()
        #expect(terminalView.superview === replacementContainer)
    }

    @Test @MainActor
    func preparingContainerForRemovalDetachesTerminalView() async throws {
        let model = AppModel(defaults: isolatedDefaults())
        let session = try #require(model.activeTerminalSession)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let container = SpaceTerminalContainerView(
            frame: window.contentView!.bounds
        )
        window.contentView?.addSubview(container)
        let terminalView = NSView(frame: .zero)
        container.attach(terminalView, for: session)
        await nextMainRunLoop()
        #expect(terminalView.superview === container)

        container.prepareForRemoval()

        #expect(terminalView.superview == nil)
        #expect(session.terminalContainer == nil)
    }

    @Test @MainActor
    func reusedSplitContainerClaimsTheNewSession() async throws {
        let model = AppModel(defaults: isolatedDefaults())
        let firstSession = try #require(model.activeTerminalSession)
        model.splitActiveTerminal(direction: .right)
        let secondSession = try #require(model.activeTerminalSession)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let reusedContainer = SpaceTerminalContainerView(
            frame: window.contentView!.bounds
        )
        window.contentView?.addSubview(reusedContainer)
        let oldTerminalView = NSView(frame: .zero)
        reusedContainer.attach(oldTerminalView, for: firstSession)
        await nextMainRunLoop()
        #expect(oldTerminalView.superview === reusedContainer)

        let newTerminalView = NSView(frame: .zero)
        reusedContainer.attach(newTerminalView, for: secondSession)
        await nextMainRunLoop()

        #expect(firstSession.terminalContainer == nil)
        #expect(secondSession.terminalContainer === reusedContainer)
        #expect(oldTerminalView.superview == nil)
        #expect(newTerminalView.superview === reusedContainer)
    }

    @Test @MainActor
    func defaultFilesRemainBaseForTerminalOverrides() {
        let configuration = TerminalConfiguration().fontSize(17)
        let controller = TerminalController(
            configSource: .defaultFiles,
            theme: .init(),
            terminalConfiguration: configuration
        )

        #expect(controller.currentConfigSource
            == .defaultFilesWithOverrides("font-size = 17\n"))
    }

    @Test @MainActor
    func tabsDirectoriesSelectionAndDividersRestoreAcrossLaunches() throws {
        let defaults = isolatedDefaults()
        let first = AppModel(defaults: defaults)
        let firstTabID = try #require(first.activeTabID)
        let firstSession = try #require(first.activeTerminalSession)
        first.openNewTerminal()
        let secondSession = try #require(first.activeTerminalSession)
        first.addTabDivider(after: firstTabID)
        first.selectTab(firstTabID)
        firstSession.terminal.terminalDidChangeWorkingDirectory("/tmp")
        secondSession.terminal.terminalDidChangeWorkingDirectory("/")
        first.saveWorkspace()
        #expect(first.terminalTabs.count == 2)

        let relaunched = AppModel(defaults: defaults)
        #expect(relaunched.terminalTabs.count == 2)
        #expect(relaunched.tabSidebarItems.count == 3)
        #expect(relaunched.tabSidebarItems[0].tabID != nil)
        #expect(relaunched.tabSidebarItems[1].dividerID != nil)
        #expect(relaunched.tabSidebarItems[2].tabID != nil)
        #expect(relaunched.activeTabID == relaunched.terminalTabs[0].id)
        #expect(relaunched.terminalSessions[0].workingDirectoryURL
            == URL(fileURLWithPath: "/tmp").standardizedFileURL)
        #expect(relaunched.terminalSessions[1].workingDirectoryURL
            == URL(fileURLWithPath: "/").standardizedFileURL)
    }

    @Test @MainActor
    func workspacePersistsWhenAppResignsActive() {
        let defaults = isolatedDefaults()
        let registry = SpaceWindowRegistry(defaults: defaults)
        let model = registry.model(for: registry.defaultWindowID())
        model.openNewTerminal()

        let delegate = SpaceAppDelegate()
        delegate.windowRegistry = registry
        delegate.applicationDidResignActive(
            Notification(name: NSApplication.didResignActiveNotification)
        )

        let relaunched = SpaceWindowRegistry(defaults: defaults)
        #expect(relaunched.activeModel?.terminalTabs.count == 2)
    }

    @Test @MainActor
    func newTabsAndSplitsStartInHomeDirectory() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let initialSession = try #require(model.activeTerminalSession)
        initialSession.terminal.terminalDidChangeWorkingDirectory("/tmp")

        model.splitActiveTerminal(direction: .right)
        let splitSession = try #require(model.activeTerminalSession)
        #expect(splitSession.workingDirectoryURL
            == FileManager.default.homeDirectoryForCurrentUser)

        model.openNewTerminal()
        let tabSession = try #require(model.activeTerminalSession)
        #expect(tabSession.workingDirectoryURL
            == FileManager.default.homeDirectoryForCurrentUser)
        #expect(model.terminalTabs.count == 2)
    }

    @Test @MainActor
    func newTabWaitsForItsFirstRenderedFrame() async throws {
        let model = AppModel(defaults: isolatedDefaults())
        let firstID = try #require(model.activeTabID)
        model.terminalDidRenderFrame(for: firstID)
        await nextMainRunLoop()

        model.openNewTerminal()
        let newID = try #require(model.activeTabID)
        #expect(model.displayedTabID == firstID)

        model.terminalDidRenderFrame(for: newID)
        #expect(model.displayedTabID == firstID)
        await nextMainRunLoop()
        #expect(model.displayedTabID == newID)

        model.selectTab(firstID)
        #expect(model.displayedTabID == firstID)
    }

    @Test @MainActor
    func newSplitWaitsForItsFirstRenderedFrame() async throws {
        let model = AppModel(defaults: isolatedDefaults())
        model.splitActiveTerminal(direction: .right)
        let newID = try #require(model.activeTerminalID)
        #expect(model.pendingSplitTerminalIDs.contains(newID))

        model.terminalDidRenderFrame(for: newID)
        #expect(model.pendingSplitTerminalIDs.contains(newID))
        await nextMainRunLoop()
        #expect(!model.pendingSplitTerminalIDs.contains(newID))
    }

    @Test @MainActor
    func splitContainerTransfersViewWhenOldOneCloses() async {
        let session = TerminalSession(
            workingDirectoryURL: FileManager.default.homeDirectoryForCurrentUser
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [],
            backing: .buffered,
            defer: false
        )
        let host = NSView(frame: window.contentView!.bounds)
        window.contentView = host
        let oldContainer = SpaceTerminalContainerView(frame: host.bounds)
        let newContainer = SpaceTerminalContainerView(frame: host.bounds)
        let view = NSView(frame: host.bounds)
        host.addSubview(oldContainer)
        oldContainer.attach(view, for: session)
        await nextMainRunLoop()
        #expect(session.terminalContainer === oldContainer)

        host.addSubview(newContainer)
        newContainer.attach(view, for: session)
        #expect(session.pendingTerminalContainer === newContainer)
        oldContainer.prepareForRemoval()
        #expect(session.terminalContainer === newContainer)
        #expect(view.superview === newContainer)
        window.contentView = nil
    }

    @Test @MainActor
    func tabsCanBeReorderedWithoutRecreatingSessionsOrSplits() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let firstID = try #require(model.activeTabID)
        let firstSession = try #require(model.activeTerminalSession)
        model.splitActiveTerminal(direction: .right)
        let firstTerminalIDs = try #require(
            model.terminalTab(id: firstID)
        ).terminalIDs
        model.openNewTerminal()
        let secondID = try #require(model.activeTabID)

        model.moveTabSidebarItems(from: IndexSet(integer: 0), to: 2)

        #expect(model.terminalTabs.map(\.id) == [secondID, firstID])
        #expect(model.terminalSession(id: firstSession.id) === firstSession)
        #expect(model.terminalTab(id: firstID)?.terminalIDs == firstTerminalIDs)
    }

    @Test @MainActor
    func tabDividerIsAnIndependentReorderableSidebarItem() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let firstID = try #require(model.activeTabID)
        model.openNewTerminal()
        let secondID = try #require(model.activeTabID)
        model.openNewTerminal()
        let thirdID = try #require(model.activeTabID)
        model.openNewTerminal()
        let fourthID = try #require(model.activeTabID)

        model.addTabDivider(after: secondID)
        let dividerID = try #require(model.tabSidebarItems[2].dividerID)

        model.moveTabSidebarItems(from: IndexSet(integer: 0), to: 4)
        #expect(model.terminalTabs.map(\.id) == [
            secondID, thirdID, firstID, fourthID,
        ])

        model.moveTabSidebarItems(from: IndexSet(integer: 1), to: 4)
        #expect(model.tabSidebarItems[3].dividerID == dividerID)

        model.removeTabDivider(id: dividerID)
        #expect(!model.tabSidebarItems.contains(.divider(dividerID)))
    }

    @Test @MainActor
    func singletonTabCanMoveAcrossDivider() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let firstID = try #require(model.activeTabID)
        model.openNewTerminal()
        let secondID = try #require(model.activeTabID)
        model.addTabDivider(after: firstID)
        let dividerID = try #require(model.tabSidebarItems[1].dividerID)

        model.moveTabSidebarItems(from: IndexSet(integer: 0), to: 3)
        #expect(model.tabSidebarItems == [
            .divider(dividerID), .tab(secondID), .tab(firstID),
        ])
        #expect(model.terminalTabs.map(\.id) == [secondID, firstID])

        model.moveTabSidebarItems(from: IndexSet(integer: 0), to: 2)
        #expect(model.tabSidebarItems == [
            .tab(secondID), .divider(dividerID), .tab(firstID),
        ])
    }

    @Test @MainActor
    func dividerCanBeAddedAfterLastTab() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let firstID = try #require(model.activeTabID)
        model.openNewTerminal()
        let lastID = try #require(model.activeTabID)

        model.addTabDivider(after: lastID)
        let dividerID = try #require(model.tabSidebarItems.last?.dividerID)
        #expect(model.tabSidebarItems == [
            .tab(firstID), .tab(lastID), .divider(dividerID),
        ])
    }

    @Test @MainActor
    func multipleDividersCanBeAddedAfterTheSameTab() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let tabID = try #require(model.activeTabID)

        model.addTabDivider(after: tabID)
        model.addTabDivider(after: tabID)

        #expect(model.tabSidebarItems.count == 3)
        #expect(model.tabSidebarItems[0] == .tab(tabID))
        #expect(model.tabSidebarItems[1].dividerID != nil)
        #expect(model.tabSidebarItems[2].dividerID != nil)
        #expect(model.tabSidebarItems[1] != model.tabSidebarItems[2])
    }

    @Test @MainActor
    func tabNavigationUsesTabOrder() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let firstID = try #require(model.activeTabID)
        model.openNewTerminal()
        let secondID = try #require(model.activeTabID)
        model.openNewTerminal()
        let thirdID = try #require(model.activeTabID)
        model.moveTabSidebarItems(from: IndexSet(integer: 0), to: 3)
        #expect(model.terminalTabs.map(\.id) == [secondID, thirdID, firstID])

        model.selectTab(secondID)
        #expect(model.selectAdjacentTab(offset: 1))
        #expect(model.activeTabID == thirdID)
    }

    @Test @MainActor
    func directionalSplitNavigationUsesPaneGeometry() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let topLeftID = try #require(model.activeTerminalID)

        model.splitActiveTerminal(direction: .right)
        let topRightID = try #require(model.activeTerminalID)
        model.splitActiveTerminal(direction: .down)
        let bottomRightID = try #require(model.activeTerminalID)

        model.selectTerminal(topLeftID)
        model.splitActiveTerminal(direction: .down)

        #expect(model.selectSplit(in: .right))
        #expect(model.activeTerminalID == bottomRightID)
        #expect(model.selectSplit(in: .up))
        #expect(model.activeTerminalID == topRightID)
        #expect(model.selectSplit(in: .left))
        #expect(model.activeTerminalID == topLeftID)
    }

    @Test @MainActor
    func closingFocusedSplitSelectsPreviousPane() throws {
        let model = AppModel(defaults: isolatedDefaults())
        let firstID = try #require(model.activeTerminalID)

        model.splitActiveTerminal(direction: .right)
        let secondID = try #require(model.activeTerminalID)
        let secondSession = try #require(model.activeTerminalSession)
        model.splitActiveTerminal(direction: .right)
        let thirdID = try #require(model.activeTerminalID)

        model.closeTerminal(thirdID)
        #expect(model.activeTerminalID == secondID)
        #expect(secondSession.terminalFocusRequest == 1)

        model.selectTerminal(firstID)
        model.closeTerminal(firstID)
        #expect(model.activeTerminalID == secondID)
    }

    @Test @MainActor
    func configurationAvailabilityDoesNotResolveConfigPath() {
        var configPathWasResolved = false
        let configurationFile = GhosttyConfigurationFile(
            configURL: {
                configPathWasResolved = true
                return nil
            },
            editorURL: { URL(fileURLWithPath: "/Applications/TextEdit.app") }
        )

        #expect(configurationFile.isAvailable)
        #expect(!configPathWasResolved)
    }

    @Test @MainActor
    func refreshingProcessStateUpdatesSession() async throws {
        let inspector = StubProcessInspector()
        let model = AppModel(
            defaults: isolatedDefaults(),
            processInspector: inspector
        )
        let session = try #require(model.activeTerminalSession)
        await inspector.setStates([
            session.id: TerminalProcessState(
                name: "vim",
                workingDirectory: "/tmp/project"
            ),
        ])

        await model.refreshTerminalProcessStates()

        #expect(session.currentProcessName == "vim")
        #expect(session.currentWorkingDirectoryURL.path == "/tmp/project")
        #expect(await inspector.requestsReceived() == 1)
    }

    @Test @MainActor
    func runtimeMonitoringDoesNotRetainTheModelBetweenPolls() async throws {
        let inspector = StubProcessInspector()
        var model: AppModel? = AppModel(
            defaults: isolatedDefaults(), processInspector: inspector
        )
        weak var weakModel = model
        model?.startTerminalRuntimeMonitoring()
        for _ in 0 ..< 20 {
            if await inspector.requestsReceived() > 0 { break }
            await nextMainRunLoop()
        }
        #expect(await inspector.requestsReceived() > 0)
        await nextMainRunLoop()
        model = nil
        await nextMainRunLoop()
        #expect(weakModel == nil)
        weakModel?.dispose()
        weakModel = nil
    }

    @Test @MainActor
    func updatedConfigRemainsTheBaseAcrossAppearanceAndOverrideChanges() {
        let controller = TerminalController(
            configSource: .generated("font-size = 12\n"), theme: .init()
        )
        #expect(controller.updateConfigSource(.generated("font-size = 19\n")))
        controller.setColorScheme(.dark)
        #expect(controller.renderedConfig == "font-size = 19\n")
        #expect(controller.setTerminalConfiguration(.init().fontSize(21)))
        #expect(controller.renderedConfig == "font-size = 19\nfont-size = 21\n")
        #expect(controller.setTerminalConfiguration(.init()))
        #expect(controller.renderedConfig == "font-size = 19\n")
    }

    @Test @MainActor
    func updatingConfigPreservesOverridesAndRejectsInvalidChanges() {
        let controller = TerminalController(
            configSource: .generated("font-size = 12\n"),
            theme: .init(), terminalConfiguration: .init().fontSize(21)
        )
        #expect(controller.updateConfigSource(.generated("font-size = 19\n")))
        #expect(controller.renderedConfig == "font-size = 19\nfont-size = 21\n")
        #expect(!controller.updateConfigSource(.generated("invalid-space-config-key = true\n")))
        #expect(controller.renderedConfig == "font-size = 19\nfont-size = 21\n")
        controller.setColorScheme(.dark)
        #expect(controller.setTerminalConfiguration(.init()))
        #expect(controller.renderedConfig == "font-size = 19\n")
    }

    @Test
    func configNumbersUseUngroupedDecimalSyntax() {
        let configuration = TerminalConfiguration()
            .fontSize(1234.5).cursorOpacity(0.125)
            .minimumContrast(1.25).backgroundOpacity(0.75)
        #expect(configuration.rendered == """
            font-size = 1234.5
            cursor-opacity = 0.125
            minimum-contrast = 1.25
            background-opacity = 0.75
            """)
    }

    @Test
    func markedTextAcceptsUnknownAndOversizedInputMethodRanges() {
        var state = TerminalMarkedTextState()
        state.setMarkedText("中文", selectedRange: NSRange(location: NSNotFound, length: 1))
        #expect(state.currentSelectedRange == NSRange(location: 2, length: 0))
        state.setMarkedText("中文", selectedRange: NSRange(location: 1, length: Int.max))
        #expect(state.currentSelectedRange == NSRange(location: 1, length: 1))
        #expect(state.text(in: NSRange(location: NSNotFound, length: 1)) == nil)
        #expect(state.text(in: NSRange(location: 1, length: Int.max)) == nil)
    }

    @Test @MainActor
    func closingTerminalRefreshesNewlyStartedProcesses() async throws {
        let inspector = StubProcessInspector()
        let model = AppModel(defaults: isolatedDefaults(), processInspector: inspector)
        let session = try #require(model.activeTerminalSession)
        await inspector.setStates([session.id: .init(name: "ssh", workingDirectory: nil)])
        model.requestCloseTerminal(session.id)
        for _ in 0 ..< 20 {
            if model.alertRequest != nil { break }
            await nextMainRunLoop()
        }
        #expect(model.terminalSession(id: session.id) != nil)
        #expect(model.alertRequest?.message.contains("ssh") == true)
        model.dismissAlert()
        #expect(model.terminalSession(id: session.id) != nil)
    }

    @Test @MainActor
    func closingTabRefreshesProcessesInEverySplit() async throws {
        let inspector = StubProcessInspector()
        let model = AppModel(defaults: isolatedDefaults(), processInspector: inspector)
        model.splitActiveTerminal(direction: .right)
        let tab = try #require(model.activeTerminalTab)
        let sessionID = try #require(tab.terminalIDs.last)
        await inspector.setStates([sessionID: .init(name: "vim", workingDirectory: nil)])
        model.requestCloseTab(tab.id)
        for _ in 0 ..< 20 {
            if model.alertRequest != nil { break }
            await nextMainRunLoop()
        }
        #expect(model.terminalTabs.count == 1)
        let alert = try #require(model.alertRequest)
        #expect(alert.message.contains("vim"))
        model.confirmAlert(alert)
        #expect(model.terminalSessions.isEmpty)
    }

    @Test
    func clipboardConfirmationOwnsBinaryDataAfterTheCallbackReturns() throws {
        let bytes: [CChar] = [65, 0, 66]
        let snapshot = "text/plain".withCString { mime in
            bytes.withUnsafeBufferPointer { bytes in
                var content = ghostty_clipboard_content_s(
                    mime: mime, data: bytes.baseAddress, len: bytes.count
                )
                return withUnsafePointer(to: &content) { content in
                    var available: UnsafePointer<CChar>? = mime
                    return withUnsafePointer(to: &available) { available in
                        TerminalClipboardContents(ghostty_clipboard_confirm_s(
                            contents: content, contents_len: 1,
                            available: available, available_len: 1,
                            name: nil, can_remember: false
                        ))
                    }
                }
            }
        }
        #expect(snapshot.contents.first?.data == Data([65, 0, 66]))
        snapshot.withCompletion { completion in
            #expect(completion.confirmed)
            #expect(!completion.remember)
            #expect(completion.contents_len == 1)
            #expect(completion.available_len == 1)
            let content = completion.contents![0]
            #expect(String(cString: content.mime) == "text/plain")
            #expect(Data(bytes: content.data, count: content.len) == Data([65, 0, 66]))
            #expect(String(cString: completion.available![0]!) == "text/plain")
        }
    }

    @Test @MainActor
    func tearingDownSurfaceDeniesPendingClipboardConfirmationOnlyOnce() async {
        let coordinator = TerminalSurfaceCoordinator()
        var decisions: [Bool] = []
        coordinator.bridge.confirmClipboardAccess(
            title: "Clipboard", message: "Read?", action: "Allow"
        ) { decisions.append($0) }
        #expect(decisions.isEmpty)
        coordinator.freeSurface()
        #expect(decisions == [false])
        await nextMainRunLoop()
        #expect(decisions == [false])
    }

    @Test @MainActor
    func focusStatePublishesAfterLayoutAndCoalescesTransientChanges() async {
        let coordinator = TerminalSurfaceCoordinator()
        let state = TerminalViewState(configSource: .none, theme: .init())
        coordinator.delegate = state
        coordinator.setFocus(true)
        #expect(!state.isFocused)
        coordinator.setFocus(false)
        coordinator.setFocus(true)
        await nextMainRunLoop()
        #expect(state.isFocused)
        coordinator.setFocus(false)
        await nextMainRunLoop()
        #expect(!state.isFocused)
    }

    @Test @MainActor
    func settingsStillPersistIndependentlyOfSessions() {
        let defaults = isolatedDefaults()
        let model = AppModel(defaults: defaults)
        model.settings.appearance = .dark

        let restored = AppSettings(defaults: defaults)
        #expect(restored.appearance == .dark)
    }
}
