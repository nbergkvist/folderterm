import Foundation

struct TabModel: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Name set by the user. When nil the tab shows the terminal title or cwd.
    var customTitle: String?
    /// Last known working directory of the shell.
    var cwd: String
}

struct FolderModel: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Directory new tabs in this folder start in.
    var path: String
    var tabs: [TabModel] = []
    var selectedTabID: UUID?
    /// Tab the play button runs the dev server in.
    var devTabID: UUID?
}

struct AppState: Codable {
    var folders: [FolderModel] = []
    var selectedFolderID: UUID?
    var fontSize: Double = Double(Theme.defaultFontSize)
    /// Preferences. Optional so older state.json files still load.
    var settings: Settings?
    /// Replaced by settings.notifyReviewRequests; read once to carry the old choice over.
    var notifyReviewRequests: Bool?
    /// Review requests already seen, so only new ones notify. nil until the first successful fetch.
    var seenReviewPRs: [String]?
}

/// Reads and writes state.json and per-tab scrollback in Application Support.
enum Store {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("FolderTerm", isDirectory: true)
        try? FileManager.default.createDirectory(at: d.appendingPathComponent("scrollback"), withIntermediateDirectories: true)
        return d
    }()
    static var stateURL: URL { dir.appendingPathComponent("state.json") }

    static func scrollbackURL(_ id: UUID) -> URL {
        dir.appendingPathComponent("scrollback").appendingPathComponent("\(id.uuidString).txt")
    }

    static func load() -> AppState {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(AppState.self, from: data) else {
            return AppState()
        }
        return state
    }

    static func save(_ state: AppState) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }

    static func saveScrollback(_ id: UUID, _ text: String) {
        try? text.data(using: .utf8)?.write(to: scrollbackURL(id), options: .atomic)
    }

    static func loadScrollback(_ id: UUID) -> String? {
        try? String(contentsOf: scrollbackURL(id), encoding: .utf8)
    }

    static func deleteScrollback(_ id: UUID) {
        try? FileManager.default.removeItem(at: scrollbackURL(id))
    }

    /// Removes scrollback files for tabs that no longer exist.
    static func pruneScrollback(keep ids: Set<UUID>) {
        let d = dir.appendingPathComponent("scrollback")
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: d.path) else { return }
        for f in files {
            let name = (f as NSString).deletingPathExtension
            if let id = UUID(uuidString: name), !ids.contains(id) {
                try? FileManager.default.removeItem(at: d.appendingPathComponent(f))
            }
        }
    }
}
