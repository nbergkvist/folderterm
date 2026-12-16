import Foundation

/// User preferences, saved in state.json. Every field has a default, so older files still load.
struct Settings: Codable, Equatable {
    var notifyReviewRequests = true
    /// Include PRs where a team you belong to is the requested reviewer, not just you.
    var includeTeamReviews = true
    var notifyMyPRs = true
    var notifyClaude = true
    var notifyLongCommands = true
    var longCommandSeconds = 30
    var notifyAwsExpiry = true
    var prPollMinutes = 2
    /// Command that opens a file. {file}, {line} and {col} are filled in. Empty = VS Code if installed, else the default app.
    var editorCommand = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        notifyReviewRequests = try c.decodeIfPresent(Bool.self, forKey: .notifyReviewRequests) ?? d.notifyReviewRequests
        includeTeamReviews = try c.decodeIfPresent(Bool.self, forKey: .includeTeamReviews) ?? d.includeTeamReviews
        notifyMyPRs = try c.decodeIfPresent(Bool.self, forKey: .notifyMyPRs) ?? d.notifyMyPRs
        notifyClaude = try c.decodeIfPresent(Bool.self, forKey: .notifyClaude) ?? d.notifyClaude
        notifyLongCommands = try c.decodeIfPresent(Bool.self, forKey: .notifyLongCommands) ?? d.notifyLongCommands
        longCommandSeconds = try c.decodeIfPresent(Int.self, forKey: .longCommandSeconds) ?? d.longCommandSeconds
        notifyAwsExpiry = try c.decodeIfPresent(Bool.self, forKey: .notifyAwsExpiry) ?? d.notifyAwsExpiry
        prPollMinutes = try c.decodeIfPresent(Int.self, forKey: .prPollMinutes) ?? d.prPollMinutes
        editorCommand = try c.decodeIfPresent(String.self, forKey: .editorCommand) ?? d.editorCommand
    }
}

extension Settings {
    /// True when any notification is on (so macOS permission is worth asking for).
    var wantsNotifications: Bool {
        notifyReviewRequests || notifyMyPRs || notifyClaude || notifyLongCommands || notifyAwsExpiry
    }
}
