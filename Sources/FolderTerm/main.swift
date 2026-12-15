import AppKit

// `FolderTerm --probe` prints what the status bar would show for the current environment.
if CommandLine.arguments.contains("--probe") {
    let done = DispatchSemaphore(value: 0)
    var env = ProcessInfo.processInfo.environment
    env["PWD"] = FileManager.default.currentDirectoryPath
    for k in ["GH_TOKEN", "GITHUB_TOKEN", "AWS_ACCESS_KEY_ID"] where env[k] != nil { env[k] = "set" }
    StatusProbe().probe(env: env) { s in
        for (n, i) in [("node", s.node), ("gh", s.gh), ("aws", s.aws)] {
            print("\(n): [\(i.level)] \(i.label) — \(i.detail.replacingOccurrences(of: "\n", with: " | "))")
        }
        done.signal()
    }
    done.wait()
    exit(0)
}

// `FolderTerm --dev-script <dir>...` prints what the play button would run.
if let i = CommandLine.arguments.firstIndex(of: "--dev-script") {
    for dir in CommandLine.arguments.dropFirst(i + 1) {
        print("\(dir): \(DevScript.find(from: dir, fallback: NSHomeDirectory()).map { "\($0.command) (in \($0.directory))" } ?? "(no dev/start script)")")
    }
    exit(0)
}

// `FolderTerm --devices [--close-all]` prints running simulators/emulators (and optionally closes them).
if CommandLine.arguments.contains("--devices") {
    if CommandLine.arguments.contains("--close-all") {
        DeviceProbe.shutdownAllSimulators()
        DeviceProbe.killAllEmulators()
    }
    let d = DeviceProbe.scan()
    print("Simulator.app open: \(d.simulatorAppOpen)")
    for s in d.ios { print("iOS: \(s.name) — \(s.runtime) — \(s.udid)") }
    for e in d.android { print("Android: \(e.avd) (pid \(e.pid))") }
    if d.isEmpty { print("nothing running") }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
