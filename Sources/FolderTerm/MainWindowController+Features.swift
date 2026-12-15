import AppKit

/// Git status, dev ports, port conflicts, AWS login, Claude Code, command timing, file links and the quick switcher.
extension MainWindowController {

    // MARK: Git status on project pills

    func refreshGit() {
        guard !gitScanRunning else { return }
        gitScanRunning = true
        let dirs = state.folders.map { ($0.id, $0.path) }
        GitProbe.queue.async {
            var found: [UUID: GitInfo] = [:]
            for (id, path) in dirs { if let g = GitProbe.info(for: path) { found[id] = g } }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.gitScanRunning = false
                    guard found != self.gitInfo else { return }
                    self.gitInfo = found
                    self.refreshSidebarIfNeeded()
                }
            }
        }
    }

    // MARK: Dev server ports

    func refreshDevPorts() {
        guard !portScanRunning else { return }
        var groups: [(UUID, pid_t)] = []
        for f in state.folders {
            if let id = f.devTabID, let s = sessions[id], let pg = s.foregroundJobPGID() { groups.append((f.id, pg)) }
        }
        guard !groups.isEmpty else {
            if !devPorts.isEmpty { devPorts = [:]; refreshDevButton() }
            return
        }
        portScanRunning = true
        GitProbe.queue.async {
            var found: [UUID: [Int]] = [:]
            for (id, pg) in groups {
                let ports = GitProbe.listeningPorts(processGroup: pg)
                if !ports.isEmpty { found[id] = ports }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.portScanRunning = false
                    guard found != self.devPorts else { return }
                    self.devPorts = found
                    self.refreshDevButton()
                    self.refreshSidebarIfNeeded()
                }
            }
        }
    }

    // MARK: Command finished: port conflicts and long-command notifications

    func sessionCommandFinished(_ session: TerminalSession, command: String, status: Int32, duration: TimeInterval) {
        if status != 0, duration < 180, let port = GitProbe.portInUse(in: session.scrollbackText(maxLines: 60)) {
            handlePortConflict(port: port, session: session, command: command)
        }
        if command.hasPrefix("aws sso login") || command.hasPrefix("aws sso logout") {
            probe.invalidate()
            refreshStatus()
        }
        let s = settings
        // 130 = stopped with Ctrl-C: you were there, no need to tell you.
        guard s.notifyLongCommands, duration >= Double(s.longCommandSeconds), status != 130,
              !TerminalSession.isClaude(command), !isVisible(session) else { return }
        let short = command.count > 80 ? String(command.prefix(77)) + "…" : command
        Notifier.shared.post(id: "cmd:\(session.tabID)",
                             title: status == 0 ? "✓ Finished in \(Self.duration(duration))" : "✗ Failed (exit \(status)) after \(Self.duration(duration))",
                             subtitle: short, body: place(of: session), info: ["tab": session.tabID.uuidString])
    }

    private func handlePortConflict(port: Int, session: TerminalSession, command: String) {
        guard !portConflictShowing else { return }
        portConflictShowing = true
        GitProbe.queue.async {
            let holder = GitProbe.holder(ofPort: port)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.showPortConflict(port: port, holder: holder, session: session, command: command) }
            }
        }
    }

    private func showPortConflict(port: Int, holder: PortHolder?, session: TerminalSession, command: String) {
        guard let window else { portConflictShowing = false; return }
        selectTab(session.tabID)
        var who = "Another process"
        if let h = holder {
            who = "\(h.command) (pid \(h.pid))"
            if let cwd = h.cwd {
                if let f = state.folders.first(where: { cwd == $0.path || cwd.hasPrefix($0.path + "/") }) { who += " in \(f.name)" }
                else { who += " in " + (cwd as NSString).abbreviatingWithTildeInPath }
            }
        }
        let alert = NSAlert()
        alert.messageText = "Port \(port) is already in use"
        alert.informativeText = "\(who) is listening on port \(port), so “\(command)” could not start."
        if holder != nil { alert.addButton(withTitle: "Stop It and Retry") }
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] resp in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.portConflictShowing = false
                guard let h = holder, resp == .alertFirstButtonReturn else { return }
                kill(h.pid, SIGTERM)
                Self.whenGone(h.pid, waited: 0) { session.run(command: command) }
            }
        }
    }

    /// Calls `then` once the process has exited, or after 3 s.
    private static func whenGone(_ pid: pid_t, waited: Double, then: @escaping @MainActor () -> Void) {
        if kill(pid, 0) == 0 && waited < 3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                MainActor.assumeIsolated { whenGone(pid, waited: waited + 0.25, then: then) }
            }
            return
        }
        then()
    }

    // MARK: AWS SSO

    func shellItemClicked(_ index: Int, _ view: NSView) {
        guard index == 2 else {
            probe.invalidate()
            refreshStatus()
            return
        }
        let env = currentSession?.effectiveEnv ?? [:]
        let profiles = StatusProbe.awsProfileSessions(env: env)
        let selected = env["AWS_PROFILE"].flatMap { $0.isEmpty ? nil : $0 }
        let fmt = DateFormatter(); fmt.dateFormat = "HH:mm"
        let m = NSMenu()
        m.autoenablesItems = false
        if profiles.isEmpty {
            let none = NSMenuItem(title: "No AWS SSO profiles in ~/.aws/config", action: nil, keyEquivalent: "")
            none.isEnabled = false
            m.addItem(none)
        }
        // The shell's own profile first, then the rest.
        for p in profiles.sorted(by: { ($0.name == selected ? 0 : 1, $0.name) < ($1.name == selected ? 0 : 1, $1.name) }) {
            let state = p.expires.map { "valid until \(fmt.string(from: $0))" } ?? "logged out"
            let name = p.name
            let item = ClosureMenuItem("Log In to \(name)  (\(state))") { [weak self] in self?.awsLogin(profile: name) }
            if name == selected { item.state = .on }
            m.addItem(item)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Refresh") { [weak self] in self?.probe.invalidate(); self?.refreshStatus() })
        m.popUp(positioning: nil, at: NSPoint(x: view.frame.minX, y: view.frame.maxY + 4), in: view.superview)
    }

    func awsLogin(profile: String) {
        guard let fid = state.selectedFolderID ?? state.folders.first?.id else { return }
        runInNewTab(folder: fid, title: "aws login", command: "aws sso login --profile \(Self.shellQuote(profile))")
    }

    /// Warns once per session when SSO logins are about to end.
    func checkAwsExpiry() {
        guard settings.notifyAwsExpiry else { return }
        let env = currentSession?.effectiveEnv ?? [:]
        GitProbe.queue.async {
            let profiles = StatusProbe.awsProfileSessions(env: env)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let soon = profiles.filter { p in p.expires.map { $0.timeIntervalSinceNow > 0 && $0.timeIntervalSinceNow < 10 * 60 } ?? false }
                    // Profiles sharing one SSO login expire together: one notification per expiry time.
                    for (exp, group) in Dictionary(grouping: soon, by: { $0.expires! }) {
                        let key = "\(exp.timeIntervalSince1970)"
                        guard !self.awsWarned.contains(key) else { continue }
                        self.awsWarned.insert(key)
                        let fmt = DateFormatter(); fmt.dateFormat = "HH:mm"
                        let names = group.map(\.name).sorted()
                        Notifier.shared.post(id: "aws:\(key)", title: "AWS SSO session ends at \(fmt.string(from: exp))",
                                             subtitle: names.joined(separator: ", "),
                                             body: "Click to log in again.", info: ["awsLogin": names[0]])
                    }
                }
            }
        }
    }

    // MARK: Claude Code

    func sessionActivityChanged(_ session: TerminalSession) {
        reloadTabBar()
        refreshSidebarIfNeeded()
    }

    func sessionBell(_ session: TerminalSession) {
        guard session.claudeState != nil else { return }
        claudeIsWaiting(session, workedFor: nil)
    }

    func claudeIsWaiting(_ session: TerminalSession, workedFor: TimeInterval?) {
        guard settings.notifyClaude, !isVisible(session) else { return }
        Notifier.shared.post(id: "claude:\(session.tabID)", title: "Claude Code is waiting for you",
                             subtitle: place(of: session),
                             body: workedFor.map { "Worked for \(Self.duration($0))." } ?? "",
                             info: ["tab": session.tabID.uuidString])
    }

    // MARK: File links

    func sessionOpenFileLink(_ session: TerminalSession, _ link: String) -> Bool {
        session.refreshCwd()
        return Self.openFile(link: link, cwd: session.cwd, env: session.effectiveEnv, editor: settings.editorCommand)
    }

    /// Opens "path", "path:line" or "path:line:col" (relative to cwd) in the editor. False if no such file.
    static func openFile(link: String, cwd: String, env: [String: String], editor: String) -> Bool {
        var path = link.trimmingCharacters(in: CharacterSet(charactersIn: "'\"()[]<>,"))
        var line = 1, col = 1
        // Trailing :line or :line:col (also "(12,5)" as some compilers print).
        if let m = path.range(of: #"\((\d+),(\d+)\)$"#, options: .regularExpression) {
            let nums = path[m].dropFirst().dropLast().split(separator: ",")
            line = Int(nums[0]) ?? 1; col = Int(nums[1]) ?? 1
            path = String(path[..<m.lowerBound])
        } else {
            var nums: [Int] = []
            while let r = path.range(of: #":\d+:?$"#, options: .regularExpression), nums.count < 2 {
                nums.insert(Int(path[r].filter(\.isNumber)) ?? 1, at: 0)
                path = String(path[..<r.lowerBound])
            }
            if nums.count >= 1 { line = nums[0] }
            if nums.count >= 2 { col = nums[1] }
        }
        path = (path as NSString).expandingTildeInPath
        var candidates = [path.hasPrefix("/") ? path : (cwd as NSString).appendingPathComponent(path)]
        // git diff prints a/… and b/…
        if path.hasPrefix("a/") || path.hasPrefix("b/") { candidates.append((cwd as NSString).appendingPathComponent(String(path.dropFirst(2)))) }
        guard let file = candidates.map({ ($0 as NSString).standardizingPath }).first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return false
        }
        var command = editor
        if command.isEmpty {
            let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
                + ["/usr/local/bin", "/opt/homebrew/bin", "/Applications/Visual Studio Code.app/Contents/Resources/app/bin"]
            if let code = dirs.map({ $0 + "/code" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
                command = shellQuote(code) + " -g {file}:{line}:{col}"
            } else {
                NSWorkspace.shared.open(URL(fileURLWithPath: file))
                return true
            }
        }
        command = command.replacingOccurrences(of: "{file}", with: shellQuote(file))
            .replacingOccurrences(of: "{line}", with: "\(line)")
            .replacingOccurrences(of: "{col}", with: "\(col)")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        var e = ProcessInfo.processInfo.environment
        if let path = env["PATH"] { e["PATH"] = path + ":/usr/local/bin:/opt/homebrew/bin" }
        p.environment = e
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        return true
    }

    // MARK: Quick switcher

    @objc func showQuickSwitcher() {
        guard let window else { return }
        var items: [QuickSwitcher.Item] = []
        for f in state.folders {
            let fid = f.id
            items.append(.init(title: f.name, detail: gitInfo[f.id]?.summary ?? (f.path as NSString).abbreviatingWithTildeInPath,
                               isProject: true) { [weak self] in self?.selectFolder(fid) })
            for t in f.tabs {
                let tid = t.id
                items.append(.init(title: "\(f.name) › \(title(for: t))", detail: (t.cwd as NSString).abbreviatingWithTildeInPath,
                                   isProject: false) { [weak self] in self?.selectTab(tid) })
            }
        }
        switcher.show(over: window, items: items)
    }

    // MARK: Notification clicks

    func notificationClicked(_ info: [String: String]) {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if let s = info["tab"], let id = UUID(uuidString: s) { selectTab(id) }
        if let profile = info["awsLogin"] { awsLogin(profile: profile) }
    }

    // MARK: helpers

    /// True when you can see this tab right now (so there's no need to notify).
    func isVisible(_ session: TerminalSession) -> Bool {
        NSApp.isActive && !NSApp.isHidden && window?.isVisible == true && currentTabID == session.tabID
    }

    /// "project › tab" for notifications.
    func place(of session: TerminalSession) -> String {
        guard let (fi, ti) = location(ofTab: session.tabID) else { return "" }
        return "\(state.folders[fi].name) › \(title(for: state.folders[fi].tabs[ti]))"
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }
}
