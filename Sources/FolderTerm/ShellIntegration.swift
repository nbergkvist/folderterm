import Foundation

/// zsh integration via ZDOTDIR: our startup files source the user's own ones unchanged, then add a
/// precmd hook that reports a few environment variables to the app with a private OSC (7777).
/// Nothing in the user's dotfiles is modified.
enum ShellIntegration {
    static let oscCode = 7777
    static let separator = "|||"

    static var zshDir: URL { Store.dir.appendingPathComponent("shell/zsh", isDirectory: true) }

    /// Variables reported on every prompt. Secrets are reduced to "set"/"" by the hook.
    static let reportedVars = ["PATH", "PWD", "AWS_PROFILE", "AWS_DEFAULT_PROFILE", "AWS_CONFIG_FILE",
                               "GH_CONFIG_DIR"]
    static let presenceVars = ["GH_TOKEN", "GITHUB_TOKEN", "AWS_ACCESS_KEY_ID"]

    static func install() {
        try? FileManager.default.createDirectory(at: zshDir, withIntermediateDirectories: true)

        let source = { (file: String) in
            """
            ZDOTDIR="$FOLDERTERM_USER_ZDOTDIR"
            [[ -r "$ZDOTDIR/\(file)" ]] && builtin source "$ZDOTDIR/\(file)"
            FOLDERTERM_USER_ZDOTDIR="$ZDOTDIR"
            ZDOTDIR="$_ft_zdotdir"
            """
        }

        var fields = reportedVars.map { "\($0)=${\($0)}" }
        fields += presenceVars.map { "\($0)=${\($0):+set}" }
        let payload = fields.joined(separator: separator)

        let files: [String: String] = [
            ".zshenv": """
                # FolderTerm shell integration (generated)
                _ft_zdotdir="$ZDOTDIR"
                FOLDERTERM_USER_ZDOTDIR="${FOLDERTERM_USER_ZDOTDIR:-$HOME}"
                \(source(".zshenv"))
                """,
            ".zprofile": source(".zprofile"),
            ".zshrc": """
                \(source(".zshrc"))
                _foldterm_report() {
                  builtin printf '\\e]\(oscCode);%s\\a' "\(payload)"
                }
                typeset -ga precmd_functions
                precmd_functions+=(_foldterm_report)
                """,
            ".zlogin": """
                \(source(".zlogin"))
                # Hand ZDOTDIR back so nested shells use the user's normal files.
                if [[ "$FOLDERTERM_USER_ZDOTDIR" == "$HOME" ]]; then unset ZDOTDIR; else export ZDOTDIR="$FOLDERTERM_USER_ZDOTDIR"; fi
                unset _ft_zdotdir FOLDERTERM_USER_ZDOTDIR
                """,
        ]
        for (name, body) in files {
            try? (body + "\n").write(to: zshDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
    }

    /// Extra environment for a shell launch. Only zsh is integrated.
    static func environment(shell: String, base: [String: String]) -> [String: String] {
        guard (shell as NSString).lastPathComponent == "zsh" else { return [:] }
        return ["ZDOTDIR": zshDir.path,
                "FOLDERTERM_USER_ZDOTDIR": base["ZDOTDIR"] ?? NSHomeDirectory()]
    }

    static func parse(_ payload: [UInt8]) -> [String: String] {
        guard let s = String(bytes: payload, encoding: .utf8) else { return [:] }
        var env: [String: String] = [:]
        for part in s.components(separatedBy: separator) {
            guard let eq = part.firstIndex(of: "=") else { continue }
            env[String(part[..<eq])] = String(part[part.index(after: eq)...])
        }
        return env
    }
}
