import AppKit
import Darwin
import SwiftTerm

@MainActor
protocol TerminalSessionDelegate: AnyObject {
    func sessionTitleChanged(_ session: TerminalSession)
    func sessionCwdChanged(_ session: TerminalSession)
    func sessionEnded(_ session: TerminalSession)
    func sessionEnvChanged(_ session: TerminalSession)
    func sessionCommandFinished(_ session: TerminalSession, command: String, status: Int32, duration: TimeInterval)
    func sessionActivityChanged(_ session: TerminalSession)
    func sessionBell(_ session: TerminalSession)
    /// A ⌘-clicked link that isn't a URL. Return true if it was handled as a file.
    func sessionOpenFileLink(_ session: TerminalSession, _ link: String) -> Bool
}

/// Terminal view that offers ⌘-clicked file paths to the app before treating them as URLs.
final class FTTerminalView: LocalProcessTerminalView {
    var onFileLink: ((String) -> Bool)?

    override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        let link = request.link
        if !link.contains("://"), !link.hasPrefix("mailto:"), onFileLink?(link) == true { return }
        super.requestOpenLink(source: source, request: request)
    }
}

/// When the process last printed something. Written on SwiftTerm's I/O thread.
final class OutputClock: @unchecked Sendable {
    private let lock = NSLock()
    private var last: CFAbsoluteTime = 0
    func touch() { lock.lock(); last = CFAbsoluteTimeGetCurrent(); lock.unlock() }
    var secondsSinceOutput: Double { lock.lock(); defer { lock.unlock() }; return CFAbsoluteTimeGetCurrent() - last }
}

/// One shell running in one terminal view. Lives as long as its tab.
@MainActor
final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    let tabID: UUID
    let view: FTTerminalView
    weak var delegate: TerminalSessionDelegate?

    private(set) var terminalTitle: String?
    private(set) var cwd: String
    private var started = false
    private var oscObservation: Any?
    /// Environment reported by the shell integration at the last prompt (nil = no integration).
    private(set) var shellEnv: [String: String]?
    private var pendingCommand: String?
    private var sawPrompt = false

    /// The command running now, as typed (from the shell integration), and when it started.
    private(set) var runningCommand: String?
    private(set) var commandStart: Date?
    private let clock = OutputClock()

    enum ClaudeState { case working, waiting }
    /// Set while Claude Code runs in this tab: working while it prints, waiting when it has gone quiet.
    private(set) var claudeState: ClaudeState?
    private var workingSince: Date?

    init(tabID: UUID, cwd: String, fontSize: CGFloat) {
        self.tabID = tabID
        self.cwd = cwd
        self.view = FTTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        super.init()
        Theme.apply(to: view, fontSize: fontSize)
        // Match iTerm2 "Option key sends: Normal" so Option+key still types @ [ ] { } | etc.
        view.optionAsMetaKey = false
        view.optionAsMetaKeyForFunctionalKeys = true
        view.processDelegate = self
        oscObservation = view.observeOscEvents(codes: [ShellIntegration.oscCode]) { [weak self] event in
            let command = ShellIntegration.parseCommand(event.payload)
            let env = command == nil ? ShellIntegration.parse(event.payload) : [:]
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let command { self?.commandStarted(command) } else { self?.receive(env: env) }
                }
            }
        }
        let clock = self.clock
        view.setProcessOutputHandler { clock.touch() }
        view.onFileLink = { [weak self] link in
            guard let self else { return false }
            return self.delegate?.sessionOpenFileLink(self, link) ?? false
        }
    }

    private func commandStarted(_ command: String) {
        runningCommand = command
        commandStart = Date()
        if Self.isClaude(command) {
            claudeState = .working
            workingSince = Date()
            delegate?.sessionActivityChanged(self)
        }
    }

    /// `claude …`, possibly after VAR=value assignments, or `npx @anthropic-ai/claude-code`.
    static func isClaude(_ command: String) -> Bool {
        let words = command.split(separator: " ").map(String.init).drop { $0.contains("=") && !$0.hasPrefix("-") }
        guard let first = words.first else { return false }
        if (first as NSString).lastPathComponent == "claude" { return true }
        return ["npx", "bunx", "pnpx"].contains(first) && words.contains { $0.contains("claude-code") }
    }

    /// Moves Claude between working and waiting based on output. Returns true when the state changed,
    /// and how long it had been working when it just went quiet.
    func tickClaude() -> (changed: Bool, workedFor: TimeInterval?) {
        guard let state = claudeState else { return (false, nil) }
        let quietFor: Double = 2.5
        let new: ClaudeState = clock.secondsSinceOutput < quietFor ? .working : .waiting
        guard new != state else { return (false, nil) }
        claudeState = new
        if new == .working {
            workingSince = Date()
            return (true, nil)
        }
        let worked = workingSince.map { Date().timeIntervalSince($0) - quietFor }
        workingSince = nil
        return (true, worked)
    }

    private func receive(env reported: [String: String]) {
        var env = reported
        let status = env.removeValue(forKey: "FT_STATUS")   // exit status, not part of the environment
        if let status, let start = commandStart, let command = runningCommand {
            runningCommand = nil
            commandStart = nil
            let wasClaude = claudeState != nil
            claudeState = nil
            workingSince = nil
            delegate?.sessionCommandFinished(self, command: command, status: Int32(status) ?? 0,
                                             duration: Date().timeIntervalSince(start))
            if wasClaude { delegate?.sessionActivityChanged(self) }
        }
        let changed = env != shellEnv
        shellEnv = env
        sawPrompt = true
        if let cmd = pendingCommand {
            pendingCommand = nil
            view.send(txt: cmd + "\r")
        }
        if let pwd = env["PWD"], !pwd.isEmpty, pwd != cwd {
            cwd = pwd
            delegate?.sessionCwdChanged(self)
        }
        if changed { delegate?.sessionEnvChanged(self) }
    }

    /// Best guess at the shell's environment: what the integration reported, else what we launched it with.
    var effectiveEnv: [String: String] {
        if let e = shellEnv { return e }
        var e = Self.baseEnvironment()
        e["PWD"] = cwd
        return e
    }

    /// Starts the shell. Restores saved scrollback first so the tab looks like it did before the restart.
    func startIfNeeded() {
        guard !started else { return }
        started = true

        if let saved = Store.loadScrollback(tabID), !saved.isEmpty {
            let text = saved.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\n", with: "\r\n")
            view.feed(text: text)
            view.feed(text: "\r\n\u{1b}[2m── restored \(Self.stamp()) ──\u{1b}[0m\r\n")
        }

        let shell = Self.userShell()
        let dir = FileManager.default.fileExists(atPath: cwd) ? cwd : NSHomeDirectory()
        view.startProcess(executable: shell,
                          args: [],
                          environment: Self.environment(),
                          execName: "-" + (shell as NSString).lastPathComponent,
                          currentDirectory: dir)
    }

    var isStarted: Bool { started }

    /// Types a command into the shell. Waits for the first prompt (reported by the shell
    /// integration) so it isn't lost while the shell is still loading its config.
    func run(command: String) {
        startIfNeeded()
        if sawPrompt {
            view.send(txt: command + "\r")
        } else {
            pendingCommand = command
            // Shells without the integration never report a prompt; send it anyway after a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, let cmd = self.pendingCommand else { return }
                self.pendingCommand = nil
                self.view.send(txt: cmd + "\r")
            }
        }
    }

    /// True while a command is queued or a job owns the terminal's foreground (i.e. not at the prompt).
    var isBusy: Bool {
        if pendingCommand != nil { return true }
        return foregroundJobPGID() != nil
    }

    /// Process group of the foreground job, or nil when the shell itself is in the foreground.
    func foregroundJobPGID() -> pid_t? {
        guard started, let pid = view.process?.shellPid, pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let tpgid = pid_t(bitPattern: info.e_tpgid)
        let shellPgid = pid_t(bitPattern: info.pbi_pgid)
        return (tpgid > 0 && tpgid != shellPgid) ? tpgid : nil
    }

    /// Ctrl-C to the foreground job; if it's still running after a few seconds, SIGTERM what's left.
    func interrupt() {
        pendingCommand = nil
        guard started else { return }
        view.send(txt: "\u{03}")
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if let pg = self?.foregroundJobPGID() { killpg(pg, SIGTERM) }
        }
    }

    func terminate() {
        if started { view.terminate() }
    }

    func setFontSize(_ size: CGFloat) {
        view.font = Theme.font(size: size)
    }

    func clearBuffer() {
        // Wipe screen + scrollback in the view, then ask the shell to redraw its prompt.
        view.feed(text: "\u{1b}[H\u{1b}[2J\u{1b}[3J")
        view.send(txt: "\u{0c}")
    }

    /// Plain text of the main buffer (scrollback + screen), trailing blank lines removed.
    func scrollbackText(maxLines: Int = 5000) -> String {
        let data = view.getBufferAsData(kind: .normal)
        guard var text = String(data: data, encoding: .utf8) else { return "" }
        var lines = text.components(separatedBy: "\n").map { line -> String in
            var l = line
            while l.last == " " { l.removeLast() }
            return l
        }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        // Drop the prompt line the shell is sitting at; a fresh one will be printed.
        if !lines.isEmpty { lines.removeLast() }
        if lines.count > maxLines { lines = Array(lines.suffix(maxLines)) }
        text = lines.joined(separator: "\n")
        return text
    }

    /// Reads the shell's real cwd from the kernel (works without shell integration / OSC 7).
    func refreshCwd() {
        guard started, let pid = view.process?.shellPid, pid > 0 else { return }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        if !path.isEmpty, path != cwd {
            cwd = path
            delegate?.sessionCwdChanged(self)
        }
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        terminalTitle = title.isEmpty ? nil : title
        delegate?.sessionTitleChanged(self)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory, let url = URL(string: directory), url.isFileURL else { return }
        cwd = url.path
        delegate?.sessionCwdChanged(self)
    }

    func bellRang(source: LocalProcessTerminalView, style: BellStyle) {
        delegate?.sessionBell(self)
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        delegate?.sessionEnded(self)
    }

    // MARK: helpers

    static func userShell() -> String {
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell {
            let s = String(cString: sh)
            if !s.isEmpty { return s }
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    static func environment() -> [String] {
        var env = baseEnvironment()
        env.merge(ShellIntegration.environment(shell: userShell(), base: env)) { $1 }
        return env.map { "\($0.key)=\($0.value)" }
    }

    static func baseEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in ["TERM_SESSION_ID", "ITERM_SESSION_ID", "ITERM_PROFILE", "__CFBundleIdentifier", "XPC_SERVICE_NAME"] {
            env.removeValue(forKey: key)
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "FolderTerm"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["LC_CTYPE"] = env["LC_CTYPE"] ?? "UTF-8"
        env["HOME"] = env["HOME"] ?? NSHomeDirectory()
        env["SHELL"] = userShell()
        return env
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: Date())
    }
}
