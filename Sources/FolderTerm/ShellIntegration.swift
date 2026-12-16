import Foundation

/// zsh and fish integration: a prompt hook reports a few environment variables to the app with a
/// private OSC (7777). Nothing in the user's dotfiles is modified.
/// zsh: our ZDOTDIR startup files source the user's own ones unchanged, then add a precmd hook.
/// fish: our dir goes first in XDG_DATA_DIRS, so fish runs our vendor_conf.d script before config.fish.
enum ShellIntegration {
    static let oscCode = 7777
    static let separator = "|||"

    static var shellDir: URL { Store.dir.appendingPathComponent("shell", isDirectory: true) }
    static var zshDir: URL { shellDir.appendingPathComponent("zsh", isDirectory: true) }
    static var fishConfDir: URL { shellDir.appendingPathComponent("fish/vendor_conf.d", isDirectory: true) }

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
                # Runs first in precmd, so $? is still the last command's exit status.
                _foldterm_status() { _ft_status=$? }
                _foldterm_report() {
                  builtin printf '\\e]\(oscCode);%s\\a' "FT_STATUS=${_ft_status}\(separator)\(payload)"
                }
                # Tells the app which command started (for timing, Claude Code and port-conflict checks).
                _foldterm_preexec() {
                  builtin printf '\\e]\(oscCode);\(commandPrefix)%s\\a' "${1//[[:cntrl:]]/ }"
                }
                typeset -ga precmd_functions preexec_functions
                precmd_functions=(_foldterm_status $precmd_functions _foldterm_report)
                preexec_functions+=(_foldterm_preexec)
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
        installFish()
    }

    private static func installFish() {
        try? FileManager.default.createDirectory(at: fishConfDir, withIntermediateDirectories: true)
        // fish joins a quoted "$PATH" with colons, like zsh.
        let fields = reportedVars.map { "\"\($0)=$\($0)\"" }.joined(separator: " ")
        let body = """
            # FolderTerm shell integration (generated)
            # Hand XDG_DATA_DIRS back so programs started from this shell see the user's value.
            if set -q FOLDERTERM_USER_XDG_DATA_DIRS
                set -gx XDG_DATA_DIRS $FOLDERTERM_USER_XDG_DATA_DIRS
            else
                set -e XDG_DATA_DIRS
            end
            set -e FOLDERTERM_USER_XDG_DATA_DIRS

            function __foldterm_report --on-event fish_prompt
                set -l fields \(fields)
                for n in \(presenceVars.joined(separator: " "))
                    if test -n "$$n"
                        set -a fields "$n=set"
                    else
                        set -a fields "$n="
                    end
                end
                printf '\\e]\(oscCode);%s\\a' (string join '\(separator)' -- $fields)
            end
            """
        try? (body + "\n").write(to: fishConfDir.appendingPathComponent("folderterm.fish"), atomically: true, encoding: .utf8)
    }

    /// Extra environment for a shell launch. Only zsh and fish are integrated.
    static func environment(shell: String, base: [String: String]) -> [String: String] {
        switch (shell as NSString).lastPathComponent {
        case "zsh":
            return ["ZDOTDIR": zshDir.path,
                    "FOLDERTERM_USER_ZDOTDIR": base["ZDOTDIR"] ?? NSHomeDirectory()]
        case "fish":
            // Without the system dirs here, fish would stop reading their vendor_conf.d.
            var env = ["XDG_DATA_DIRS": shellDir.path + ":" + (base["XDG_DATA_DIRS"] ?? "/usr/local/share:/usr/share")]
            if let user = base["XDG_DATA_DIRS"] { env["FOLDERTERM_USER_XDG_DATA_DIRS"] = user }
            return env
        default:
            return [:]
        }
    }

    /// Marks the "command started" report; the rest of the payload is the command line as typed.
    static let commandPrefix = "FT_CMD="

    static func parseCommand(_ payload: [UInt8]) -> String? {
        guard let s = String(bytes: payload, encoding: .utf8), s.hasPrefix(commandPrefix) else { return nil }
        return String(s.dropFirst(commandPrefix.count))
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
