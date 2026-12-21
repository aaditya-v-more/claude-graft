import AppKit

let fm = FileManager.default
let temporary = fm.temporaryDirectory.appending(path: "graft-opening-\(UUID().uuidString).noindex")
let support = temporary.appending(path: "Application Support")
try fm.createDirectory(at: support, withIntermediateDirectories: true)
Graft.applicationSupportOverride = support
Graft.claudeProjectsOverride = temporary.appending(path: "empty-projects")
Graft.claudeConfigFileOverride = temporary.appending(path: "empty-login.json")
Installer.installDirectoryOverride = temporary.appending(path: "Applications")
Installer.registersWithLaunchServices = false
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
var checks = 0
var failures = 0
func check(_ condition: Bool, _ message: String) {
    checks += 1
    if !condition { failures += 1 }
    print("\(condition ? "ok" : "FAIL")  \(message)")
    fflush(stdout)
}
func settle(_ seconds: TimeInterval = 0.2) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
@discardableResult
func until(_ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(20)
    repeat {
        if condition() { return true }
        settle()
    } while Date() < deadline
    return condition()
}
func openProfile(_ shortcut: Shortcut) {
    var completed = false
    var failure: Error?
    ProfileOpener.open(profile: shortcut.profileDir, shortcut: shortcut) { error in
        failure = error
        completed = true
    }
    check(until { completed }, "the app's Open action completes")
    check(failure == nil, "the selected shortcut opens without an error")
}
func pids(_ profile: URL) -> [pid_t] {
    Graft.processes().filter { Graft.isClaudeProcess($0.command) && Graft.carriesDataDir($0.command, profile) }.map(\.id)
}
func checkFrontWindow(_ pid: pid_t?, _ message: String) {
    var frontBeforeWindow = false
    let visible = until {
        guard let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        // Electron can take focus before it orders its window in front of the next profile.
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        let showing = (windows as? [[String: Any]])?.contains {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
        } == true
        if !showing { frontBeforeWindow = true }
        return showing
    }
    if frontBeforeWindow { print("    the profile took focus before a window appeared") }
    check(visible, message)
}
func launches(_ profile: URL) -> Int {
    let log = (try? String(contentsOf: Diagnostics.file, encoding: .utf8)) ?? ""
    return log.split(separator: "\n").filter { line in
        guard let data = String(line).data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return event["event"] as? String == "launcher.run" && event["profile"] as? String == profile.lastPathComponent
    }.count
}
func stop(_ profile: URL) {
    for pid in pids(profile) { NSRunningApplication(processIdentifier: pid)?.terminate() }
    check(until { pids(profile).isEmpty }, "the disposable profile exits cleanly")
}

var first = Shortcut(name: "Opening First", folder: "Claude-Opening-First", source: .own)
var second = Shortcut(name: "Opening Second", folder: "Claude-Opening-Second", source: .own)
first.installedName = first.name
let store = ShortcutStore()
store.shortcuts = [first, second]
let existing = Graft.processes().filter { Graft.isClaudeProcess($0.command) }.map(\.id)
defer { try? fm.removeItem(at: temporary) }
_ = try Installer.install(first, sourceDir: nil)
let custom = temporary.appending(path: "Other profiles")
try fm.createDirectory(at: custom, withIntermediateDirectories: false)
let draft = second
second.profileBase = try ProfileBase(choosing: custom, owner: second.id)
let list = store.shortcuts
let original = try Installer.install(second, sourceDir: nil, replacing: draft, among: list) { publish in
    try store.recordInstallation(second, among: list, publish: publish)
}
second.installedName = second.name
check(second.availableProfile != nil && !Graft.exists(draft.profileDir),
      "the second profile lives only in the selected custom base")
let renamed = original.deletingLastPathComponent().appending(path: "STORE Claude.app")
try fm.moveItem(at: original, to: renamed)
check(Installer.installedBundle(for: second)?.standardizedFileURL == renamed.standardizedFileURL,
      "a renamed bundle is still found by the profile it opens")

do {
    var borrower = Shortcut(name: "Opening Borrower", folder: "Claude-Opening-Borrower", source: .shortcut(first.id))
    borrower.installedName = borrower.name
    _ = try Installer.install(borrower, sourceDir: first.profileDir)
    let backing = support.appending(path: "Claude-Opening-Backing")
    try fm.moveItem(at: first.profileDir, to: backing)
    defer {
        try? fm.removeItem(at: first.profileDir)
        try? fm.moveItem(at: backing, to: first.profileDir)
    }
    try fm.createSymbolicLink(at: first.profileDir, withDestinationURL: backing)
    var finished = false
    var failure: ProfileOpener.Failure?
    ProfileOpener.open(profile: borrower.profileDir, shortcut: borrower) { error in
        failure = error as? ProfileOpener.Failure
        finished = true
    }
    check(until { finished } && failure == .invalidSource(first.profileDir.path),
          "Open reports the invalid source recorded in a borrowing shortcut")
    check(launches(borrower.profileDir) == 0 && pids(borrower.profileDir).isEmpty,
          "the rejected shortcut starts neither a launcher nor a profile")
}

do {
    let held = Darwin.open(Graft.stateLockFile.path, O_RDWR)
    guard held >= 0, flock(held, LOCK_EX | LOCK_NB) == 0 else { fatalError("could not hold the test state lock") }
    defer { flock(held, LOCK_UN); close(held) }
    openProfile(first)
    check(until { pids(first.profileDir).count == 1 }, "the selected profile opens its own Claude while another pass holds the state lock")
}
let firstPID = pids(first.profileDir).first
checkFrontWindow(firstPID, "the first profile has a window in front before the second is requested")
openProfile(second)
check(until { pids(second.profileDir).count == 1 }, "the renamed second shortcut launches while the first is running")
check(launches(second.profileDir) == 1, "the selected shortcut actually reaches its launcher")
let secondPID = pids(second.profileDir).first
checkFrontWindow(secondPID, "the second profile's window is brought forward")
openProfile(first)
check(until { launches(first.profileDir) == 2 }, "switching back runs the first shortcut again")
checkFrontWindow(firstPID, "Open can bring the first profile forward again")
openProfile(second)
check(until { launches(second.profileDir) >= 2 }, "a repeated click still runs the shortcut's profile check")
checkFrontWindow(secondPID, "reopening the second profile activates its existing window")
settle(1)
check(pids(first.profileDir) == firstPID.map { [$0] } && pids(second.profileDir) == secondPID.map { [$0] },
      "repeated Open keeps exactly the original Claude on each profile")

let hidden = temporary.appending(path: "Missing shortcut.app")
try fm.moveItem(at: renamed, to: hidden)
var missingFinished = false
var missingError: Error?
ProfileOpener.open(profile: second.profileDir, shortcut: second) { error in
    missingError = error
    missingFinished = true
}
check(until { missingFinished }, "a missing shortcut completes with an error")
check(missingError as? ProfileOpener.Failure == .missingShortcut,
      "the missing shortcut is reported instead of falling back to another profile")
check(pids(second.profileDir) == secondPID.map { [$0] }, "the missing shortcut does not switch or duplicate the selected profile")
try fm.moveItem(at: hidden, to: renamed)
var sessionFinished = false
var sessionFailure: SessionStarter.Failure?
DispatchQueue.global(qos: .userInitiated).async {
    let failure = SessionStarter.start(profile: second.profileDir, interactive: true)
    DispatchQueue.main.async {
        sessionFailure = failure
        sessionFinished = true
    }
}
check(until { sessionFinished }, "Start Session completes for the selected disposable profile")
if case .noLogin? = sessionFailure {
    check(true, "Start Session reports the selected profile's missing login")
} else { check(false, "Start Session reports the selected profile's missing login") }
check(launches(second.profileDir) == 2, "Start Session does not launch a desktop window")
stop(second.profileDir)
openProfile(second)
openProfile(second)
check(until { launches(second.profileDir) == 4 }, "both quick clicks after quitting reach the renamed shortcut")
check(until { pids(second.profileDir).count == 1 }, "the renamed shortcut can open again after quitting")
let reopened = pids(second.profileDir).first
checkFrontWindow(reopened, "the restarted profile shows its own window")
settle(1)
check(pids(second.profileDir) == reopened.map { [$0] } && pids(first.profileDir) == firstPID.map { [$0] },
      "two clicks during startup leave just one process on each profile")
let remaining = Graft.processes().filter {
    Graft.isClaudeProcess($0.command)
        && !Graft.carriesDataDir($0.command, first.profileDir)
        && !Graft.carriesDataDir($0.command, second.profileDir)
}.map(\.id)
check(remaining == existing, "the checks neither launch nor close any real profile")
stop(first.profileDir)
stop(second.profileDir)
try? fm.removeItem(at: temporary)
print("\(checks - failures)/\(checks) opening checks passed")
if failures != 0 { exit(1) }
