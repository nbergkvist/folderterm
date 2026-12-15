import AppKit

/// Rounded, bordered pill used for folders, tabs, "New…" and "+".
final class PillView: NSView {
    let label = NSTextField(labelWithString: "")
    private var closeButton: NSButton?
    private var trackingArea: NSTrackingArea?
    private var hovering = false { didSet { needsDisplay = true; updateClose() } }

    var isSelected = false { didSet { needsDisplay = true; updateClose() } }
    var dashed = false
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onClose: (() -> Void)? { didSet { setupClose() } }
    var closeToolTip: String? { didSet { closeButton?.toolTip = closeToolTip } }
    /// Short labeled status ("▶ :5173", "✻ waiting") at the right of the pill.
    struct Badge: Equatable {
        var text: String
        var color: NSColor
        var bold = false
    }
    var badges: [Badge] = [] { didSet { if badges != oldValue { rebuildBadges() } } }
    /// Dim second line (git state or path). Pills with a subtitle are two lines tall.
    var subtitle: String? { didSet { subLabel.stringValue = subtitle ?? ""; subLabel.isHidden = subtitle == nil; needsLayout = true } }
    private let subLabel = NSTextField(labelWithString: "")
    private var badgeLabels: [NSTextField] = []
    static let twoLineHeight: CGFloat = 46
    var contextMenu: (() -> NSMenu?)?
    var onMiddleClick: (() -> Void)?

    init(title: String, centered: Bool = false) {
        super.init(frame: .zero)
        wantsLayer = true
        label.stringValue = title
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = Theme.dimText
        label.lineBreakMode = .byTruncatingMiddle
        label.alignment = centered ? .center : .left
        label.cell?.truncatesLastVisibleLine = true
        addSubview(label)
        subLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        subLabel.textColor = Theme.dimText.withAlphaComponent(0.75)
        subLabel.lineBreakMode = .byTruncatingMiddle   // keep the ±/↑ counts at the end visible
        subLabel.isHidden = true
        addSubview(subLabel)
    }

    private func rebuildBadges() {
        badgeLabels.forEach { $0.removeFromSuperview() }
        badgeLabels = badges.map { b in
            let l = NSTextField(labelWithString: b.text)
            l.font = NSFont.systemFont(ofSize: 11, weight: b.bold ? .bold : .medium)
            l.textColor = b.color
            addSubview(l)
            return l
        }
        needsLayout = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func setupClose() {
        guard onClose != nil, closeButton == nil else { return }
        let b = NSButton(title: "", target: self, action: #selector(closeTapped))
        b.isBordered = false
        b.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        b.contentTintColor = Theme.dimText
        b.isHidden = true
        b.toolTip = closeToolTip
        addSubview(b)
        closeButton = b
        updateClose()
        needsLayout = true
    }

    private func updateClose() {
        closeButton?.isHidden = !(hovering || isSelected)
        label.textColor = isSelected ? Theme.foreground : (hovering ? Theme.foreground.withAlphaComponent(0.85) : Theme.dimText)
    }

    @objc private func closeTapped() { onClose?() }

    override func layout() {
        super.layout()
        let inset: CGFloat = 12
        let closeW: CGFloat = closeButton == nil ? 0 : 18
        let h = label.intrinsicContentSize.height
        let twoLines = subtitle != nil
        // Badges sit at the right: on the second line of a two-line pill, else next to the title.
        let badgeY: CGFloat
        let lineY: CGFloat
        if twoLines {
            lineY = 7
            badgeY = lineY + h + 2
        } else {
            lineY = (bounds.height - h) / 2
            badgeY = lineY
        }
        var right = bounds.width - inset - (twoLines ? 0 : closeW)
        for l in badgeLabels.reversed() {
            let s = l.intrinsicContentSize
            right -= s.width
            l.frame = NSRect(x: right, y: badgeY + (h - s.height) / 2 - (twoLines ? 1 : 0), width: s.width, height: s.height)
            right -= 8
        }
        if twoLines {
            label.frame = NSRect(x: inset, y: lineY, width: max(0, bounds.width - inset * 2 - closeW), height: h)
            let sh = subLabel.intrinsicContentSize.height
            subLabel.frame = NSRect(x: inset, y: badgeY + (h - sh) / 2 - 1, width: max(0, right - inset), height: sh)
        } else {
            label.frame = NSRect(x: inset, y: lineY, width: max(0, right - inset), height: h)
        }
        let closeY = twoLines ? lineY + (h - 16) / 2 : (bounds.height - 16) / 2
        closeButton?.frame = NSRect(x: bounds.width - 8 - 16, y: closeY, width: 16, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7)
        path.lineWidth = 1.5
        if isSelected {
            Theme.itemSelected.setFill()
            path.fill()
            Theme.accent.withAlphaComponent(0.8).setStroke()
        } else {
            (hovering ? Theme.itemSelected.withAlphaComponent(0.5) : NSColor.clear).setFill()
            path.fill()
            Theme.itemBorder.setStroke()
        }
        if dashed { path.setLineDash([4, 3], count: 2, phase: 0) }
        path.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let d = onDoubleClick { d() } else { onClick?() }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { onMiddleClick?() }
    }

    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Simple flipped container with a background colour.
class FlippedView: NSView {
    var backgroundColor: NSColor? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        if let c = backgroundColor { c.setFill(); dirtyRect.fill() }
    }
}

/// Left column: one pill per folder, then "New…".
final class SidebarView: FlippedView {
    private let scroll = NSScrollView()
    private let content = FlippedView()
    private var pills: [PillView] = []
    var topInset: CGFloat = 38   // room for the traffic lights

    override init(frame: NSRect) {
        super.init(frame: frame)
        backgroundColor = Theme.sidebarBackground
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = content
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setPills(_ new: [PillView]) {
        pills.forEach { $0.removeFromSuperview() }
        pills = new
        pills.forEach { content.addSubview($0) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        scroll.frame = NSRect(x: 0, y: topInset, width: bounds.width, height: bounds.height - topInset)
        let w = scroll.contentSize.width
        var y: CGFloat = 4
        for p in pills {
            let h: CGFloat = p.subtitle == nil ? 34 : PillView.twoLineHeight
            p.frame = NSRect(x: 12, y: y, width: w - 24, height: h)
            y += h + 8
        }
        content.frame = NSRect(x: 0, y: 0, width: w, height: max(y, scroll.contentSize.height))
    }
}

/// Top strip: tabs share the width (capped), then "+".
final class TabBarView: FlippedView {
    private var pills: [PillView] = []
    private(set) var addPill: PillView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        backgroundColor = Theme.chromeBackground
    }
    required init?(coder: NSCoder) { fatalError() }

    func setPills(_ tabs: [PillView], add: PillView) {
        pills.forEach { $0.removeFromSuperview() }
        addPill?.removeFromSuperview()
        pills = tabs
        addPill = add
        tabs.forEach { addSubview($0) }
        addSubview(add)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 10, gap: CGFloat = 6, h: CGFloat = 30, addW: CGFloat = 36
        let y = (bounds.height - h) / 2
        let avail = bounds.width - pad * 2 - addW - gap
        let n = CGFloat(max(pills.count, 1))
        let w = max(60, min(200, (avail - gap * (n - 1)) / n))
        var x = pad
        for p in pills {
            p.frame = NSRect(x: x, y: y, width: w, height: h)
            x += w + gap
        }
        addPill?.frame = NSRect(x: x, y: y, width: addW, height: h)
    }

    // Double-click on empty bar space = new tab (like iTerm2).
    var onEmptyDoubleClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onEmptyDoubleClick?() } else { super.mouseDown(with: event) }
    }
}

/// Holds all terminal views of the current folder; only the active one is visible.
final class TerminalContainer: FlippedView {
    var emptyLabel = NSTextField(labelWithString: "No tabs open — press ⌘T or + to open one")

    override init(frame: NSRect) {
        super.init(frame: frame)
        backgroundColor = Theme.background
        emptyLabel.textColor = Theme.dimText
        emptyLabel.alignment = .center
        addSubview(emptyLabel)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let inner = bounds.insetBy(dx: 8, dy: 6)
        for v in subviews where v !== emptyLabel { v.frame = inner }
        let h = emptyLabel.intrinsicContentSize.height
        emptyLabel.frame = NSRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
    }
}

enum Prompt {
    /// Small modal text-input sheet. Returns nil on cancel.
    @MainActor
    static func text(_ title: String, message: String = "", initial: String, window: NSWindow?, done: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let handler: (NSApplication.ModalResponse) -> Void = { resp in
            done(resp == .alertFirstButtonReturn ? field.stringValue : nil)
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handler) }
        else { handler(alert.runModal()) }
    }
}

/// Top strip: node / gh / aws for the active shell on the left, running simulators/emulators on the right.
final class StatusBarView: FlippedView {
    struct DeviceItem {
        var label: String
        var detail: String
        var menu: () -> NSMenu
        /// Shown after the count, e.g. " · ✗1" for failing checks.
        var suffix = ""
    }

    enum DevButton: Equatable {
        case start(command: String)
        case running(command: String)
    }

    private var devLabel: NSTextField?
    private var devState: DevButton?
    private var portLabel: NSTextField?
    private var ports: [Int] = []
    /// Click on node (0), gh (1) or aws (2); the label is passed to anchor a menu.
    var onShellItemClick: ((Int, NSView) -> Void)?
    var onDevToggle: (() -> Void)?
    private var shellLabels: [NSTextField] = []
    private var deviceLabels: [(NSTextField, DeviceItem)] = []
    private var prLabels: [(NSTextField, DeviceItem)] = []
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        backgroundColor = Theme.chromeBackground
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ snap: StatusSnapshot?) {
        shellLabels.forEach { $0.removeFromSuperview() }
        shellLabels = []
        if let snap {
            for (icon, item) in [("⬢", snap.node), ("●", snap.gh), ("☁", snap.aws)] {
                let color: NSColor
                switch item.level {
                case .ok: color = Theme.ns(0x5af78e)
                case .warn: color = Theme.ns(0xf3f99d)
                case .off: color = Theme.dimText.withAlphaComponent(0.6)
                }
                let l = Self.makeLabel(icon: icon, iconColor: color, iconSize: icon == "●" ? 8 : 11, text: item.label,
                                       textColor: item.level == .off ? Theme.dimText.withAlphaComponent(0.7) : Theme.foreground)
                l.toolTip = item.detail + "\n(click to refresh)"
                addSubview(l)
                shellLabels.append(l)
            }
        }
        needsLayout = true
    }

    func showDevButton(_ state: DevButton?) {
        guard state != devState else { return }
        devState = state
        devLabel?.removeFromSuperview()
        devLabel = nil
        guard let state else { needsLayout = true; return }
        let l: NSTextField
        switch state {
        case .start(let cmd):
            l = Self.makeLabel(icon: "▶", iconColor: Theme.ns(0x5af78e), iconSize: 11, text: cmd, textColor: Theme.dimText)
            l.toolTip = "Start \(cmd) in a “dev” tab (⌥⌘R)"
        case .running(let cmd):
            l = Self.makeLabel(icon: "■", iconColor: Theme.ns(0xff5c57), iconSize: 11, text: cmd, textColor: Theme.foreground)
            l.toolTip = "\(cmd) is running — click to stop (⌥⌘R)"
        }
        addSubview(l)
        devLabel = l
        needsLayout = true
    }

    /// Ports the running dev server listens on, shown as a link next to the stop button.
    func showDevPorts(_ new: [Int]) {
        guard new != ports else { return }
        ports = new
        portLabel?.removeFromSuperview()
        portLabel = nil
        if let first = new.first {
            let text = new.map { ":\($0)" }.joined(separator: " ")
            let l = Self.makeLabel(icon: "↗", iconColor: Theme.accent, iconSize: 11, text: text, textColor: Theme.accent)
            l.toolTip = "Open http://localhost:\(first) in your browser"
            addSubview(l)
            portLabel = l
        }
        needsLayout = true
    }

    func showDevices(_ items: [DeviceItem]) {
        deviceLabels.forEach { $0.0.removeFromSuperview() }
        deviceLabels = items.map { item in
            let l = Self.makeLabel(icon: "▶︎", iconColor: Theme.ns(0xf3f99d), iconSize: 9, text: item.label, textColor: Theme.foreground)
            l.toolTip = item.detail + "\n(click for options)"
            addSubview(l)
            return (l, item)
        }
        needsLayout = true
    }

    /// PR counters ("My PRs 3", "To review 1"); each opens a menu of PRs when clicked.
    func showPRs(_ items: [(item: DeviceItem, count: Int, highlight: Bool)]) {
        prLabels.forEach { $0.0.removeFromSuperview() }
        prLabels = items.map { entry in
            let active = entry.count > 0
            let iconColor = !active ? Theme.dimText.withAlphaComponent(0.6) : (entry.highlight ? Theme.ns(0xf3f99d) : Theme.accent)
            let l = Self.makeLabel(icon: "⇅", iconColor: iconColor, iconSize: 11, text: "\(entry.item.label) \(entry.count)\(entry.item.suffix)",
                                   textColor: active ? Theme.foreground : Theme.dimText.withAlphaComponent(0.7))
            l.toolTip = entry.item.detail + "\n(click for the list)"
            addSubview(l)
            return (l, entry.item)
        }
        needsLayout = true
    }

    private static func makeLabel(icon: String, iconColor: NSColor, iconSize: CGFloat, text: String, textColor: NSColor) -> NSTextField {
        let s = NSMutableAttributedString()
        s.append(NSAttributedString(string: icon + " ", attributes: [.foregroundColor: iconColor, .font: NSFont.systemFont(ofSize: iconSize)]))
        s.append(NSAttributedString(string: text, attributes: [
            .foregroundColor: textColor,
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
        ]))
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        s.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: s.length))
        let l = NSTextField(labelWithAttributedString: s)
        l.lineBreakMode = .byTruncatingTail
        l.usesSingleLineMode = true
        l.maximumNumberOfLines = 1
        l.cell?.wraps = false
        l.cell?.isScrollable = false
        return l
    }

    override func layout() {
        super.layout()
        func place(_ l: NSTextField, x: CGFloat, maxW: CGFloat) -> CGFloat {
            let w = min(ceil(l.attributedStringValue.size().width) + 6, max(40, maxW))
            let h = ceil(l.intrinsicContentSize.height)
            l.frame = NSRect(x: x, y: (bounds.height - h) / 2, width: w, height: h)
            return w
        }
        // Devices from the right edge.
        var right = bounds.width - 14
        for (l, _) in deviceLabels.reversed() {
            let w = ceil(l.attributedStringValue.size().width) + 6
            right -= w
            _ = place(l, x: right, maxW: w)
            right -= 18
        }
        // PR counters to the left of the devices.
        for (l, _) in prLabels.reversed() {
            let w = ceil(l.attributedStringValue.size().width) + 6
            right -= w
            _ = place(l, x: right, maxW: w)
            right -= 18
        }
        var x: CGFloat = 14
        if let d = devLabel {
            x += place(d, x: x, maxW: 220) + 14
            if let p = portLabel { x += place(p, x: x - 6, maxW: 140) + 8 }
            devSeparatorX = x - 7
            x += 8
        } else {
            devSeparatorX = nil
        }
        for l in shellLabels {
            x += place(l, x: x, maxW: right - x - 10) + 22
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Theme.itemBorder.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        if let x = devSeparatorX {
            NSRect(x: x, y: 6, width: 1, height: bounds.height - 12).fill()
        }
    }
    private var devSeparatorX: CGFloat? { didSet { if oldValue != devSeparatorX { needsDisplay = true } } }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let d = devLabel, d.frame.insetBy(dx: -8, dy: -6).contains(p) {
            onDevToggle?()
            return
        }
        if let l = portLabel, l.frame.insetBy(dx: -6, dy: -6).contains(p), let port = ports.first {
            if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
            return
        }
        if let i = shellLabels.firstIndex(where: { $0.frame.insetBy(dx: -6, dy: -6).contains(p) }), let handler = onShellItemClick {
            handler(i, shellLabels[i])
            return
        }
        if let (l, item) = (prLabels + deviceLabels).first(where: { $0.0.frame.insetBy(dx: -6, dy: -6).contains(p) }) {
            item.menu().popUp(positioning: nil, at: NSPoint(x: l.frame.minX, y: l.frame.maxY + 4), in: self)
            return
        }
        onClick?()
    }
}
