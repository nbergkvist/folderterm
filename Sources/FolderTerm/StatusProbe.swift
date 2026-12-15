import Foundation

struct StatusItem: Equatable {
    enum Level { case ok, warn, off }
    var label: String      // short text in the bar
    var detail: String     // tooltip
    var level: Level
}

struct StatusSnapshot: Equatable {
    var node: StatusItem
    var gh: StatusItem
    var aws: StatusItem
}

struct PullRequest: Equatable {
    var number: Int
    var title: String
    var url: String
    var repo: String
    var isDraft: Bool
    var approved: Bool
}

struct PRSnapshot: Equatable {
    var mine: [PullRequest]
    var toReview: [PullRequest]
}

/// Works out node / gh / AWS SSO status for one shell environment.
/// Runs off the main thread; slow results are cached for a short while.
final class StatusProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: (Date, Any)] = [:]
    private let queue = DispatchQueue(label: "folderterm.status", qos: .utility)

    func probe(env: [String: String], completion: @escaping @Sendable (StatusSnapshot) -> Void) {
        queue.async {
            let snap = StatusSnapshot(node: self.node(env), gh: self.gh(env), aws: self.aws(env))
            completion(snap)
        }
    }

    /// Forget cached auth results (e.g. on a manual refresh).
    func invalidate() {
        lock.lock(); cache.removeAll(); lock.unlock()
    }

    private func cached<T>(_ key: String, ttl: TimeInterval, _ make: () -> T) -> T {
        lock.lock()
        if let (t, v) = cache[key], Date().timeIntervalSince(t) < ttl, let v = v as? T { lock.unlock(); return v }
        lock.unlock()
        let v = make()
        lock.lock(); cache[key] = (Date(), v); lock.unlock()
        return v
    }

    // MARK: node

    private func node(_ env: [String: String]) -> StatusItem {
        guard let path = which("node", env) else {
            return StatusItem(label: "node –", detail: "No node on this shell's PATH", level: .off)
        }
        let real = (path as NSString).resolvingSymlinksInPath
        let mtime = (try? FileManager.default.attributesOfItem(atPath: real)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let version = cached("node:\(real):\(mtime)", ttl: 86400) {
            run(path, ["--version"], env: env)?.out.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
        }
        return StatusItem(label: "node \(version)", detail: path, level: .ok)
    }

    // MARK: gh

    private func gh(_ env: [String: String]) -> StatusItem {
        if env["GH_TOKEN"] == "set" || env["GITHUB_TOKEN"] == "set" {
            return StatusItem(label: "gh token (env)", detail: "GH_TOKEN / GITHUB_TOKEN is set in this shell", level: .ok)
        }
        let configDir = nonEmpty(env["GH_CONFIG_DIR"]) ?? (NSHomeDirectory() + "/.config/gh")
        let user = Self.ghUser(hostsFile: configDir + "/hosts.yml")
        guard let ghPath = which("gh", env) else {
            return StatusItem(label: "gh –", detail: "gh is not installed on this shell's PATH", level: .off)
        }
        let hasToken = cached("gh:\(configDir)", ttl: 60) {
            run(ghPath, ["auth", "token", "--hostname", "github.com"], env: env)?.status == 0
        }
        if hasToken, let user {
            return StatusItem(label: "gh \(user)", detail: "Logged in to github.com as \(user)", level: .ok)
        }
        return StatusItem(label: "gh –", detail: "Not logged in to github.com (gh auth login)", level: .off)
    }

    /// Reads the active github.com user from gh's hosts.yml.
    static func ghUser(hostsFile: String) -> String? {
        guard let text = try? String(contentsOfFile: hostsFile, encoding: .utf8) else { return nil }
        var inGithub = false
        for line in text.components(separatedBy: "\n") {
            if !line.hasPrefix(" ") && !line.isEmpty { inGithub = line.hasPrefix("github.com:") }
            if inGithub, line.hasPrefix("    user:") {
                let u = line.dropFirst("    user:".count).trimmingCharacters(in: .whitespaces)
                return u.isEmpty ? nil : u
            }
        }
        return nil
    }

    // MARK: Pull requests

    /// Open PRs you authored, and open PRs where you are a requested reviewer and that are not approved yet.
    /// Calls back with nil when gh is missing, not logged in, or the request fails.
    func pullRequests(env: [String: String], completion: @escaping @Sendable (PRSnapshot?) -> Void) {
        queue.async {
            completion(self.fetchPullRequests(env))
        }
    }

    private static let prQuery = """
    query {
      mine: search(query: "is:open is:pr author:@me archived:false sort:updated-desc", type: ISSUE, first: 50) { ...prs }
      review: search(query: "is:open is:pr user-review-requested:@me archived:false sort:updated-desc", type: ISSUE, first: 50) { ...prs }
    }
    fragment prs on SearchResultItemConnection {
      nodes { ... on PullRequest { number title url isDraft reviewDecision repository { nameWithOwner } } }
    }
    """

    private func fetchPullRequests(_ env: [String: String]) -> PRSnapshot? {
        var env = env
        // The app may be launched without a shell PATH; look in the usual places too.
        env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        guard let gh = which("gh", env),
              let res = run(gh, ["api", "graphql", "-f", "query=\(Self.prQuery)"], env: env, timeout: 20),
              res.status == 0,
              let json = (try? JSONSerialization.jsonObject(with: Data(res.out.utf8))) as? [String: Any],
              let data = json["data"] as? [String: Any] else { return nil }
        func list(_ key: String) -> [PullRequest] {
            let nodes = ((data[key] as? [String: Any])?["nodes"] as? [[String: Any]]) ?? []
            return nodes.compactMap { n in
                guard let number = n["number"] as? Int, let title = n["title"] as? String, let url = n["url"] as? String,
                      let repo = (n["repository"] as? [String: Any])?["nameWithOwner"] as? String else { return nil }
                return PullRequest(number: number, title: title, url: url, repo: repo,
                                   isDraft: n["isDraft"] as? Bool ?? false,
                                   approved: (n["reviewDecision"] as? String) == "APPROVED")
            }
        }
        return PRSnapshot(mine: list("mine"), toReview: list("review").filter { !$0.approved })
    }

    // MARK: AWS SSO

    struct AwsProfile { var name: String; var startURL: String? }

    private func aws(_ env: [String: String]) -> StatusItem {
        let configPath = nonEmpty(env["AWS_CONFIG_FILE"]) ?? (NSHomeDirectory() + "/.aws/config")
        let profiles = Self.awsSSOProfiles(configPath: configPath)
        let tokens = Self.awsValidSSOTokens()   // startURL -> expiry
        func valid(_ p: AwsProfile) -> Date? { p.startURL.flatMap { tokens[Self.normalizeURL($0)] } }

        let active = profiles.filter { valid($0) != nil }
        let selected = nonEmpty(env["AWS_PROFILE"]) ?? nonEmpty(env["AWS_DEFAULT_PROFILE"])
        let fmt = DateFormatter(); fmt.dateFormat = "HH:mm"

        if let selected {
            if let p = profiles.first(where: { $0.name == selected }) {
                if let exp = valid(p) {
                    return StatusItem(label: "aws \(selected)", detail: "AWS_PROFILE=\(selected) · SSO session valid until \(fmt.string(from: exp))", level: .ok)
                }
                return StatusItem(label: "aws \(selected) (expired)", detail: "AWS_PROFILE=\(selected) · SSO session expired — run: aws sso login --profile \(selected)", level: .warn)
            }
            return StatusItem(label: "aws \(selected)", detail: "AWS_PROFILE=\(selected) (not an SSO profile)", level: env["AWS_ACCESS_KEY_ID"] == "set" ? .ok : .warn)
        }
        if env["AWS_ACCESS_KEY_ID"] == "set" {
            return StatusItem(label: "aws keys (env)", detail: "AWS_ACCESS_KEY_ID is set in this shell", level: .ok)
        }
        if active.isEmpty {
            let names = profiles.map(\.name).joined(separator: ", ")
            return StatusItem(label: "aws –", detail: profiles.isEmpty ? "No SSO profiles in \(configPath)" : "No active SSO login. Profiles: \(names)", level: .off)
        }
        let names = active.map(\.name)
        let label = names.count <= 2 ? "aws " + names.joined(separator: ", ") : "aws \(names[0]) +\(names.count - 1)"
        let lines = active.map { "\($0.name) — valid until \(fmt.string(from: valid($0)!))" }
        return StatusItem(label: label, detail: "Active SSO profiles:\n" + lines.joined(separator: "\n"), level: .ok)
    }

    /// Profiles that use SSO, with their start URL (directly or via an [sso-session]).
    static func awsSSOProfiles(configPath: String) -> [AwsProfile] {
        guard let text = try? String(contentsOfFile: configPath, encoding: .utf8) else { return [] }
        var sections: [(String, [String: String])] = []
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") || line.hasPrefix(";") || line.isEmpty { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                sections.append((String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces), [:]))
            } else if let eq = line.firstIndex(of: "="), !sections.isEmpty {
                let k = line[..<eq].trimmingCharacters(in: .whitespaces)
                let v = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                sections[sections.count - 1].1[k] = v
            }
        }
        var sessions: [String: String] = [:]
        for (name, kv) in sections where name.hasPrefix("sso-session ") {
            sessions[String(name.dropFirst("sso-session ".count))] = kv["sso_start_url"]
        }
        var out: [AwsProfile] = []
        for (name, kv) in sections {
            let profile: String
            if name == "default" { profile = "default" }
            else if name.hasPrefix("profile ") { profile = String(name.dropFirst("profile ".count)) }
            else { continue }
            if let s = kv["sso_session"] { out.append(AwsProfile(name: profile, startURL: sessions[s])) }
            else if let u = kv["sso_start_url"] { out.append(AwsProfile(name: profile, startURL: u)) }
        }
        return out
    }

    /// Unexpired SSO access tokens in ~/.aws/sso/cache, keyed by normalized start URL.
    static func awsValidSSOTokens() -> [String: Date] {
        let dir = NSHomeDirectory() + "/.aws/sso/cache"
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [:] }
        let iso = ISO8601DateFormatter()
        let isoFrac = ISO8601DateFormatter(); isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [String: Date] = [:]
        for f in files where f.hasSuffix(".json") {
            guard let data = FileManager.default.contents(atPath: dir + "/" + f),
                  let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  j["accessToken"] != nil,
                  let url = j["startUrl"] as? String,
                  let expS = j["expiresAt"] as? String,
                  let exp = iso.date(from: expS) ?? isoFrac.date(from: expS.replacingOccurrences(of: "UTC", with: "Z")),
                  exp > Date() else { continue }
            let k = normalizeURL(url)
            out[k] = max(out[k] ?? exp, exp)
        }
        return out
    }

    static func normalizeURL(_ u: String) -> String {
        var s = u.lowercased()
        while s.hasSuffix("/") || s.hasSuffix("#") { s.removeLast() }
        return s
    }

    // MARK: helpers

    private func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }

    private func which(_ cmd: String, _ env: [String: String]) -> String? {
        let path = env["PATH"] ?? "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"
        for dir in path.split(separator: ":") {
            let p = "\(dir)/\(cmd)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    private func run(_ exe: String, _ args: [String], env: [String: String], timeout: TimeInterval = 8) -> (status: Int32, out: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var e = ProcessInfo.processInfo.environment
        for k in ["PATH", "GH_CONFIG_DIR", "AWS_CONFIG_FILE"] { if let v = env[k], !v.isEmpty { e[k] = v } }
        e["NO_COLOR"] = "1"
        e["GH_PROMPT_DISABLED"] = "1"
        p.environment = e
        if let pwd = env["PWD"], FileManager.default.fileExists(atPath: pwd) {
            p.currentDirectoryURL = URL(fileURLWithPath: pwd)
        }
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
