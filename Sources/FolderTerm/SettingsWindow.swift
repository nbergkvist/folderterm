import AppKit

/// Settings window (⌘,). Every change is applied and saved right away.
@MainActor
final class SettingsWindowController: NSWindowController, NSTextFieldDelegate {
    private let get: () -> Settings
    private let set: (Settings) -> Void

    private let reviews = NSButton(checkboxWithTitle: "New review requests", target: nil, action: nil)
    private let myPRs = NSButton(checkboxWithTitle: "My pull requests: CI fails or passes, approved, changes requested", target: nil, action: nil)
    private let claude = NSButton(checkboxWithTitle: "Claude Code is waiting for you", target: nil, action: nil)
    private let longCmd = NSButton(checkboxWithTitle: "A command finishes after running longer than", target: nil, action: nil)
    private let seconds = NSTextField()
    private let aws = NSButton(checkboxWithTitle: "An AWS SSO session is about to expire", target: nil, action: nil)
    private let poll = NSPopUpButton()
    private let editor = NSTextField()
    private static let pollChoices = [1, 2, 5, 10]

    init(get: @escaping () -> Settings, set: @escaping (Settings) -> Void) {
        self.get = get
        self.set = set
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "FolderTerm Settings"
        w.isReleasedWhenClosed = false
        super.init(window: w)
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func header(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        return l
    }

    private func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        l.textColor = .secondaryLabelColor
        return l
    }

    private func build() {
        for b in [reviews, myPRs, claude, longCmd, aws] { b.target = self; b.action = #selector(changed) }
        seconds.delegate = self
        seconds.alignment = .right
        seconds.widthAnchor.constraint(equalToConstant: 48).isActive = true
        let longRow = NSStackView(views: [longCmd, seconds, NSTextField(labelWithString: "seconds")])
        longRow.spacing = 6

        poll.addItems(withTitles: Self.pollChoices.map { $0 == 1 ? "1 minute" : "\($0) minutes" })
        poll.target = self; poll.action = #selector(changed)
        let pollRow = NSStackView(views: [NSTextField(labelWithString: "Check GitHub every"), poll])
        pollRow.spacing = 6

        editor.delegate = self
        editor.placeholderString = "code -g {file}:{line}:{col}"
        editor.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let editorRow = NSStackView(views: [NSTextField(labelWithString: "Open files with"), editor])
        editorRow.spacing = 6

        let stack = NSStackView(views: [
            header("Notify me when"),
            reviews, myPRs, claude, longRow, aws,
            header("Pull requests"),
            pollRow,
            header("File links (⌘-click a path in the terminal)"),
            editorRow,
            note("Leave empty to use VS Code when its `code` command is installed, otherwise the file's default app. {file}, {line} and {col} are filled in."),
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(18, after: aws)
        stack.setCustomSpacing(18, after: pollRow)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = window!.contentView!
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
        ])
        load()
    }

    /// Fills the controls from the saved settings (also after a menu toggled one).
    func load() {
        let s = get()
        reviews.state = s.notifyReviewRequests ? .on : .off
        myPRs.state = s.notifyMyPRs ? .on : .off
        claude.state = s.notifyClaude ? .on : .off
        longCmd.state = s.notifyLongCommands ? .on : .off
        seconds.stringValue = "\(s.longCommandSeconds)"
        seconds.isEnabled = s.notifyLongCommands
        aws.state = s.notifyAwsExpiry ? .on : .off
        poll.selectItem(at: Self.pollChoices.firstIndex(of: s.prPollMinutes) ?? 1)
        editor.stringValue = s.editorCommand
    }

    @objc private func changed() {
        var s = get()
        s.notifyReviewRequests = reviews.state == .on
        s.notifyMyPRs = myPRs.state == .on
        s.notifyClaude = claude.state == .on
        s.notifyLongCommands = longCmd.state == .on
        if let n = Int(seconds.stringValue.trimmingCharacters(in: .whitespaces)), n >= 1 { s.longCommandSeconds = n }
        s.notifyAwsExpiry = aws.state == .on
        s.prPollMinutes = Self.pollChoices[max(0, poll.indexOfSelectedItem)]
        s.editorCommand = editor.stringValue.trimmingCharacters(in: .whitespaces)
        seconds.isEnabled = s.notifyLongCommands
        set(s)
    }

    func controlTextDidChange(_ obj: Notification) { changed() }
}
