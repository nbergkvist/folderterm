import Foundation
import Darwin

struct IOSSimulator: Equatable { var udid: String; var name: String; var runtime: String }
struct AndroidEmulator: Equatable { var pid: pid_t; var avd: String }

struct RunningDevices: Equatable {
    var ios: [IOSSimulator] = []
    var android: [AndroidEmulator] = []
    var simulatorAppOpen = false
    var isEmpty: Bool { ios.isEmpty && android.isEmpty && !simulatorAppOpen }
}

/// Finds booted iOS simulators and running Android emulators, and shuts them down.
/// Machine-wide (not per shell). All calls block, so run them off the main thread.
enum DeviceProbe {
    static let queue = DispatchQueue(label: "folderterm.devices", qos: .utility)

    static func scan() -> RunningDevices {
        RunningDevices(ios: bootedSimulators(), android: runningEmulators(), simulatorAppOpen: simulatorAppPID() != nil)
    }

    // MARK: iOS

    static func bootedSimulators() -> [IOSSimulator] {
        guard let r = run("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"]), r.status == 0,
              let j = (try? JSONSerialization.jsonObject(with: Data(r.out.utf8))) as? [String: Any],
              let devices = j["devices"] as? [String: [[String: Any]]] else { return [] }
        var out: [IOSSimulator] = []
        for (runtimeID, list) in devices {
            // "com.apple.CoreSimulator.SimRuntime.iOS-26-4" -> "iOS 26.4"
            let rt = runtimeID.components(separatedBy: ".").last.map {
                $0.replacingOccurrences(of: "-", with: " ", options: [], range: $0.range(of: "-"))
                  .replacingOccurrences(of: "-", with: ".")
            } ?? runtimeID
            for d in list where (d["state"] as? String) == "Booted" {
                out.append(IOSSimulator(udid: d["udid"] as? String ?? "", name: d["name"] as? String ?? "Simulator", runtime: rt))
            }
        }
        return out.sorted { $0.name < $1.name }
    }

    static func shutdownSimulator(_ udid: String) {
        _ = run("/usr/bin/xcrun", ["simctl", "shutdown", udid], timeout: 30)
    }

    static func shutdownAllSimulators() {
        _ = run("/usr/bin/xcrun", ["simctl", "shutdown", "all"], timeout: 60)
        _ = run("/usr/bin/osascript", ["-e", "tell application \"Simulator\" to quit"], timeout: 10)
    }

    static func simulatorAppPID() -> pid_t? {
        processes().first { $0.1.hasSuffix("/Simulator.app/Contents/MacOS/Simulator") }?.0
    }

    // MARK: Android

    static func runningEmulators() -> [AndroidEmulator] {
        var out: [AndroidEmulator] = []
        for (pid, args) in processesWithArgs() {
            guard let exe = args.first, (exe as NSString).lastPathComponent.hasPrefix("qemu-system-") else { continue }
            var avd = "emulator"
            if let i = args.firstIndex(of: "-avd"), i + 1 < args.count { avd = args[i + 1] }
            else if let at = args.dropFirst().first(where: { $0.hasPrefix("@") }) { avd = String(at.dropFirst()) }
            out.append(AndroidEmulator(pid: pid, avd: avd))
        }
        return out.sorted { $0.avd < $1.avd }
    }

    static func killEmulator(_ emu: AndroidEmulator) {
        // Ask politely through adb (saves state cleanly), then make sure it's gone.
        if let adb = adbPath() {
            for serial in emulatorSerials(adb) {
                let name = run(adb, ["-s", serial, "emu", "avd", "name"])?.out
                    .components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces)
                if name == emu.avd { _ = run(adb, ["-s", serial, "emu", "kill"]) }
            }
        }
        waitThenTerminate([emu.pid])
    }

    static func killAllEmulators() {
        let emus = runningEmulators()
        if let adb = adbPath() {
            for serial in emulatorSerials(adb) { _ = run(adb, ["-s", serial, "emu", "kill"]) }
        }
        waitThenTerminate(emus.map(\.pid))
    }

    private static func waitThenTerminate(_ pids: [pid_t]) {
        for _ in 0..<20 {   // up to ~5 s for a clean shutdown
            if pids.allSatisfy({ kill($0, 0) != 0 }) { return }
            usleep(250_000)
        }
        for p in pids where kill(p, 0) == 0 { kill(p, SIGTERM) }
    }

    private static func emulatorSerials(_ adb: String) -> [String] {
        guard let r = run(adb, ["devices"]) else { return [] }
        return r.out.components(separatedBy: .newlines).compactMap { line in
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard let s = parts.first, s.hasPrefix("emulator-") else { return nil }
            return String(s)
        }
    }

    private static func adbPath() -> String? {
        let env = ProcessInfo.processInfo.environment
        let candidates = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"], NSHomeDirectory() + "/Library/Android/sdk"]
            .compactMap { $0 }.map { $0 + "/platform-tools/adb" } + ["/opt/homebrew/bin/adb", "/usr/local/bin/adb"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: process helpers

    /// (pid, executable path) for all processes, via `ps`.
    private static func processes() -> [(pid_t, String)] {
        guard let r = run("/bin/ps", ["-axo", "pid=,comm="]) else { return [] }
        return r.out.components(separatedBy: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard let sp = t.firstIndex(of: " "), let pid = pid_t(t[..<sp]) else { return nil }
            return (pid, t[sp...].trimmingCharacters(in: .whitespaces))
        }
    }

    /// Full argv for qemu candidates only (reads KERN_PROCARGS2 for processes whose name matches).
    private static func processesWithArgs() -> [(pid_t, [String])] {
        processes().filter { ($0.1 as NSString).lastPathComponent.hasPrefix("qemu-system-") }
            .compactMap { pid, _ in argv(pid).map { (pid, $0) } }
    }

    private static func argv(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < size && buf[i] != 0 { i += 1 }       // skip exec path
        while i < size && buf[i] == 0 { i += 1 }       // skip padding
        var args: [String] = []
        while args.count < argc && i < size {
            let start = i
            while i < size && buf[i] != 0 { i += 1 }
            args.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 10) -> (status: Int32, out: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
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
