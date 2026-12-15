import Foundation

/// Git state of a project directory, shown on its sidebar pill.
struct GitInfo: Equatable {
    var branch: String?
    var changed = 0
    var ahead = 0
    var behind = 0
    /// "owner/name" of the GitHub origin, if any.
    var repo: String?

    /// Compact form for the project pill: "main ±3 ↑1 ↓2".
    var short: String {
        var s = branch ?? "?"
        if changed > 0 { s += "  ±\(changed)" }
        if ahead > 0 { s += "  ↑\(ahead)" }
        if behind > 0 { s += "  ↓\(behind)" }
        return s
    }

    var summary: String {
        var parts: [String] = []
        if let branch { parts.append("⎇ \(branch)") }
        if changed > 0 { parts.append("\(changed) changed") }
        if ahead > 0 { parts.append("\(ahead) to push") }
        if behind > 0 { parts.append("\(behind) to pull") }
        if branch != nil && changed == 0 && ahead == 0 { parts.append("clean") }
        return parts.joined(separator: " · ")
    }
}

/// Who is listening on a TCP port.
struct PortHolder {
    var pid: Int32
    var command: String
    var cwd: String?
}

/// Small blocking helpers around git and lsof. Call them off the main thread.
enum GitProbe {
    static let queue = DispatchQueue(label: "folderterm.git", qos: .utility)

    static func info(for dir: String) -> GitInfo? {
        guard let out = run("/usr/bin/git", ["-C", dir, "status", "--porcelain=v2", "--branch"], timeout: 5),
              out.status == 0 else { return nil }
        var g = GitInfo()
        for line in out.text.split(separator: "\n") {
            if line.hasPrefix("# branch.head ") {
                let b = String(line.dropFirst("# branch.head ".count))
                g.branch = b == "(detached)" ? "detached" : b
            } else if line.hasPrefix("# branch.ab ") {
                for part in line.dropFirst("# branch.ab ".count).split(separator: " ") {
                    if part.hasPrefix("+") { g.ahead = Int(part.dropFirst()) ?? 0 }
                    if part.hasPrefix("-") { g.behind = Int(part.dropFirst()) ?? 0 }
                }
            } else if !line.hasPrefix("#") {
                g.changed += 1
            }
        }
        if let url = run("/usr/bin/git", ["-C", dir, "config", "--get", "remote.origin.url"], timeout: 3)?.text {
            g.repo = githubRepo(fromRemote: url.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return g
    }

    /// "git@github.com:owner/name.git" or "https://github.com/owner/name" → "owner/name".
    static func githubRepo(fromRemote url: String) -> String? {
        var s = url
        for prefix in ["git@github.com:", "ssh://git@github.com/", "https://github.com/", "http://github.com/"] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
            if s.hasSuffix(".git") { s.removeLast(4) }
            while s.hasSuffix("/") { s.removeLast() }
            return s.split(separator: "/").count == 2 ? s.lowercased() : nil
        }
        return nil
    }

    /// TCP ports that processes in this process group listen on (the dev server and its children).
    static func listeningPorts(processGroup pgid: pid_t) -> [Int] {
        guard let out = run("/usr/sbin/lsof", ["-nP", "-a", "-g", "\(pgid)", "-iTCP", "-sTCP:LISTEN", "-Fn"], timeout: 4) else { return [] }
        var ports = Set<Int>()
        for line in out.text.split(separator: "\n") where line.hasPrefix("n") {
            if let colon = line.lastIndex(of: ":"), let p = Int(line[line.index(after: colon)...]) { ports.insert(p) }
        }
        return ports.sorted()
    }

    /// The process listening on a TCP port, with its working directory.
    static func holder(ofPort port: Int) -> PortHolder? {
        guard let out = run("/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"], timeout: 4) else { return nil }
        var pid: Int32?
        var cmd = "?"
        for line in out.text.split(separator: "\n") {
            if line.hasPrefix("p"), pid == nil { pid = Int32(line.dropFirst()) }
            if line.hasPrefix("c"), cmd == "?" { cmd = String(line.dropFirst()) }
        }
        guard let pid else { return nil }
        var cwd: String?
        if let c = run("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"], timeout: 4) {
            cwd = c.text.split(separator: "\n").first { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
        }
        return PortHolder(pid: pid, command: cmd, cwd: cwd)
    }

    /// Finds "address already in use" for a port in command output (Node, Python, Go, Rails…).
    static func portInUse(in text: String) -> Int? {
        let patterns = [
            #"EADDRINUSE[^\n]*?:(\d{2,5})\b"#,
            #"[Aa]ddress already in use[^\n]*?:(\d{2,5})\b"#,
            #"[Pp]ort (\d{2,5}) is already (?:in use|allocated)"#,
            #"listen tcp[^\n]*?:(\d{2,5}): bind: address already in use"#,
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            let ns = text as NSString
            if let m = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).last,
               let port = Int(ns.substring(with: m.range(at: 1))) {
                return port
            }
        }
        return nil
    }

    static func run(_ exe: String, _ args: [String], timeout: TimeInterval) -> (status: Int32, text: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"   // don't take index.lock while the user works
        env["LC_ALL"] = "C"
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}
