import AppKit

final class SplitView: NSSplitView {
    override var dividerColor: NSColor { Theme.itemBorder }
    override var dividerThickness: CGFloat { 1 }
}

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSSplitViewDelegate, TerminalSessionDelegate {
    var state: AppState
    var sessions: [UUID: TerminalSession] = [:]

    private let split = SplitView()
    private let sidebar = SidebarView(frame: .zero)
    private let rightPane = FlippedView()
    private let tabBar = TabBarView(frame: .zero)
    private let container = TerminalContainer(frame: .zero)
    private let statusBar = StatusBarView(frame: .zero)
    let probe = StatusProbe()
    private var statusGeneration = 0
    private var devices = RunningDevices()
    private var deviceScanRunning = false
    private var prs: PRSnapshot?
    private var prFetchRunning = false
    /// My PRs as of the previous fetch, to notice CI and review changes. nil until the first fetch.
    var prevMine: [String: PullRequest]?

    var gitInfo: [UUID: GitInfo] = [:]
    var gitScanRunning = false
    /// Ports each project's dev server listens on, by folder id.
    var devPorts: [UUID: [Int]] = [:]
    var portScanRunning = false
    var portConflictShowing = false
    var awsWarned: Set<String> = []
    private var lastSidebarSignature = ""
    private var settingsWindow: SettingsWindowController?
    let switcher = QuickSwitcher()

    private var saveWork: DispatchWorkItem?
    private var pollTimer: Timer?
    private var ticks = 0
    var isQuitting = false

    init() {
        state = Store.load()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "FolderTerm"
        window.backgroundColor = Theme.sidebarBackground
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 600, height: 360)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self

        buildLayout()
        if !window.setFrameUsingName("FolderTermMain") { window.center() }
        window.setFrameAutosaveName("FolderTermMain")

        if state.folders.isEmpty {
            state.folders = [FolderModel(name: "Home", path: NSHomeDirectory())]
        }
        // Drop any folder/tab IDs that point nowhere.
        if state.selectedFolderID == nil || folderIndex(state.selectedFolderID!) == nil {
            state.selectedFolderID = state.folders.first?.id
        }
        Store.pruneScrollback(keep: Set(state.folders.flatMap { $0.tabs.map(\.id) }))

        selectFolder(state.selectedFolderID!)

        refreshDevices()
        Notifier.shared.start()
        Notifier.shared.onClick = { [weak self] info in self?.notificationClicked(info) }
        if settings.wantsNotifications { Notifier.shared.requestPermission() }
        refreshGit()
        refreshPRs()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func buildLayout() {
        guard let contentView = window?.contentView else { return }
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.frame = contentView.bounds
        split.autoresizingMask = [.width, .height]
        contentView.addSubview(split)

        rightPane.backgroundColor = Theme.background
        rightPane.addSubview(tabBar)
        rightPane.addSubview(container)
        rightPane.addSubview(statusBar)
        statusBar.onDevToggle = { [weak self] in self?.toggleDevServer() }
        statusBar.onClick = { [weak self] in self?.probe.invalidate(); self?.refreshStatus(); self?.refreshPRs() }
        statusBar.onShellItemClick = { [weak self] index, view in self?.shellItemClicked(index, view) }
        rightPane.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutRight),
                                               name: NSView.frameDidChangeNotification, object: rightPane)

        split.addArrangedSubview(sidebar)
        split.addArrangedSubview(rightPane)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setPosition(220, ofDividerAt: 0)
        split.autosaveName = "FolderTermSplit"

        tabBar.onEmptyDoubleClick = { [weak self] in self?.newTab() }
    }

    @objc private func layoutRight() {
        let b = rightPane.bounds
        let statusH: CGFloat = 28
        let barH: CGFloat = 48
        statusBar.frame = NSRect(x: 0, y: 0, width: b.width, height: statusH)
        tabBar.frame = NSRect(x: 0, y: statusH, width: b.width, height: barH)
        let top = statusH + barH
        container.frame = NSRect(x: 0, y: top, width: b.width, height: max(0, b.height - top))
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { 140 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { 420 }
    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    // MARK: Lookup

    func folderIndex(_ id: UUID) -> Int? { state.folders.firstIndex { $0.id == id } }
    private var currentFolderIndex: Int? { state.selectedFolderID.flatMap(folderIndex) }
    private var currentFolder: FolderModel? { currentFolderIndex.map { state.folders[$0] } }
    var currentTabID: UUID? { currentFolder?.selectedTabID }
    var currentSession: TerminalSession? { currentTabID.flatMap { sessions[$0] } }

    func location(ofTab id: UUID) -> (Int, Int)? {
        for (fi, f) in state.folders.enumerated() {
            if let ti = f.tabs.firstIndex(where: { $0.id == id }) { return (fi, ti) }
        }
        return nil
    }

    private func session(for tab: TabModel) -> TerminalSession {
        if let s = sessions[tab.id] { return s }
        let s = TerminalSession(tabID: tab.id, cwd: tab.cwd, fontSize: CGFloat(state.fontSize))
        s.delegate = self
        sessions[tab.id] = s
        s.view.isHidden = true
        container.addSubview(s.view)
        container.needsLayout = true
        return s
    }

    func title(for tab: TabModel) -> String {
        if let t = tab.customTitle, !t.isEmpty { return t }
        if let t = sessions[tab.id]?.terminalTitle { return t }
        let home = NSHomeDirectory()
        if tab.cwd == home { return "~" }
        return (tab.cwd as NSString).lastPathComponent
    }

    // MARK: Rendering

    private func reloadSidebar() {
        var pills: [PillView] = []
        for (i, f) in state.folders.enumerated() {
            let p = PillView(title: f.name)
            p.isSelected = f.id == state.selectedFolderID
            let decor = sidebarDecor(f)
            p.badges = decor.badges
            p.subtitle = decor.subtitle
            p.toolTip = decor.tip
            let id = f.id
            p.onClick = { [weak self] in self?.selectFolder(id) }
            p.onDoubleClick = { [weak self] in self?.renameFolder(id) }
            p.onClose = { [weak self] in self?.deleteFolder(id) }
            p.onMiddleClick = { [weak self] in self?.deleteFolder(id) }
            p.closeToolTip = "Close project"
            p.contextMenu = { [weak self] in self?.folderMenu(id, index: i) }
            pills.append(p)
        }
        let newPill = PillView(title: "New…")
        newPill.dashed = true
        newPill.onClick = { [weak self] in self?.newFolder() }
        lastSidebarSignature = sidebarSignature()
        pills.append(newPill)
        sidebar.setPills(pills)
    }

    enum Badges {
        static let claudeWorking = PillView.Badge(text: "✻", color: Theme.ns(0xffb86c).withAlphaComponent(0.8))
        static let claudeWaiting = PillView.Badge(text: "✻ waiting", color: Theme.ns(0xff6ac1), bold: true)
        static func dev(_ ports: [Int]) -> PillView.Badge {
            PillView.Badge(text: ports.first.map { "▶ :\($0)" } ?? "▶ dev", color: Theme.ns(0x5af78e))
        }
    }

    private func devRunning(_ f: FolderModel) -> Bool {
        f.devTabID.flatMap { sessions[$0] }?.isBusy == true
    }

    /// What a project pill shows: git state as a dim second line, and badges for what you may act on.
    private func sidebarDecor(_ f: FolderModel) -> (subtitle: String, badges: [PillView.Badge], tip: String) {
        var badges: [PillView.Badge] = []
        var lines = [f.path]
        let claude = f.tabs.compactMap { sessions[$0.id]?.claudeState }
        if claude.contains(.waiting) { badges.append(Badges.claudeWaiting); lines.append("✻ Claude Code is waiting for you") }
        else if claude.contains(.working) { badges.append(Badges.claudeWorking); lines.append("✻ Claude Code is working") }
        if devRunning(f) {
            let ports = devPorts[f.id] ?? []
            badges.append(Badges.dev(ports))
            lines.append("▶ dev server running" + (ports.isEmpty ? "" : " on " + ports.map { ":\($0)" }.joined(separator: " ")))
        }
        let subtitle: String
        if let g = gitInfo[f.id] {
            subtitle = g.short
            lines.append(g.summary + "  (± changed files, ↑ to push, ↓ to pull)")
        } else {
            subtitle = (f.path as NSString).abbreviatingWithTildeInPath
        }
        return (subtitle, badges, lines.joined(separator: "\n"))
    }

    private func sidebarSignature() -> String {
        state.folders.map { f in
            let d = sidebarDecor(f)
            return "\(f.id)|\(d.subtitle)|\(d.badges.map(\.text).joined(separator: ","))|\(d.tip)"
        }.joined(separator: "\n")
    }

    /// Rebuilds the sidebar only when a pill's dots or tooltip would change.
    func refreshSidebarIfNeeded() {
        if sidebarSignature() != lastSidebarSignature { reloadSidebar() }
    }

    func reloadTabBar() {
        guard let folder = currentFolder else { return }
        var pills: [PillView] = []
        for (i, t) in folder.tabs.enumerated() {
            let p = PillView(title: title(for: t))
            p.isSelected = t.id == folder.selectedTabID
            p.toolTip = t.cwd
            switch sessions[t.id]?.claudeState {
            case .working?: p.badges = [Badges.claudeWorking]; p.toolTip = t.cwd + "\n✻ Claude Code is working"
            case .waiting?: p.badges = [Badges.claudeWaiting]; p.toolTip = t.cwd + "\n✻ Claude Code is waiting for you"
            case nil: break
            }
            let id = t.id
            p.onClick = { [weak self] in self?.selectTab(id) }
            p.onDoubleClick = { [weak self] in self?.renameTab(id) }
            p.onClose = { [weak self] in self?.closeTab(id) }
            p.onMiddleClick = { [weak self] in self?.closeTab(id) }
            p.contextMenu = { [weak self] in self?.tabMenu(id, index: i, count: folder.tabs.count) }
            pills.append(p)
        }
        let add = PillView(title: "+", centered: true)
        add.onClick = { [weak self] in self?.newTab() }
        add.toolTip = "New tab (⌘T)"
        tabBar.setPills(pills, add: add)
    }

    private func showCurrentTab() {
        let activeID = currentTabID
        for (id, s) in sessions { s.view.isHidden = id != activeID }
        container.emptyLabel.isHidden = activeID != nil
        if let id = activeID, let (fi, ti) = location(ofTab: id) {
            let s = session(for: state.folders[fi].tabs[ti])
            s.view.isHidden = false
            container.layoutSubtreeIfNeeded()
            s.startIfNeeded()
            window?.makeFirstResponder(s.view)
        }
        refreshStatus()
        refreshDevButton()
        window?.title = currentFolder.map { "\($0.name) — FolderTerm" } ?? "FolderTerm"
    }

    private func refreshAll() {
        reloadSidebar()
        reloadTabBar()
        showCurrentTab()
        scheduleSave()
    }

    // MARK: Folder actions

    func selectFolder(_ id: UUID) {
        state.selectedFolderID = id
        if let fi = folderIndex(id) {
            if state.folders[fi].tabs.isEmpty {
                let t = TabModel(cwd: state.folders[fi].path)
                state.folders[fi].tabs.append(t)
                state.folders[fi].selectedTabID = t.id
            }
            if state.folders[fi].selectedTabID == nil || !state.folders[fi].tabs.contains(where: { $0.id == state.folders[fi].selectedTabID }) {
                state.folders[fi].selectedTabID = state.folders[fi].tabs.first?.id
            }
        }
        refreshAll()
    }

    @objc func newFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Folder"
        panel.message = "Choose the directory new tabs in this folder should open in"
        panel.directoryURL = URL(fileURLWithPath: currentSession?.cwd ?? NSHomeDirectory())
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            let f = FolderModel(name: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent, path: url.path)
            self.state.folders.append(f)
            self.selectFolder(f.id)
        }
    }

    func renameFolder(_ id: UUID) {
        guard let fi = folderIndex(id) else { return }
        Prompt.text("Rename Folder", initial: state.folders[fi].name, window: window) { [weak self] name in
            guard let self, let name, !name.isEmpty, let fi = self.folderIndex(id) else { return }
            self.state.folders[fi].name = name
            self.refreshAll()
        }
    }

    func changeFolderDirectory(_ id: UUID) {
        guard let fi = folderIndex(id) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: state.folders[fi].path)
        panel.prompt = "Use Directory"
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self, let fi = self.folderIndex(id) else { return }
            self.state.folders[fi].path = url.path
            self.scheduleSave()
            self.reloadSidebar()
        }
    }

    @objc func closeCurrentFolder() {
        if let id = state.selectedFolderID { deleteFolder(id) }
    }

    func deleteFolder(_ id: UUID) {
        guard let fi = folderIndex(id) else { return }
        let f = state.folders[fi]
        let alert = NSAlert()
        alert.messageText = "Close project “\(f.name)”?"
        alert.informativeText = f.tabs.isEmpty ? "" : "Its \(f.tabs.count) tab(s) will be closed. Files on disk are not touched."
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self, let fi = self.folderIndex(id) else { return }
            for t in self.state.folders[fi].tabs { self.disposeSession(t.id) }
            self.state.folders.remove(at: fi)
            if self.state.folders.isEmpty {
                self.state.folders = [FolderModel(name: "Home", path: NSHomeDirectory())]
            }
            if self.state.selectedFolderID == id {
                self.state.selectedFolderID = self.state.folders[min(fi, self.state.folders.count - 1)].id
            }
            self.selectFolder(self.state.selectedFolderID!)
        }
    }

    func moveFolder(_ id: UUID, by delta: Int) {
        guard let fi = folderIndex(id) else { return }
        let ni = fi + delta
        guard ni >= 0, ni < state.folders.count else { return }
        state.folders.swapAt(fi, ni)
        refreshAll()
    }

    private func folderMenu(_ id: UUID, index: Int) -> NSMenu {
        let m = NSMenu()
        m.addItem(ClosureMenuItem("New Tab Here") { [weak self] in self?.selectFolder(id); self?.newTab() })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Rename…") { [weak self] in self?.renameFolder(id) })
        m.addItem(ClosureMenuItem("Change Directory…") { [weak self] in self?.changeFolderDirectory(id) })
        m.addItem(ClosureMenuItem("Reveal in Finder") { [weak self] in
            guard let self, let fi = self.folderIndex(id) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: self.state.folders[fi].path)])
        })
        m.addItem(.separator())
        let up = ClosureMenuItem("Move Up") { [weak self] in self?.moveFolder(id, by: -1) }
        up.isEnabled = index > 0
        let down = ClosureMenuItem("Move Down") { [weak self] in self?.moveFolder(id, by: 1) }
        down.isEnabled = index < state.folders.count - 1
        m.addItem(up); m.addItem(down)
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Close Project…") { [weak self] in self?.deleteFolder(id) })
        m.autoenablesItems = false
        return m
    }

    // MARK: Tab actions

    @objc func newTab() {
        guard let fi = currentFolderIndex else { return }
        // Open where you are working in this folder: the active tab's live directory,
        // falling back to the folder's own directory.
        var dir = state.folders[fi].path
        if let s = currentSession, s.isStarted {
            s.refreshCwd()
            if FileManager.default.fileExists(atPath: s.cwd) { dir = s.cwd }
        }
        let t = TabModel(cwd: dir)
        let insertAt = state.folders[fi].tabs.firstIndex { $0.id == state.folders[fi].selectedTabID }.map { $0 + 1 } ?? state.folders[fi].tabs.count
        state.folders[fi].tabs.insert(t, at: insertAt)
        state.folders[fi].selectedTabID = t.id
        refreshAll()
    }

    func selectTab(_ id: UUID) {
        guard let (fi, _) = location(ofTab: id) else { return }
        state.selectedFolderID = state.folders[fi].id
        state.folders[fi].selectedTabID = id
        refreshAll()
    }

    @objc func closeCurrentTab() {
        if let id = currentTabID { closeTab(id) }
    }

    func closeTab(_ id: UUID) {
        guard let (fi, ti) = location(ofTab: id) else { return }
        disposeSession(id)
        state.folders[fi].tabs.remove(at: ti)
        if state.folders[fi].devTabID == id { state.folders[fi].devTabID = nil }
        if state.folders[fi].selectedTabID == id {
            let tabs = state.folders[fi].tabs
            state.folders[fi].selectedTabID = tabs.isEmpty ? nil : tabs[min(ti, tabs.count - 1)].id
        }
        refreshAll()
    }

    // MARK: Dev server

    private var devScriptCache: (key: String, at: Date, script: DevScript?)?

    /// Nearest package.json with dev/start, starting where you are working: the active tab's
    /// directory (walking up), else the folder's directory. Re-read at most every 5 s.
    private func currentDevScript() -> DevScript? {
        guard let fi = currentFolderIndex else { return nil }
        let folder = state.folders[fi]
        // The dev tab's own cwd isn't a good guide (it may be anywhere); use the directory it was started for.
        if let id = folder.devTabID, let s = sessions[id], s.isBusy, let running = runningDevScript[folder.id] {
            return running
        }
        var from = currentSession?.cwd ?? folder.tabs.first { $0.id == folder.selectedTabID }?.cwd
        if folder.selectedTabID == folder.devTabID, let other = folder.tabs.first(where: { $0.id != folder.devTabID }) {
            from = sessions[other.id]?.cwd ?? other.cwd
        }
        let key = "\(from ?? "")|\(folder.path)"
        if let c = devScriptCache, c.key == key, Date().timeIntervalSince(c.at) < 5 { return c.script }
        let s = DevScript.find(from: from, fallback: folder.path)
        devScriptCache = (key, Date(), s)
        return s
    }

    /// What each folder's dev tab was started with (so the label stays right while it runs).
    private var runningDevScript: [UUID: DevScript] = [:]

    private func devSession(for fi: Int) -> TerminalSession? {
        guard let id = state.folders[fi].devTabID, let (f, t) = location(ofTab: id), f == fi else { return nil }
        return session(for: state.folders[f].tabs[t])
    }

    func refreshDevButton() {
        guard let fi = currentFolderIndex else { statusBar.showDevButton(nil); return }
        let script = currentDevScript()
        if let id = state.folders[fi].devTabID, let s = sessions[id], s.isBusy {
            statusBar.showDevButton(.running(command: script?.command ?? "dev server"))
            statusBar.showDevPorts(devPorts[state.folders[fi].id] ?? [])
            return
        } else if let script {
            statusBar.showDevButton(.start(command: script.command))
        } else {
            statusBar.showDevButton(nil)
        }
        statusBar.showDevPorts([])
    }

    @objc func toggleDevServer() {
        guard let fi = currentFolderIndex else { return }
        if let id = state.folders[fi].devTabID, let s = sessions[id], s.isBusy {
            s.interrupt()
        } else {
            devScriptCache = nil
            guard let script = currentDevScript() else { NSSound.beep(); return }
            runningDevScript[state.folders[fi].id] = script
            let s: TerminalSession
            if let existing = devSession(for: fi) {
                s = existing
                // Make sure it runs from the project root even if someone cd'd away in that tab.
                s.run(command: "cd \(Self.shellQuote(script.directory)) && \(script.command)")
            } else {
                let tab = TabModel(customTitle: "▶ dev", cwd: script.directory)
                state.folders[fi].tabs.append(tab)
                state.folders[fi].devTabID = tab.id
                s = session(for: tab)
                container.layoutSubtreeIfNeeded()   // give the PTY its real size before the shell starts
                s.run(command: script.command)
                reloadTabBar()
                scheduleSave()
            }
        }
        refreshDevButton()
        // Re-check shortly: the job takes a moment to start or stop.
        for delay in [0.5, 1.5, 5.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refreshDevButton() }
        }
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func disposeSession(_ id: UUID) {
        if let s = sessions.removeValue(forKey: id) {
            s.delegate = nil
            s.terminate()
            s.view.removeFromSuperview()
        }
        Store.deleteScrollback(id)
    }

    func renameTab(_ id: UUID) {
        guard let (fi, ti) = location(ofTab: id) else { return }
        let current = state.folders[fi].tabs[ti].customTitle ?? title(for: state.folders[fi].tabs[ti])
        Prompt.text("Rename Tab", message: "Leave empty to use the automatic title.", initial: current, window: window) { [weak self] name in
            guard let self, let name, let (fi, ti) = self.location(ofTab: id) else { return }
            self.state.folders[fi].tabs[ti].customTitle = name.isEmpty ? nil : name
            self.refreshAll()
        }
    }

    @objc func renameCurrentTab() { if let id = currentTabID { renameTab(id) } }

    func moveTab(_ id: UUID, by delta: Int) {
        guard let (fi, ti) = location(ofTab: id) else { return }
        let ni = ti + delta
        guard ni >= 0, ni < state.folders[fi].tabs.count else { return }
        state.folders[fi].tabs.swapAt(ti, ni)
        refreshAll()
    }

    private func tabMenu(_ id: UUID, index: Int, count: Int) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        m.addItem(ClosureMenuItem("Rename…") { [weak self] in self?.renameTab(id) })
        let left = ClosureMenuItem("Move Left") { [weak self] in self?.moveTab(id, by: -1) }
        left.isEnabled = index > 0
        let right = ClosureMenuItem("Move Right") { [weak self] in self?.moveTab(id, by: 1) }
        right.isEnabled = index < count - 1
        m.addItem(left); m.addItem(right)
        let move = NSMenuItem(title: "Move to Folder", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for f in state.folders where f.id != state.selectedFolderID {
            let fid = f.id
            sub.addItem(ClosureMenuItem(f.name) { [weak self] in self?.moveTab(id, toFolder: fid) })
        }
        move.submenu = sub
        move.isEnabled = !sub.items.isEmpty
        m.addItem(move)
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Close Tab") { [weak self] in self?.closeTab(id) })
        return m
    }

    func moveTab(_ id: UUID, toFolder folderID: UUID) {
        guard let (fi, ti) = location(ofTab: id), let di = folderIndex(folderID) else { return }
        let tab = state.folders[fi].tabs.remove(at: ti)
        if state.folders[fi].devTabID == id { state.folders[fi].devTabID = nil }
        if state.folders[fi].selectedTabID == id {
            state.folders[fi].selectedTabID = state.folders[fi].tabs.isEmpty ? nil : state.folders[fi].tabs[min(ti, state.folders[fi].tabs.count - 1)].id
        }
        state.folders[di].tabs.append(tab)
        state.folders[di].selectedTabID = tab.id
        state.selectedFolderID = folderID
        refreshAll()
    }

    @objc func nextTab() { cycleTab(1) }
    @objc func previousTab() { cycleTab(-1) }
    private func cycleTab(_ d: Int) {
        guard let f = currentFolder, !f.tabs.isEmpty else { return }
        let i = f.tabs.firstIndex { $0.id == f.selectedTabID } ?? 0
        selectTab(f.tabs[(i + d + f.tabs.count) % f.tabs.count].id)
    }

    @objc func nextFolder() { cycleFolder(1) }
    @objc func previousFolder() { cycleFolder(-1) }
    private func cycleFolder(_ d: Int) {
        guard !state.folders.isEmpty else { return }
        let i = currentFolderIndex ?? 0
        selectFolder(state.folders[(i + d + state.folders.count) % state.folders.count].id)
    }

    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        guard let f = currentFolder, !f.tabs.isEmpty else { return }
        let n = sender.tag
        let i = n == 9 ? f.tabs.count - 1 : n - 1
        if i < f.tabs.count { selectTab(f.tabs[i].id) }
    }

    @objc func selectFolderByNumber(_ sender: NSMenuItem) {
        let i = sender.tag - 1
        if i < state.folders.count { selectFolder(state.folders[i].id) }
    }

    // MARK: View actions

    @objc func biggerFont() { setFontSize(state.fontSize + 1) }
    @objc func smallerFont() { setFontSize(state.fontSize - 1) }
    @objc func resetFont() { setFontSize(Double(Theme.defaultFontSize)) }
    private func setFontSize(_ s: Double) {
        state.fontSize = min(max(s, 8), 36)
        for s in sessions.values { s.setFontSize(CGFloat(state.fontSize)) }
        scheduleSave()
    }

    @objc func clearBuffer() { currentSession?.clearBuffer() }

    // MARK: TerminalSessionDelegate

    func sessionTitleChanged(_ session: TerminalSession) {
        if location(ofTab: session.tabID).map({ state.folders[$0.0].id }) == state.selectedFolderID {
            reloadTabBar()
        }
    }

    func sessionCwdChanged(_ session: TerminalSession) {
        guard let (fi, ti) = location(ofTab: session.tabID) else { return }
        state.folders[fi].tabs[ti].cwd = session.cwd
        if state.folders[fi].id == state.selectedFolderID { reloadTabBar() }
        scheduleSave()
    }

    func sessionEnvChanged(_ session: TerminalSession) {
        if session.tabID == currentTabID { refreshStatus() }
    }

    /// Re-probes the active shell; stale results from a previous tab are dropped.
    func refreshStatus() {
        guard let s = currentSession else { statusBar.show(nil); return }
        statusGeneration += 1
        let gen = statusGeneration
        probe.probe(env: s.effectiveEnv) { [weak self] snap in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.statusGeneration else { return }
                    self.statusBar.show(snap)
                }
            }
        }
    }

    // MARK: Pull requests

    func refreshPRs() {
        guard !prFetchRunning else { return }
        prFetchRunning = true
        probe.pullRequests(env: currentSession?.effectiveEnv ?? [:], includeTeams: settings.includeTeamReviews) { [weak self] snap in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.prFetchRunning = false
                    // Keep the last good list if a fetch fails (offline, gh hiccup).
                    guard let snap else { return }
                    self.notifyNewReviewRequests(snap)
                    self.notifyMyPRChanges(snap)
                    guard snap != self.prs else { return }
                    self.prs = snap
                    let failing = snap.mine.filter(\.ciFailed).count
                    self.statusBar.showPRs([
                        (.init(label: "My PRs",
                               detail: "Your open pull requests" + (failing > 0 ? " — \(failing) with failing checks" : ""),
                               menu: { [weak self] in
                            self?.prMenu(self?.prs?.mine ?? [], all: "https://github.com/pulls") ?? NSMenu()
                        }, suffix: failing > 0 ? " · ✗\(failing)" : ""), snap.mine.count, false),
                        (.init(label: "To review", detail: "Open PRs where you are a requested reviewer, not yet approved") { [weak self] in
                            self?.prMenu(self?.prs?.toReview ?? [], all: "https://github.com/pulls/review-requested", reviews: true) ?? NSMenu()
                        }, snap.toReview.count, true),
                    ])
                }
            }
        }
    }

    // MARK: Settings

    var settings: Settings {
        get {
            if let s = state.settings { return s }
            var s = Settings()
            if let old = state.notifyReviewRequests { s.notifyReviewRequests = old }
            return s
        }
        set {
            guard newValue != state.settings else { return }
            state.settings = newValue
            state.notifyReviewRequests = nil
            if newValue.wantsNotifications { Notifier.shared.requestPermission() }
            scheduleSave()
        }
    }

    var notifyReviewRequests: Bool { settings.notifyReviewRequests }

    @objc func toggleReviewNotifications() {
        settings.notifyReviewRequests.toggle()
        settingsWindow?.load()
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(get: { [weak self] in self?.settings ?? Settings() },
                                                      set: { [weak self] in self?.settings = $0 })
            settingsWindow?.window?.center()
        }
        settingsWindow?.load()
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    /// Notifies when one of my PRs fails or passes CI, or gets approved / changes requested.
    private func notifyMyPRChanges(_ snap: PRSnapshot) {
        defer { prevMine = Dictionary(snap.mine.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a }) }
        guard let prev = prevMine, settings.notifyMyPRs else { return }
        for pr in snap.mine {
            guard let old = prev[pr.url] else { continue }
            let name = "\(pr.repo)#\(pr.number)"
            if pr.ciFailed && !old.ciFailed {
                Notifier.shared.post(id: "ci:" + pr.url, title: "✗ Checks failed", subtitle: name, body: pr.title, info: ["url": pr.url + "/checks"])
            } else if pr.ci == "SUCCESS" && old.ci != "SUCCESS" && old.ci != nil {
                Notifier.shared.post(id: "ci:" + pr.url, title: "✓ Checks passed", subtitle: name, body: pr.title, info: ["url": pr.url])
            }
            if pr.reviewDecision != old.reviewDecision {
                switch pr.reviewDecision {
                case "APPROVED":
                    Notifier.shared.post(id: "review-state:" + pr.url, title: "Approved", subtitle: name, body: pr.title, info: ["url": pr.url])
                case "CHANGES_REQUESTED":
                    Notifier.shared.post(id: "review-state:" + pr.url, title: "Changes requested", subtitle: name, body: pr.title, info: ["url": pr.url])
                default: break
                }
            }
        }
    }

    /// Posts a notification for each review request that wasn't in the previous fetch.
    /// The first fetch ever only records what is there, so you aren't flooded on first launch.
    private func notifyNewReviewRequests(_ snap: PRSnapshot) {
        let urls = snap.toReview.map(\.url)
        if let seen = state.seenReviewPRs, notifyReviewRequests {
            for pr in snap.toReview where !seen.contains(pr.url) {
                Notifier.shared.notifyReviewRequested(pr)
            }
        }
        if state.seenReviewPRs != urls {
            state.seenReviewPRs = urls
            scheduleSave()
        }
    }

    private func prMenu(_ list: [PullRequest], all: String, reviews: Bool = false) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        if list.isEmpty {
            let none = NSMenuItem(title: "No pull requests", action: nil, keyEquivalent: "")
            none.isEnabled = false
            m.addItem(none)
        }
        for pr in list {
            var title = "\(pr.repo)#\(pr.number)  \(pr.title)"
            if !reviews {
                title = pr.ciSymbol + "  " + title
                if pr.reviewDecision == "APPROVED" { title += "  · approved" }
                if pr.reviewDecision == "CHANGES_REQUESTED" { title += "  · changes requested" }
            }
            if pr.isDraft { title += "  (draft)" }
            if reviews {
                // Submenu: open it, or check it out in the project for that repo.
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.autoenablesItems = false
                sub.addItem(ClosureMenuItem("Open on GitHub") { Self.open(pr.url) })
                let matches = state.folders.filter { gitInfo[$0.id]?.repo == pr.repo.lowercased() }
                for f in matches {
                    let fid = f.id
                    sub.addItem(ClosureMenuItem("Check Out in \(f.name)") { [weak self] in self?.checkout(pr, inFolder: fid) })
                }
                if matches.isEmpty {
                    let none = NSMenuItem(title: "No project is a clone of \(pr.repo)", action: nil, keyEquivalent: "")
                    none.isEnabled = false
                    sub.addItem(none)
                }
                item.submenu = sub
                m.addItem(item)
            } else {
                let item = ClosureMenuItem(title) { Self.open(pr.url) }
                item.toolTip = pr.ciFailed ? pr.url + " — checks failed" : pr.url
                m.addItem(item)
            }
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Open on GitHub") { Self.open(all) })
        m.addItem(ClosureMenuItem("Refresh") { [weak self] in self?.refreshPRs() })
        if reviews {
            let notify = ClosureMenuItem("Notify About New Review Requests") { [weak self] in self?.toggleReviewNotifications() }
            notify.state = notifyReviewRequests ? .on : .off
            m.addItem(notify)
            let teams = ClosureMenuItem("Include Team Review Requests") { [weak self] in
                self?.settings.includeTeamReviews.toggle()
                self?.settingsWindow?.load()
                self?.refreshPRs()
            }
            teams.state = settings.includeTeamReviews ? .on : .off
            m.addItem(teams)
        }
        return m
    }

    /// Opens a "review #N" tab in the project and runs gh pr checkout there.
    private func checkout(_ pr: PullRequest, inFolder fid: UUID) {
        runInNewTab(folder: fid, title: "review #\(pr.number)", command: "gh pr checkout \(pr.number)")
    }

    func runInNewTab(folder fid: UUID, title: String, command: String) {
        guard let fi = folderIndex(fid) else { return }
        let t = TabModel(customTitle: title, cwd: state.folders[fi].path)
        state.folders[fi].tabs.append(t)
        state.folders[fi].selectedTabID = t.id
        state.selectedFolderID = fid
        refreshAll()
        session(for: t).run(command: command)
    }

    private static func open(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }

    // MARK: Simulators / emulators

    func refreshDevices() {
        guard !deviceScanRunning else { return }
        deviceScanRunning = true
        DeviceProbe.queue.async {
            let found = DeviceProbe.scan()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.deviceScanRunning = false
                    guard found != self.devices || self.statusBarNeedsDevices else { return }
                    self.statusBarNeedsDevices = false
                    self.devices = found
                    self.statusBar.showDevices(self.deviceItems())
                }
            }
        }
    }
    private var statusBarNeedsDevices = true

    private func deviceItems() -> [StatusBarView.DeviceItem] {
        var items: [StatusBarView.DeviceItem] = []
        let ios = devices.ios
        if !ios.isEmpty || devices.simulatorAppOpen {
            let label = ios.isEmpty ? "iOS Simulator app" : "iOS " + (ios.count == 1 ? ios[0].name : "\(ios.count) simulators")
            let detail = ios.isEmpty ? "Simulator.app is open (no booted devices)"
                : "Booted iOS simulators:\n" + ios.map { "\($0.name) — \($0.runtime)" }.joined(separator: "\n")
            items.append(.init(label: label, detail: detail) { [weak self] in self?.iosMenu() ?? NSMenu() })
        }
        let android = devices.android
        if !android.isEmpty {
            let label = "Android " + (android.count == 1 ? android[0].avd : "\(android.count) emulators")
            let detail = "Running Android emulators:\n" + android.map(\.avd).joined(separator: "\n")
            items.append(.init(label: label, detail: detail) { [weak self] in self?.androidMenu() ?? NSMenu() })
        }
        return items
    }

    private func iosMenu() -> NSMenu {
        let m = NSMenu()
        for sim in devices.ios {
            let udid = sim.udid
            m.addItem(ClosureMenuItem("Shut Down \(sim.name) (\(sim.runtime))") { [weak self] in
                self?.runDeviceAction { DeviceProbe.shutdownSimulator(udid) }
            })
        }
        if !devices.ios.isEmpty { m.addItem(.separator()) }
        m.addItem(ClosureMenuItem("Shut Down All iOS Simulators") { [weak self] in self?.shutDownIOSSimulators() })
        addCloseAll(to: m)
        return m
    }

    private func androidMenu() -> NSMenu {
        let m = NSMenu()
        for emu in devices.android {
            m.addItem(ClosureMenuItem("Stop \(emu.avd)") { [weak self] in
                self?.runDeviceAction { DeviceProbe.killEmulator(emu) }
            })
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Stop All Android Emulators") { [weak self] in self?.stopAndroidEmulators() })
        addCloseAll(to: m)
        return m
    }

    private func addCloseAll(to m: NSMenu) {
        m.addItem(.separator())
        let all = ClosureMenuItem("Close All Simulators & Emulators") { [weak self] in self?.closeAllDevices() }
        all.keyEquivalent = "k"
        all.keyEquivalentModifierMask = [.command, .option]
        m.addItem(all)
    }

    @objc func shutDownIOSSimulators() { runDeviceAction { DeviceProbe.shutdownAllSimulators() } }
    @objc func stopAndroidEmulators() { runDeviceAction { DeviceProbe.killAllEmulators() } }
    @objc func closeAllDevices() {
        runDeviceAction {
            let g = DispatchGroup()
            DispatchQueue.global().async(group: g) { DeviceProbe.shutdownAllSimulators() }
            DispatchQueue.global().async(group: g) { DeviceProbe.killAllEmulators() }
            g.wait()
        }
    }

    /// Runs a blocking shutdown off the main thread, then rescans.
    private func runDeviceAction(_ work: @escaping @Sendable () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            work()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.refreshDevices() } }
        }
    }

    func sessionEnded(_ session: TerminalSession) {
        // Shell exited (e.g. `exit`): close the tab, like iTerm2.
        guard !isQuitting else { return }
        closeTab(session.tabID)
    }

    // MARK: Persistence

    private func poll() {
        for s in sessions.values { s.refreshCwd() }
        ticks += 1
        refreshDevButton()
        if ticks % 5 == 0 { refreshDevices() }   // every ~10 s
        if ticks % 15 == 0 { saveScrollbacks(); refreshStatus() }   // every ~30 s
        if ticks % max(30, settings.prPollMinutes * 30) == 0 { refreshPRs() }
        if ticks % 5 == 0 { refreshGit() }        // every ~10 s
        if ticks % 15 == 0 { checkAwsExpiry() }   // every ~30 s
        refreshDevPorts()
        var tabsChanged = false
        for s in sessions.values {
            let r = s.tickClaude()
            guard r.changed else { continue }
            tabsChanged = true
            if s.claudeState == .waiting, let worked = r.workedFor, worked >= 8 { claudeIsWaiting(s, workedFor: worked) }
        }
        if tabsChanged { reloadTabBar() }
        refreshSidebarIfNeeded()
    }

    func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if let self { Store.save(self.state) } }
        }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    private func saveScrollbacks() {
        for s in sessions.values where s.isStarted {
            Store.saveScrollback(s.tabID, s.scrollbackText())
        }
    }

    /// Called on quit / logout / restart.
    func saveEverything() {
        isQuitting = true
        for s in sessions.values { s.refreshCwd() }
        saveScrollbacks()
        saveWork?.cancel()
        Store.save(state)
    }

    // Closing the window hides it; the app keeps the shells running until quit.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}
