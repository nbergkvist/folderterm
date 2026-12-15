import Foundation

/// What the play button would run for a directory, based on its package.json and lockfile.
struct DevScript: Equatable {
    var script: String          // "dev" or "start"
    var command: String         // e.g. "pnpm dev", "npm run dev"
    var directory: String

    /// Searches `start` and its parent directories (stopping at home), then `fallback`,
    /// for the nearest package.json with a "dev" or "start" script.
    static func find(from start: String?, fallback: String) -> DevScript? {
        let home = NSHomeDirectory()
        var candidates: [String] = []
        if var dir = start.map({ ($0 as NSString).standardizingPath }) {
            while dir.hasPrefix(home + "/") {
                candidates.append(dir)
                dir = (dir as NSString).deletingLastPathComponent
            }
        }
        candidates.append(fallback)
        for dir in candidates { if let s = detect(in: dir) { return s } }
        return nil
    }

    /// Returns nil when there's no package.json with a "dev" or "start" script.
    static func detect(in dir: String) -> DevScript? {
        let pkg = (dir as NSString).appendingPathComponent("package.json")
        guard let data = FileManager.default.contents(atPath: pkg),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let scripts = json["scripts"] as? [String: Any] else { return nil }
        guard let script = ["dev", "start"].first(where: { scripts[$0] is String }) else { return nil }

        let has = { (f: String) in FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(f)) }
        let pm = (json["packageManager"] as? String)?.split(separator: "@").first.map(String.init)
        let manager: String
        if let pm, ["pnpm", "yarn", "bun", "npm"].contains(pm) { manager = pm }
        else if has("pnpm-lock.yaml") { manager = "pnpm" }
        else if has("yarn.lock") { manager = "yarn" }
        else if has("bun.lockb") || has("bun.lock") { manager = "bun" }
        else { manager = "npm" }

        let command: String
        switch manager {
        case "pnpm", "yarn": command = "\(manager) \(script)"
        case "bun": command = "bun run \(script)"
        default: command = script == "start" ? "npm start" : "npm run \(script)"
        }
        return DevScript(script: script, command: command, directory: dir)
    }
}
