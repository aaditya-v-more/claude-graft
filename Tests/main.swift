import AppKit
import Combine
import CryptoKit
import Foundation
import os

// Every test runs against a throwaway Application Support and Applications
// directory, so nothing here can reach a real profile or a real app.

var failures = 0
var checks = 0

enum Shared {
    static let updateRecovery = UpdateRecoveryMonitor()
}

final class ClaudeFeedFixture: URLProtocol {
    static var response = Data("{\"currentRelease\":\"1.2.4\"}".utf8)
    static var status = 200
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.response)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

func check(_ condition: Bool, _ what: String) {
    checks += 1
    if condition {
        print("  ok    \(what)")
    } else {
        failures += 1
        print("  FAIL  \(what)")
    }
}

func section(_ name: String) {
    print("\n\(name)")
}

let fm = FileManager.default
let root = URL(fileURLWithPath: NSTemporaryDirectory())
    .appending(path: "claude-graft-tests-\(UUID().uuidString)")
let support = root.appending(path: "Application Support")
let apps = root.appending(path: "Applications")

try! fm.createDirectory(at: support, withIntermediateDirectories: true)
try! fm.createDirectory(at: apps, withIntermediateDirectories: true)

let stockImage = NSImage(size: NSSize(width: 128, height: 128))
stockImage.lockFocus()
NSColor.systemOrange.setFill()
NSBezierPath(roundedRect: NSRect(x: 4, y: 4, width: 120, height: 120),
             xRadius: 24, yRadius: 24).fill()
stockImage.unlockFocus()
let stockPNG = root.appending(path: "stock-icon.png")
let stockPNGData = stockImage.tiffRepresentation
    .flatMap(NSBitmapImageRep.init(data:))!
    .representation(using: .png, properties: [:])!
try! stockPNGData.write(to: stockPNG)

Graft.applicationSupportOverride = support
Installer.installDirectoryOverride = apps
Installer.registersWithLaunchServices = false
Installer.iconSourceOverride = stockPNG
// Nothing in a temporary directory can be made to run, and asking for real
// would answer differently depending on whether somebody had Claude open while
// the suite ran.
Graft.runningClaudesOverride = { [] }
// Claude Code's own settings take the relay's lines, so they are kept out of reach too.
CommandLineEnvironment.settingsFileOverride = root.appending(path: "claude-settings.json")
// And so is Pi's folder, where the add-on goes.
PiHarness.agentDirectoryOverride = root.appending(path: "pi-agent")

defer {
    Installer.iconSourceOverride = nil
    try? fm.removeItem(at: root)
}

// MARK: - Helpers

extension Graft {
    static func loadMirrorState() -> MirrorState { readableMirrorState()! }
    static func loadSessionRecordState() -> SessionRecordState { readableSessionRecordState()! }
}

func makeProfile(_ name: String, account: String?, org: String? = nil,
                 chats: [String] = [], extras: [String: String] = [:]) -> URL {
    let profile = support.appending(path: name)
    try? fm.createDirectory(at: profile, withIntermediateDirectories: true)
    if let account {
        var config: [String: Any] = ["lastKnownAccountUuid": account]
        config["oauth:tokenCache"] = "token-for-\(name)"
        for (k, v) in extras { config[k] = v }
        let data = try! JSONSerialization.data(withJSONObject: config)
        try! data.write(to: profile.appending(path: "config.json"))
    }
    if let account, let org {
        for store in Graft.chatStores {
            let dir = profile.appending(path: store).appending(path: account).appending(path: org)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for chat in chats {
                try! "{}".write(to: dir.appending(path: "local_\(chat).json"), atomically: true, encoding: .utf8)
            }
        }
    }
    return profile
}

/// An application Graft did not create, of the kind that must never be touched.
func makeForeignApp(named name: String) -> URL {
    let bundle = apps.appending(path: "\(name).app")
    let binary = bundle.appending(path: "Contents/MacOS/Something")
    try? fm.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! "not ours".write(to: binary, atomically: true, encoding: .utf8)
    return bundle
}

func isIntact(_ foreign: URL) -> Bool {
    let binary = foreign.appending(path: "Contents/MacOS/Something")
    return (try? String(contentsOf: binary, encoding: .utf8)) == "not ours"
}

/// The shape every released version left on disk when it shared chats: the
/// profile's own set moved to the hidden sibling, and a link where they were.
/// Built by hand because nothing in this app makes one any more — which is the
/// point of the tests that use it, since a shortcut out in the world still has
/// one and has to be able to migrate off it.
func linkTheOldWay(_ folder: URL, to target: URL) {
    let stash = Graft.stashURL(for: folder)
    if Graft.exists(folder) { try! fm.moveItem(at: folder, to: stash) }
    try! fm.createSymbolicLink(at: folder, withDestinationURL: target)
}

func chatsVisible(to profile: URL) -> [String] {
    let store = profile.appending(path: "claude-code-sessions")
    guard let accounts = try? fm.contentsOfDirectory(atPath: store.path) else { return [] }
    var found: [String] = []
    for account in accounts where !account.hasPrefix(".") {
        let accountDir = store.appending(path: account)
        guard let orgs = try? fm.contentsOfDirectory(atPath: accountDir.path) else { continue }
        for org in orgs where !org.hasPrefix(".") {
            let files = (try? fm.contentsOfDirectory(atPath: accountDir.appending(path: org).path)) ?? []
            found += files.filter { $0.hasPrefix("local_") }
        }
    }
    return found.sorted()
}

func sourcePath(ofBundle bundle: URL) -> String? {
    guard let data = try? Data(contentsOf: bundle.appending(path: "Contents/Resources/graft.json")),
          let config = try? JSONDecoder().decode(GraftConfig.self, from: data)
    else { return nil }
    return config.sourceDir
}

// MARK: - Never touch anything Graft did not create

section("Foreign applications")
do {
    let claude = makeForeignApp(named: "Claude")
    let other = makeForeignApp(named: "Pages")

    check(Installer.installedBundle(for: Shortcut(name: "Pages")) == nil,
          "an app Graft did not create is not seen as installed")

    var reserved = false
    do { _ = try Installer.install(Shortcut(name: "Claude"), sourceDir: nil) }
    catch { reserved = true }
    check(reserved, "the name Claude is refused outright")
    check(isIntact(claude), "Claude.app is untouched after that attempt")

    var refused = false
    do { _ = try Installer.install(Shortcut(name: "Pages"), sourceDir: nil) }
    catch { refused = true }
    check(refused, "installing over another application is refused")
    check(isIntact(other), "that application is untouched")

    Installer.uninstall(Shortcut(name: "Pages"))
    check(isIntact(other), "uninstall leaves a foreign app of the same name alone")

    let store = ShortcutStore()
    store.shortcuts = [Shortcut(name: "Pages")]
    store.delete(store.shortcuts[0].id)
    check(isIntact(other), "deleting a shortcut named after a real app spares the app")
    check(store.shortcuts.isEmpty, "the shortcut is still removed from the list")

    var alsoReserved = false
    do { _ = try Installer.install(Shortcut(name: "Claude Graft"), sourceDir: nil) }
    catch { alsoReserved = true }
    check(alsoReserved, "the name Claude Graft is reserved too")

    do {
        _ = try Installer.install(Shortcut(name: "cLaUdE gRaFt"), sourceDir: nil)
        check(false, "a reserved application name is refused in any letter case")
    } catch Installer.InstallError.reservedName {
        check(true, "a reserved application name is refused in any letter case")
    } catch { check(false, "a reserved name was refused for the wrong reason") }
    do {
        _ = try Installer.install(Shortcut(name: "Work/Personal"), sourceDir: nil)
        check(false, "a shortcut name must be a single filename")
    } catch Installer.InstallError.invalidName {
        check(true, "a shortcut name must be a single filename")
    } catch { check(false, "a name containing a folder was refused for the wrong reason") }

    try? fm.removeItem(at: claude)
    try? fm.removeItem(at: other)
}

// MARK: - Creating, updating and renaming

section("Create and update")
do {
    let main = makeProfile("Claude", account: "AAAA", org: "ORG-A", chats: ["a1", "a2"],
                           extras: ["userThemeMode": "dark", "locale": "en-GB"])
    var shortcut = Shortcut(name: "Work", source: .main)

    let bundle = try! Installer.install(shortcut, sourceDir: main)
    check(fm.fileExists(atPath: bundle.appending(path: "Contents/MacOS/launcher").path),
          "the bundle carries a launcher")
    check(Installer.builtBy(bundle) == Installer.graftVersion,
          "stamped with the version of Graft that wrote it, which is how a stale one is spotted")
    check(!Installer.refreshLauncher(for: shortcut),
          "so a shortcut this version wrote is left alone")

    // A shortcut left behind by an older Graft goes on behaving like that
    // Graft — the Dock, Finder and Spotlight run the binary in the bundle and
    // ask this app nothing — so the launcher inside it is replaced at launch.
    do {
        let plist = bundle.appending(path: "Contents/Info.plist")
        let aged = (try! String(contentsOf: plist, encoding: .utf8))
            .replacingOccurrences(of: Installer.graftVersion, with: "0.0.1")
        try! aged.write(to: plist, atomically: true, encoding: .utf8)
        try! Data("stale".utf8).write(to: bundle.appending(path: "Contents/MacOS/launcher"))

        check(Installer.builtBy(bundle) == "0.0.1", "a bundle remembers which Graft wrote it")
        check(Installer.refreshLauncher(for: shortcut), "and an older one is brought up to date")
        check(Installer.builtBy(bundle) == Installer.graftVersion,
              "restamped, so the next launch leaves it alone")
        let refreshed = try! Data(contentsOf: bundle.appending(path: "Contents/MacOS/launcher"))
        check(refreshed.count > 5, "carrying this version's launcher rather than the old one")
        check(sourcePath(ofBundle: bundle) == main.path,
              "and nothing else about the shortcut was rewritten")
    }
    check(Installer.isGraftBundle(bundle), "the bundle is recognisable as ours")
    check(Installer.installedBundle(for: shortcut) == bundle, "it is found again afterwards")
    check(sourcePath(ofBundle: bundle) == main.path, "its description records the source profile")
    check(fm.fileExists(atPath: shortcut.profileDir.path), "the profile folder was created")

    // Update in place: same bundle, no duplicates.
    let again = try! Installer.install(shortcut, sourceDir: main)
    check(again == bundle, "updating writes to the same bundle")
    let installed = (try? fm.contentsOfDirectory(atPath: apps.path))?.filter { $0.hasSuffix(".app") }
    check(installed?.count == 1, "updating does not leave a second copy behind")

    // Update after switching the source to none.
    let detached = try! Installer.install(shortcut, sourceDir: nil)
    check(sourcePath(ofBundle: detached) == nil, "switching to its own chats clears the source")
    check(chatsVisible(to: shortcut.profileDir).isEmpty, "and the borrowed chats are gone")

    // And back again.
    _ = try! Installer.install(shortcut, sourceDir: main)
    check(chatsVisible(to: shortcut.profileDir) == ["local_a1.json", "local_a2.json"],
          "switching back restores them")

    // Rename. Nothing says what it was called before: the app is found by the
    // profile it opens.
    shortcut.name = "Work Two"
    let renamed = try! Installer.install(shortcut, sourceDir: main)
    check(renamed.lastPathComponent == "Work Two.app", "renaming installs under the new name")
    check(!fm.fileExists(atPath: apps.appending(path: "Work.app").path),
          "and removes the bundle under the old name")

    // A rename onto an occupied name must change nothing at all.
    let occupied = makeForeignApp(named: "Taken")
    var clash = shortcut
    clash.name = "Taken"
    var blocked = false
    do { _ = try Installer.install(clash, sourceDir: main, replacing: shortcut) }
    catch { blocked = true }
    check(blocked, "renaming onto an occupied name is refused")
    check(isIntact(occupied), "the occupying app survives")
    check(fm.fileExists(atPath: renamed.path), "and the original bundle is still there")

    // Renamed in Finder, the app is still this shortcut's, and every repair
    // made at launch has to reach it, or it goes on running whatever launcher
    // and source it was last given.
    let inFinder = apps.appending(path: "Moved by Hand.app")
    try! fm.moveItem(at: renamed, to: inFinder)
    check(Installer.installedBundle(for: shortcut).map { Graft.samePath($0, inFinder) } == true,
          "an app renamed in Finder is found by the profile it opens")
    let movedPlist = inFinder.appending(path: "Contents/Info.plist")
    try! (try! String(contentsOf: movedPlist, encoding: .utf8))
        .replacingOccurrences(of: Installer.graftVersion, with: "0.0.1")
        .write(to: movedPlist, atomically: true, encoding: .utf8)
    check(Installer.refreshLauncher(for: shortcut) && Installer.builtBy(inFinder) == Installer.graftVersion,
          "so its launcher is brought up to date at launch")
    check(Installer.refreshConfig(for: shortcut, sourceDir: nil) && sourcePath(ofBundle: inFinder) == nil,
          "and so is the source it borrows from")

    // Two shortcuts on one folder each have an app describing it, so a guess
    // by profile would hand one shortcut's app to the other's Delete.
    let twin = Shortcut(name: "Twin", folder: shortcut.folder, source: .own)
    check(Installer.installedBundle(for: twin, among: [shortcut, twin]) == nil,
          "a profile two shortcuts share is not searched for by what it opens")
    Installer.uninstall(twin, among: [shortcut, twin])
    check(fm.fileExists(atPath: inFinder.path),
          "so deleting one of them leaves the other's renamed app alone")

    let back = try! Installer.install(shortcut, sourceDir: main)
    check(back.lastPathComponent == "Work Two.app" && !fm.fileExists(atPath: inFinder.path),
          "Update puts the app back under the shortcut's name, with no second copy")

    // A new folder typed into the window is a different profile, and nothing
    // describes it yet; the app to replace is the one the old folder opens.
    var moved = shortcut
    moved.folder = "Claude-Work-Moved"
    let refolded = try! Installer.install(moved, sourceDir: nil, replacing: shortcut)
    check(Graft.samePath(refolded, back) && Installer.describedProfile(of: refolded)
            .map { Graft.samePath($0, moved.profileDir) } == true,
          "Update applies a new folder to the same app rather than making another")
    _ = try! Installer.install(shortcut, sourceDir: main, replacing: moved)
    let renamed2 = Installer.installedBundle(for: shortcut)!

    // Gone with its shortcut wherever it went, or it is left in Applications
    // still naming a source, and opening it grafts a profile nothing lists.
    let hidden = apps.appending(path: "Hidden Away.app")
    try! fm.moveItem(at: renamed2, to: hidden)
    Installer.uninstall(shortcut, among: [shortcut])
    check(!fm.fileExists(atPath: hidden.path),
          "deleting a shortcut removes its app even after a rename in Finder")
    try? fm.removeItem(at: moved.profileDir)

    try? fm.removeItem(at: occupied)
    try? fm.removeItem(at: renamed)
    try? fm.removeItem(at: shortcut.profileDir)
    try? fm.removeItem(at: main)
}

do {
    // One profile folder is one login and one history. A second shortcut on
    // it opens the same account under another name, which is how a new
    // shortcut came up already signed in to somebody else's.
    var holder = Shortcut(name: "Folder Holder", source: .own)
    holder.installedName = holder.name
    holder.name = "Renamed Holder"
    var newcomer = Shortcut(name: "Newcomer", source: .own)
    newcomer.folder = holder.folder
    let list = [holder, newcomer]

    var refusal: String?
    do { _ = try Installer.install(newcomer, sourceDir: nil, among: list) }
    catch { refusal = error.localizedDescription }
    check(refusal?.contains("Renamed Holder") == true && refusal?.contains(holder.folder) == true,
          "a new shortcut is refused a folder another shortcut uses, and told whose it is")
    check(Installer.installedBundle(for: newcomer, among: list) == nil, "and no app is made for it")

    var mover = Shortcut(name: "Mover", source: .own)
    mover.installedName = mover.name
    var moved = mover
    moved.folder = holder.folder
    var movedRefusal: String?
    do { _ = try Installer.install(moved, sourceDir: nil, replacing: mover, among: [holder, mover]) }
    catch { movedRefusal = error.localizedDescription }
    check(movedRefusal != nil, "and so is an existing shortcut moved onto it")

    let kept = try? Installer.install(holder, sourceDir: nil, replacing: holder, among: list)
    check(kept != nil, "while the shortcut already on the folder can still be updated")
    Installer.uninstall(holder)
}

// MARK: - Shortcut icons

section("Shortcut icons")
do {
    let saved = Shortcut(name: "Styled", iconPreset: .work)
    let encoded = try! JSONEncoder().encode(saved)
    let decoded = try! JSONDecoder().decode(Shortcut.self, from: encoded)
    check(decoded.iconPreset == .work,
          "the selected icon survives a restart")

    var legacy = try! JSONSerialization.jsonObject(with: encoded) as! [String: Any]
    legacy.removeValue(forKey: "iconPreset")
    let legacyData = try! JSONSerialization.data(withJSONObject: legacy)
    check(try! JSONDecoder().decode(Shortcut.self, from: legacyData).iconPreset == .original,
          "a shortcut saved before icon presets existed keeps Claude's original icon")
    check(Set(Shortcut.IconPreset.allCases.map(\.rawValue)).count == 12,
          "the icon picker offers twelve distinct presets")

    let preview = NSBitmapImageRep(data: Installer.previewIcon(for: .blue)!.tiffRepresentation!)!
    check(preview.colorAt(x: 75, y: 75)!.alphaComponent > 0.5,
          "the preview fills its Retina canvas instead of shrinking into one quarter")
    var styled = Shortcut(name: "Styled Icon", source: .own, iconPreset: .work)
    let bundle = try! Installer.install(styled, sourceDir: nil)
    let icon = bundle.appending(path: "Contents/Resources/icon.icns")
    let workIcon = try! Data(contentsOf: icon)
    check(NSImage(contentsOf: icon) != nil,
          "a preset is written as a valid shortcut icon inside the bundle")
    check(Graft.runTool("/usr/bin/codesign", ["--verify", "--strict", bundle.path]) == 0,
          "the generated shortcut remains validly ad-hoc signed")

    styled.iconPreset = .blue
    _ = try! Installer.install(styled, sourceDir: nil)
    check(try! Data(contentsOf: icon) != workIcon,
          "updating the shortcut replaces the badged icon with the newly selected preset")
    check(Graft.runTool("/usr/bin/codesign", ["--verify", "--strict", bundle.path]) == 0,
          "replacing the complete shortcut preserves its new signature")

    let sealedFiles = ["Contents/MacOS/launcher", "Contents/Info.plist",
                       "Contents/Resources/graft.json", "Contents/Resources/icon.icns",
                       "Contents/_CodeSignature/CodeResources"]
    let before = sealedFiles.map { try! Data(contentsOf: bundle.appending(path: $0)) }
    Installer.iconSourceOverride = root.appending(path: "unreadable-icon.png")
    defer { Installer.iconSourceOverride = stockPNG }
    var changed = styled
    changed.folder = "Claude-Failed-Icon"
    do {
        _ = try Installer.install(changed, sourceDir: nil)
        check(false, "an unreadable icon refuses the update")
    } catch {
        check(sealedFiles.map { try! Data(contentsOf: bundle.appending(path: $0)) } == before,
              "a failed icon update keeps the launcher, profile, plist, icon and signature unchanged")
        check(Graft.runTool("/usr/bin/codesign", ["--verify", "--strict", bundle.path]) == 0,
              "the old shortcut is still validly signed after an icon failure")
        check(!Graft.exists(changed.profileDir), "a failed icon update does not create the new profile")
    }
    changed.name = "Failed Icon Rename"
    do {
        _ = try Installer.install(changed, sourceDir: nil, replacing: styled)
        check(false, "an unreadable icon refuses the rename")
    } catch {
        check(sealedFiles.map { try! Data(contentsOf: bundle.appending(path: $0)) } == before,
              "a failed rename leaves the working app under its original name")
        check(!Graft.exists(Installer.bundleURL(for: changed)),
              "a failed rename leaves no incomplete replacement app")
    }
    check((try! fm.contentsOfDirectory(atPath: apps.path)).allSatisfy { !$0.hasPrefix(".graft-install-") },
          "successful and failed installs both remove their staging directories")
    try? fm.removeItem(at: bundle)
    try? fm.removeItem(at: styled.profileDir)
}

section("Legacy launcher refresh")
do {
    let shortcut = Shortcut(name: "Legacy", source: .own)
    let bundle = Installer.bundleURL(for: shortcut)
    let macOS = bundle.appending(path: "Contents/MacOS")
    let resources = bundle.appending(path: "Contents/Resources")
    try! fm.createDirectory(at: macOS, withIntermediateDirectories: true)
    try! fm.createDirectory(at: resources, withIntermediateDirectories: true)
    let binary = macOS.appending(path: "launcher")
    try! fm.copyItem(at: Bundle.main.executableURL!, to: binary)
    let stale = try! Data(contentsOf: binary)
    let plist: [String: Any] = [
        "CFBundleIdentifier": "graft.legacy",
        "CFBundleExecutable": "launcher",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "0.0.1",
        "CFBundleVersion": "0.0.1",
    ]
    try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: bundle.appending(path: "Contents/Info.plist"))
    try! JSONEncoder().encode(GraftConfig(profileDir: shortcut.profileDir.path))
        .write(to: resources.appending(path: "graft.json"))

    check(Installer.refreshLauncher(for: shortcut),
          "a legacy shortcut gets a fresh launcher")
    check(try! Data(contentsOf: binary) != stale,
          "the executable named by the legacy bundle is the one replaced")
    check(Installer.builtBy(bundle) == Installer.graftVersion,
          "the refreshed legacy shortcut carries the current Graft version")
}

// MARK: - Grafting between accounts

section("Grafting")
do {
    let main = makeProfile("Claude", account: "AAAA", org: "ORG-A", chats: ["shared"],
                           extras: ["userThemeMode": "dark", "locale": "en-GB"])
    try! "{\"preferences\":{}}".write(to: main.appending(path: "claude_desktop_config.json"),
                                      atomically: true, encoding: .utf8)

    // Different account: the link has to go one level deeper.
    let work = makeProfile("Claude-Work", account: "BBBB", org: "ORG-B", chats: ["mine"])
    Graft.graft(from: main, into: work)
    check(chatsVisible(to: work) == ["local_mine.json", "local_shared.json"],
          "sharing a history merges the two rather than standing one in for the other")
    check(chatsVisible(to: main) == ["local_mine.json", "local_shared.json"],
          "and the profile lent from ends up holding both of them too")

    let ownFolder = work.appending(path: "claude-code-sessions/BBBB/.ORG-B.graft-own")
    check(fm.fileExists(atPath: ownFolder.appending(path: "local_mine.json").path),
          "its own chats are stashed, not destroyed")
    check(!fm.fileExists(atPath: work.appending(path: "claude-code-sessions/BBBB/ORG-B.graft-own").path),
          "the stash is hidden, so it cannot be read back as an organization")

    let config = Graft.configJSON(of: work)
    check(config["oauth:tokenCache"] as? String == "token-for-Claude-Work",
          "the login is not overwritten by the source's")
    check(config["userThemeMode"] as? String == "dark", "the theme is copied across")
    check(config["locale"] as? String == "en-GB", "so is the locale")
    check(!Graft.isSymlink(work.appending(path: "claude_desktop_config.json")),
          "permission settings are never linked to another profile")
    check(!Graft.exists(work.appending(path: "extensions-blocklist.json")),
          "the per-organization blocklist is never linked")

    Graft.graft(from: main, into: work)
    check(chatsVisible(to: work) == ["local_mine.json", "local_shared.json"],
          "grafting twice changes nothing")

    Graft.ungraft(work)
    check(chatsVisible(to: work) == ["local_mine.json"], "ungrafting gives back its own chats")
    check(!Graft.isSymlink(work.appending(path: "claude_desktop_config.json")),
          "and drops the links")

    // Same account: every organization it has is shared.
    let twin = makeProfile("Claude-Twin", account: "AAAA", org: "ORG-A")
    Graft.graft(from: main, into: twin)
    check(!Graft.isSymlink(twin.appending(path: "claude-code-sessions"))
            && Graft.isDirectory(twin.appending(path: "claude-code-sessions")),
          "the same account shares the whole store, as folders rather than a link")
    check(chatsVisible(to: twin) == ["local_mine.json", "local_shared.json"],
          "and sees everything that profile holds, merges it was lent included")

    for profile in [main, work, twin] { try? fm.removeItem(at: profile) }
}

// MARK: - What a link cannot protect

section("Each profile keeps its permission choices")
do {
    let source = makeProfile("Claude-Settings-Source", account: "AAAA", org: "ORG")
    let profile = makeProfile("Claude-Settings-Own", account: "BBBB", org: "ORG")
    let name = "claude_desktop_config.json"
    let sourceFile = source.appending(path: name)
    let ownFile = profile.appending(path: name)
    func writeSettings(_ value: [String: Any], to url: URL) {
        try! JSONSerialization.data(withJSONObject: value, options: .sortedKeys).write(to: url)
    }
    func settings(_ url: URL) -> NSDictionary {
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? NSDictionary ?? [:]
    }
    let sourceSettings: [String: Any] = [
        "mcpServers": ["shared": ["command": "source-server"]],
        "preferences": ["bypassPermissionsOptInByAccount": ["AAAA": true]],
    ]
    let ownSettings: [String: Any] = [
        "mcpServers": ["own": ["command": "own-server"]],
        "preferences": ["bypassPermissionsOptInByAccount": ["BBBB": false]],
        "globalShortcut": "disabled",
    ]
    writeSettings(sourceSettings, to: sourceFile)
    writeSettings(ownSettings, to: ownFile)
    let sourceBytes = try! Data(contentsOf: sourceFile)
    Graft.graft(from: source, into: profile)
    check(!Graft.isSymlink(ownFile), "sharing chats leaves a writable local settings file")
    check(settings(ownFile)["preferences"] as? NSDictionary == ownSettings["preferences"] as? NSDictionary,
          "a source's permission opt-in never replaces the borrowing profile's choices")
    check((settings(ownFile)["mcpServers"] as? NSDictionary)?.count == 2,
          "missing local MCP servers are copied without removing the profile's own servers")

    var edited = ownSettings
    edited["preferences"] = ["bypassPermissionsOptInByAccount": ["BBBB": true]]
    edited["mcpServers"] = ["shared": ["command": "my-override"]]
    // Claude saves settings by replacing the file; the next launch must not
    // replace that permission choice with another link to the source.
    try! fm.removeItem(at: ownFile)
    writeSettings(edited, to: ownFile)
    Graft.graft(from: source, into: profile)
    check(settings(ownFile)["preferences"] as? NSDictionary == edited["preferences"] as? NSDictionary,
          "a permission choice made after sharing survives the next launch")
    check((settings(ownFile)["mcpServers"] as? NSDictionary)?["shared"] as? NSDictionary
          == ["command": "my-override"] as NSDictionary,
          "an existing MCP server keeps this profile's configuration")
    check(try! Data(contentsOf: sourceFile) == sourceBytes,
          "changing the borrowing profile's settings never writes to the source")
    Graft.ungraft(profile)
    check(settings(ownFile)["preferences"] as? NSDictionary == edited["preferences"] as? NSDictionary,
          "returning to separate chats keeps the latest permission choice")

    try! fm.removeItem(at: ownFile)
    writeSettings(ownSettings, to: ownFile)
    Graft.relink(target: sourceFile, at: ownFile)
    Graft.graft(from: source, into: profile)
    check(!Graft.isSymlink(ownFile), "an older settings link migrates to a real file")
    check(settings(ownFile)["preferences"] as? NSDictionary == ownSettings["preferences"] as? NSDictionary,
          "migration restores this profile's stashed permission choices")
    check(settings(ownFile)["globalShortcut"] as? String == "disabled",
          "migration preserves unrelated local preferences")
    check(Graft.exists(Graft.stashURL(for: ownFile)), "migration retains the original backup")
    Graft.ungraft(profile)

    try! fm.removeItem(at: ownFile)
    Graft.relink(target: sourceFile, at: ownFile)
    Graft.graft(from: source, into: profile)
    check(settings(ownFile)["preferences"] == nil,
          "a legacy link without local settings never inherits permission grants")
    check(!Graft.isSymlink(ownFile), "a legacy link without a stash is writable too")
    check((settings(ownFile)["mcpServers"] as? NSDictionary)?.count == 1,
          "a legacy link retains access to the source's local MCP servers")
    let settledBytes = try! Data(contentsOf: ownFile)
    let settledTime = Graft.modified(ownFile)
    Graft.graft(from: source, into: profile)
    check(try! Data(contentsOf: ownFile) == settledBytes && Graft.modified(ownFile) == settledTime,
          "a repeated launch leaves already copied settings untouched")
    check((try! fm.attributesOfItem(atPath: ownFile.path)[.posixPermissions] as? Int) == 0o600,
          "copied server configuration is readable only by the profile's owner")

    try! Data("{ incomplete".utf8).write(to: sourceFile)
    Graft.graft(from: source, into: profile)
    check(try! Data(contentsOf: ownFile) == settledBytes,
          "a source caught mid-write cannot change local settings")
    try! sourceBytes.write(to: sourceFile)

    try! Data("{ incomplete".utf8).write(to: ownFile)
    Graft.graft(from: source, into: profile)
    check(try! Data(contentsOf: ownFile) == Data("{ incomplete".utf8),
          "an unreadable local settings file is never treated as empty")
    try! fm.removeItem(at: ownFile)
    try! Data("{ incomplete".utf8).write(to: Graft.stashURL(for: ownFile))
    Graft.relink(target: sourceFile, at: ownFile)
    Graft.graft(from: source, into: profile)
    check(Graft.isSymlink(ownFile), "migration leaves an unreadable backup recoverable")
    check(try! Data(contentsOf: sourceFile) == sourceBytes,
          "even a failed migration cannot overwrite the source's settings")
    writeSettings(ownSettings, to: Graft.stashURL(for: ownFile))
    try! fm.removeItem(at: sourceFile)
    Graft.graft(from: source, into: profile)
    check(!Graft.isSymlink(ownFile) && settings(ownFile) == ownSettings as NSDictionary,
          "a broken legacy link can recover the profile's own settings from its backup")

    for folder in [source, profile] { try? fm.removeItem(at: folder) }
}

// Claude writes config.json, and recreates chat directories, by renaming over
// whatever is there. A rename leaves a real file where the symlink was, so the
// profile goes back to writing its own copy without anything noticing. These
// cover what has to happen the next time that profile is grafted.

section("Data written after a graft")
do {
    let main = makeProfile("Claude", account: "AAAA", org: "ORG-A", chats: ["shared"])
    try! "{\"preferences\":{}}".write(to: main.appending(path: "claude_desktop_config.json"),
                                      atomically: true, encoding: .utf8)

    let work = makeProfile("Claude-Work", account: "BBBB", org: "ORG-B", chats: ["mine"])
    let settings = work.appending(path: "claude_desktop_config.json")
    try! "own settings".write(to: settings, atomically: true, encoding: .utf8)
    Graft.graft(from: main, into: work)

    // Claude renames a temporary over the link and carries on writing its own.
    try? fm.removeItem(at: settings)
    try! "own settings, edited since".write(to: settings, atomically: true, encoding: .utf8)

    let ownChats = work.appending(path: "claude-code-sessions/BBBB/ORG-B")
    try? fm.removeItem(at: ownChats)
    try! fm.createDirectory(at: ownChats, withIntermediateDirectories: true)
    try! "{}".write(to: ownChats.appending(path: "local_written_since.json"),
                    atomically: true, encoding: .utf8)

    Graft.graft(from: main, into: work)
    Graft.ungraft(work)

    check(chatsVisible(to: work) == ["local_mine.json"],
          "what the profile owned before the graft is what it gets back")
    check(Graft.exists(main.appending(path: "claude-code-sessions/AAAA/ORG-A/local_written_since.json")),
          "and a chat it wrote while borrowing is handed over rather than lost")
    check((try? String(contentsOf: settings, encoding: .utf8)) == "own settings, edited since",
          "an edit made after the graft is what comes back, not the copy it replaced")

    for profile in [main, work] { try? fm.removeItem(at: profile) }
}

section("An orphaned stash")
do {
    let main = makeProfile("Claude", account: "AAAA", org: "ORG-A", chats: ["shared"])
    let work = makeProfile("Claude-Work", account: "BBBB", org: "ORG-B", chats: ["mine"])
    Graft.graft(from: main, into: work)

    let ownChats = work.appending(path: "claude-code-sessions/BBBB/ORG-B")
    try? fm.removeItem(at: ownChats)
    try! fm.createDirectory(at: ownChats, withIntermediateDirectories: true)
    try! "{}".write(to: ownChats.appending(path: "local_written_since.json"),
                    atomically: true, encoding: .utf8)

    Graft.ungraft(work)
    check(!Graft.exists(work.appending(path: "claude-code-sessions/BBBB/.ORG-B.graft-own")),
          "ungrafting folds the stash back in rather than abandoning it beside the copies")
    check(chatsVisible(to: work) == ["local_mine.json"],
          "so the profile is handed back what it owned")
    check(Graft.exists(main.appending(path: "claude-code-sessions/AAAA/ORG-A/local_written_since.json")),
          "and what it wrote while borrowing went to the profile it borrowed from")

    for profile in [main, work] { try? fm.removeItem(at: profile) }
}

section("A config caught mid-write")
do {
    let main = makeProfile("Claude", account: "AAAA", org: "ORG-A", chats: ["shared"],
                           extras: ["userThemeMode": "dark", "locale": "en-GB"])
    let work = makeProfile("Claude-Work", account: "BBBB", org: "ORG-B", chats: ["mine"])

    // What a read landing part way through Claude's rename sees.
    let config = work.appending(path: "config.json")
    try! "{\"lastKnownAccountUuid\":\"BBBB\",\"oauth:tokenCache\":\"the-login\"".write(
        to: config, atomically: true, encoding: .utf8)

    Graft.graft(from: main, into: work)
    check((try? String(contentsOf: config, encoding: .utf8))?.contains("the-login") == true,
          "a config that will not parse is left as it is, login and all")
    check(chatsVisible(to: work) == ["local_mine.json"],
          "and the profile keeps reading its own chats")
    check(!Graft.isSymlink(work.appending(path: "claude-code-sessions")),
          "an account nothing can read is never taken for the source's own")

    // A profile that has never been signed in has no config at all, and
    // sharing the whole store is what that case is for.
    let fresh = support.appending(path: "Claude-Fresh")
    try! fm.createDirectory(at: fresh, withIntermediateDirectories: true)
    Graft.graft(from: main, into: fresh)
    check(chatsVisible(to: fresh) == ["local_shared.json"],
          "a profile with no config yet still shares the whole store")

    for profile in [main, work, fresh] { try? fm.removeItem(at: profile) }
}

// MARK: - Deleting a profile

section("Profile deletion")
do {
    let main = makeProfile("Claude", account: "AAAA", org: "ORG-A", chats: ["keep"])
    let work = makeProfile("Claude-Work", account: "BBBB", org: "ORG-B", chats: ["gone"])

    func refusal(_ url: URL) -> Graft.ProfileError? {
        do { try Graft.deleteProfile(url); return nil }
        catch let error as Graft.ProfileError { return error }
        catch { return nil }
    }

    check(refusal(main) == .mainProfile, "Claude's own profile is refused as the main profile")
    check(fm.fileExists(atPath: main.path), "it is still there")
    check(refusal(support.appending(path: "Some/Nested/Path")) == .outsideApplicationSupport,
          "a nested folder is refused")
    check(refusal(fm.homeDirectoryForCurrentUser) == .outsideApplicationSupport,
          "the home directory is refused")
    check(refusal(support) == .outsideApplicationSupport,
          "Application Support itself is refused")
    check(refusal(URL(fileURLWithPath: "/")) == .outsideApplicationSupport,
          "the root of the disk is refused")
    check(refusal(support.appending(path: "Claude/../Claude")) == .mainProfile,
          "a path that walks back round to the main profile is still refused")
    check(refusal(support.appending(path: "claude")) == .mainProfile,
          "so is the main profile spelt in lower case")
    check(fm.fileExists(atPath: main.path), "which is still there")

    let graftOwn = support.appending(path: "ClaudeGraft")
    try? fm.createDirectory(at: graftOwn, withIntermediateDirectories: true)
    let graftMarker = graftOwn.appending(path: "graft-deletion-marker")
    try? Data("x".utf8).write(to: graftMarker)
    check(refusal(graftOwn) == .graftFolder, "Graft's own folder is refused")
    check(refusal(support.appending(path: "claudegraft")) == .graftFolder,
          "and so is it in lower case")
    check(fm.fileExists(atPath: graftMarker.path), "and what Graft keeps there survives")
    try? fm.removeItem(at: graftMarker)

    let store = ShortcutStore()
    let linked = Shortcut(name: "Linked Profile", source: .own)
    let follower = Shortcut(name: "Linked Follower", source: .shortcut(linked.id))
    try! fm.createSymbolicLink(at: linked.profileDir, withDestinationURL: main)
    let bundle = Installer.bundleURL(for: linked)
    let resources = bundle.appending(path: "Contents/Resources")
    try! fm.createDirectory(at: resources, withIntermediateDirectories: true)
    let config = GraftConfig(profileDir: linked.profileDir.path, sourceDir: nil)
    try! JSONEncoder().encode(config).write(to: resources.appending(path: "graft.json"))
    store.shortcuts = [linked, follower]
    check(store.delete(linked.id, deletingProfile: true) != nil,
          "removing a shortcut together with a folder that resolves to Claude's own is refused")
    check(store.shortcut(linked.id) != nil && Installer.isGraftBundle(bundle) && Graft.exists(linked.profileDir)
            && store.shortcut(follower.id)?.source == .shortcut(linked.id),
          "a refused profile removal keeps the shortcut, its app, its folder and its borrowers")
    try? fm.removeItem(at: linked.profileDir)
    try? fm.removeItem(at: bundle)

    let invalid = Shortcut(name: "Invalid Folder", folder: "Claude/../Claude-Work", source: .own)
    store.shortcuts = [invalid]
    check(store.delete(invalid.id, deletingProfile: true) != nil && store.shortcut(invalid.id) != nil
            && Graft.isDirectory(work),
          "a stored folder containing a path cannot remove a neighboring profile")

    var keeper = Shortcut(name: "Work", source: .main)
    keeper.folder = "Claude-Work"
    var sameFolder = Shortcut(name: "Work Copy", source: .main)
    sameFolder.folder = "Claude-Work"
    store.shortcuts = [keeper, sameFolder]

    let message = store.delete(keeper.id, deletingProfile: true)
    check(message != nil, "deleting a profile another shortcut uses is reported")
    check(fm.fileExists(atPath: work.path), "and the profile survives")
    check(store.shortcuts.count == 1, "the shortcut itself is still removed")

    let clean = store.delete(sameFolder.id, deletingProfile: true)
    check(clean == nil, "the last shortcut may delete its profile")
    check(!fm.fileExists(atPath: work.path), "the profile folder is gone")
    check(store.shortcuts.isEmpty, "and so is the shortcut")

    let source = Shortcut(name: "Save Retry", source: .own)
    let borrower = Shortcut(name: "Follower", source: .shortcut(source.id))
    let saved = [source, borrower]
    let profile = makeProfile(source.folder, account: "AAAA", org: "ORG-A", chats: ["keep"])
    store.shortcuts = saved
    let file = Graft.shortcutsFile
    let bytes = try! Data(contentsOf: file)
    check((try! fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) == 0o600,
          "the shortcut list is private to its owner")
    if geteuid() != 0 {
        let parent = file.deletingLastPathComponent()
        let mode = try! fm.attributesOfItem(atPath: parent.path)[.posixPermissions]!
        try! fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
        store.shortcuts[0].name = "Unsaved"
        check(store.shortcuts == saved, "a failed edit leaves the last saved name visible")
        let refused = store.delete(source.id, deletingProfile: true)
        try! fm.setAttributes([.posixPermissions: mode], ofItemAtPath: parent.path)
        check(refused != nil && Graft.isDirectory(profile) && store.shortcuts == saved && (try? Data(contentsOf: file)) == bytes,
              "a list that cannot be written keeps the shortcut, its profile and the lender its borrower chose")
    }
    let launchLock = Graft.graftFolder.appending(path: "sidebar-launch.lock")
    try? fm.removeItem(at: launchLock)
    try! fm.createDirectory(at: launchLock, withIntermediateDirectories: false)
    let blocked = store.delete(source.id, deletingProfile: true)
    try! fm.removeItem(at: launchLock)
    check(blocked != nil && Graft.isDirectory(profile) && store.shortcuts == saved && (try? Data(contentsOf: file)) == bytes,
          "a failed launch lock leaves the shortcut list untouched")

    func whileLocked(_ path: URL?, attempt: () -> Void) {
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { done.signal() }
            func hold() {
                held.signal()
                _ = release.wait(timeout: .now() + 4)
            }
            if let path {
                let fd = Darwin.open(path.path, O_CREAT | O_RDWR, 0o600)
                guard fd >= 0 else { return }
                defer { Darwin.close(fd) }
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return }
                hold()
            } else {
                SidebarSync.withLaunchLock(hold)
            }
        }
        guard held.wait(timeout: .now() + 2) == .success else {
            release.signal()
            check(false, "another writer could take the lock for a deletion check")
            return
        }
        let start = Date()
        attempt()
        release.signal()
        check(Date().timeIntervalSince(start) < 2 && done.wait(timeout: .now() + 2) == .success,
              "an edit or removal on the main thread does not wait for the busy writer to finish")
    }
    let originalFile = try! fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as! NSNumber
    let other = ShortcutStore()
    let adopted = saved + [Shortcut(name: "New holder", folder: source.folder, source: .own)]
    whileLocked(Graft.graftFolder.appending(path: "shortcuts.lock")) {
        other.shortcuts = adopted
        check(other.shortcuts == saved && store.delete(source.id, deletingProfile: true) != nil,
              "an ordinary edit and a deletion both respect another shortcut writer")
    }
    whileLocked(nil) {
        check(store.delete(source.id, deletingProfile: true) != nil,
              "a sidebar pass in this process also prevents a folder removal")
    }
    whileLocked(launchLock) {
        check(store.delete(source.id, deletingProfile: true) != nil && Graft.isDirectory(profile)
                && (try? fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber) == originalFile,
              "a launcher in another process prevents removal before the list is replaced")
        other.shortcuts = adopted
        check(ShortcutStore().shortcuts == adopted, "another shortcut can safely adopt the folder during a launch")
    }
    store.shortcuts[0].name = "Stale edit"
    check(store.shortcuts == saved && ShortcutStore().shortcuts == adopted,
          "editing a stale list cannot overwrite a new holder of the folder")
    check(store.delete(source.id, deletingProfile: true) != nil && Graft.isDirectory(profile) && ShortcutStore().shortcuts.count == 3,
          "a stale confirmation cannot delete a folder another shortcut has since adopted")
    whileLocked(Graft.stateLockFile) {
        other.shortcuts = saved
        check(ShortcutStore().shortcuts == saved && store.delete(source.id, deletingProfile: true) != nil,
              "a chat sweep allows edits but a folder removal waits for another attempt")
    }
    let interrupted = ShortcutStore { _ in
        let concurrent = ShortcutStore()
        let duringRemoval = concurrent.shortcuts
        concurrent.shortcuts = adopted
        check(duringRemoval.count == 1 && ShortcutStore().shortcuts == duringRemoval,
              "the list stays locked until the folder removal finishes")
        // Older versions can still replace the list without taking its lock.
        try JSONEncoder().encode(adopted).write(to: file, options: .atomic)
        throw Graft.ProfileError.running
    }
    let warning = interrupted.delete(source.id, deletingProfile: true)
    let backups = try! fm.contentsOfDirectory(at: Graft.graftFolder, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent.hasPrefix(".shortcuts-") }
    check(warning != nil && interrupted.loadProblem == warning && Graft.isDirectory(profile)
            && ShortcutStore().shortcuts == adopted,
          "a refused removal never restores its old list over a newer edit")
    check(backups.count == 1 && warning?.contains(backups[0].lastPathComponent) == true
            && (try? Data(contentsOf: backups[0])) == bytes,
          "the warning names the backup holding the exact list from before the removal")
    for backup in backups { try? fm.removeItem(at: backup) }
    ShortcutStore().shortcuts = saved
    check(store.delete(source.id, deletingProfile: true) == nil && !Graft.exists(profile)
            && ShortcutStore().shortcut(borrower.id)?.source == .own,
          "a successful retry removes the profile and saves the borrower's own chats together")
    check(!(try! fm.contentsOfDirectory(atPath: Graft.graftFolder.path)).contains { $0.hasPrefix(".shortcuts") },
          "the list leaves no temporary copy after either a refusal or a retry")

    // Keeping the profile is the other path.
    let kept = makeProfile("Claude-Kept", account: "CCCC", org: "ORG-C")
    var keepShortcut = Shortcut(name: "Keep", source: .own)
    keepShortcut.folder = "Claude-Kept"
    store.shortcuts = [keepShortcut]
    store.delete(keepShortcut.id, deletingProfile: false)
    check(fm.fileExists(atPath: kept.path), "deleting the shortcut alone keeps the profile")

    let cased = makeProfile("Claude-Cased", account: "DDDD", org: "ORG-D", chats: ["kept"])
    var upper = Shortcut(name: "Cased", source: .own)
    upper.folder = "Claude-Cased"
    var lower = Shortcut(name: "cased", source: .own)
    lower.folder = "claude-cased"
    store.shortcuts = [upper, lower]
    check(store.delete(lower.id, deletingProfile: true) != nil,
          "a shortcut whose folder differs from another's only in case is sharing it")
    check(fm.fileExists(atPath: cased.path), "so the profile both read survives")

    var open = Shortcut(name: "Open One", source: .own)
    open.folder = "Claude-Open-One"
    store.shortcuts = [open]
    check(store.deletionRefusal(of: open, deletingProfile: true, isOpen: true) != nil,
          "deleting the profile of a Claude that is open is refused before anything goes")
    check(store.deletionRefusal(of: open, deletingProfile: false, isOpen: true) == nil,
          "while deleting only its shortcut is not")
    check(store.deletionRefusal(of: open, deletingProfile: true, isOpen: false) == nil,
          "and neither is deleting a closed one's profile")
    var twin = Shortcut(name: "Twin", source: .own)
    twin.folder = "claude-open-one"
    store.shortcuts = [open, twin]
    check(store.deletionRefusal(of: open, deletingProfile: true, isOpen: true) == nil,
          "a folder another shortcut shares is kept anyway, so the shortcut alone may go")
    let window = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/ContentView.swift"), encoding: .utf8)) ?? ""
    check(window.contains("store.deletionRefusal(of: shortcut, deletingProfile: alsoProfile,")
            && window.contains("pendingDeletionIsOpen = Graft.isRunning(profile: shortcut.profileDir)")
            && window.contains("if !pendingDeletionIsOpen, let pendingDeletion, store.shortcut(pendingDeletion)?.profileBase == nil"),
          "the window asks whether the Claude is open before offering to delete its profile, and again before deleting")

    try? fm.removeItem(at: cased)
    try? fm.removeItem(at: main)
    try? fm.removeItem(at: kept)
}

// MARK: - Naming

section("Naming")
do {
    check(Shortcut.folderName(for: "Claude 2") == "Claude-2", "Claude 2 becomes Claude-2")
    check(Shortcut.folderName(for: "Work") == "Claude-Work", "Work becomes Claude-Work")
    check(Shortcut.folderName(for: "Work Account") == "Claude-Work-Account", "spaces become dashes")
    check(Shortcut.folderName(for: "  ") == "Claude-Profile", "an empty name still yields a folder")

    let store = ShortcutStore()
    store.shortcuts = []
    check(store.uniqueName() == "Claude 2", "the first suggestion is Claude 2")
    store.shortcuts = [Shortcut(name: "Claude 2")]
    check(store.uniqueName() == "Claude 3", "the next one steps past it")

    // A shortcut keeps its folder when it is renamed, so "Claude 2" renamed
    // left Claude-2 behind a name nobody held. The next new shortcut was
    // offered that name, took that folder, and opened already signed in to
    // the renamed one's account; deleting it and adding another only offered
    // the same name again.
    var renamed = Shortcut(name: "Claude 2")
    renamed.name = "Work"
    store.shortcuts = [renamed]
    check(store.uniqueName() == "Claude 3",
          "a name whose folder a renamed shortcut kept is not offered to a new one")
    let leftover = Graft.applicationSupport.appending(path: Shortcut.folderName(for: "Spare 2"))
    try? fm.createDirectory(at: leftover, withIntermediateDirectories: true)
    store.shortcuts = []
    check(store.uniqueName(base: "Spare") == "Spare 3",
          "nor one whose folder is still on disk, holding whoever was signed in there last")
    try? fm.removeItem(at: leftover)

    // The folder a name gives a shortcut not created yet. Backspacing the 2
    // of "Claude 2" passes through an empty name, whose folder is
    // Claude-Profile, and a Mac with one has somebody signed in there: the
    // new shortcut showed that account's figures and offered its Start Session.
    var holder = Shortcut(name: "Holder", folder: "Claude-Profile", source: .own)
    holder.installedName = holder.name
    let draft = Shortcut(name: "Claude 2", source: .own)
    store.shortcuts = [holder, draft]
    check(store.suggestedFolder(for: "Tas", of: draft.id) == "Claude-Tas",
          "a name whose folder is free gives that folder")
    check(store.suggestedFolder(for: "Claude ", of: draft.id) == "Claude-Profile-2",
          "an emptied name does not give a new shortcut another shortcut's folder")
    check(store.suggestedFolder(for: "profile", of: draft.id) == "Claude-profile-2",
          "nor does a name giving that folder in other letters")
    let spareFolder = Graft.applicationSupport.appending(path: "Claude-Old")
    let spareNext = Graft.applicationSupport.appending(path: "Claude-Old-2")
    try? fm.createDirectory(at: spareFolder, withIntermediateDirectories: true)
    check(store.suggestedFolder(for: "Old", of: draft.id) == "Claude-Old-2",
          "nor a profile still on disk")
    try? fm.createDirectory(at: spareNext, withIntermediateDirectories: true)
    check(store.suggestedFolder(for: "Old", of: draft.id) == "Claude-Old-3",
          "and the numbering steps past one on disk as well")
    var placed = draft
    placed.folder = "Claude-Tas"
    store.shortcuts = [holder, placed]
    check(store.suggestedFolder(for: "Tas", of: placed.id) == "Claude-Tas",
          "a shortcut's own folder in the list is not taken from it")

    // Left on another's folder, a shortcut not created yet was found by the
    // folder alone and handed that one's app: it read as created, Open
    // started the other account's Claude, and Delete asked about a profile
    // that was not its own.
    let stuck = Shortcut(name: "Tas", folder: holder.folder, source: .own)
    store.shortcuts = [holder, stuck]
    let holderApp = Installer.searchDirectories[0].appending(path: "Holder.app")
    let holderResources = holderApp.appending(path: "Contents/Resources")
    try? fm.createDirectory(at: holderResources, withIntermediateDirectories: true)
    try? JSONEncoder().encode(GraftConfig(profileDir: holder.profileDir.path, sourceDir: nil))
        .write(to: holderResources.appending(path: "graft.json"))
    try? fm.createDirectory(at: holder.profileDir, withIntermediateDirectories: true)
    check(ProfileOpener.bundle(for: stuck).map { Graft.samePath($0, holderApp) } == true,
          "looked up without the list, a new shortcut on another's folder is handed that one's app")
    check(ProfileOpener.bundle(for: stuck, among: store.shortcuts) == nil
            && ProfileOpener.bundle(for: holder, among: store.shortcuts).map { Graft.samePath($0, holderApp) } == true,
          "looked up with it, it is not, and the other keeps its own")
    check(store.isDraft(stuck), "leaving it is Discard: what is in that folder is the other shortcut's")
    let adopter = Shortcut(name: "Adopter", folder: "Claude-Old", source: .own)
    store.shortcuts = [holder, adopter]
    check(!store.isDraft(adopter), "while one adopting a profile no other shortcut has still asks before it goes")

    let monitor = UsageMonitor()
    monitor.setEntriesForTesting([UsageMonitor.Entry(name: holder.name, profile: holder.profileDir,
                                                     usage: nil, isRunning: false, shortcut: holder.id)])
    check(monitor.entry(for: stuck.profileDir)?.shortcut == holder.id,
          "found by folder, its figures were the other account's")
    check(monitor.entry(for: stuck) == nil && monitor.entry(for: holder)?.shortcut == holder.id,
          "found by shortcut, it has none, and the other keeps its own")
    var moved = holder
    moved.folder = "Claude-Moved"
    check(monitor.entry(for: moved) == nil,
          "nor are the old folder's figures shown as a moved shortcut's own")

    // Named like the app another shortcut was created as, and on its folder,
    // a shortcut not created yet was handed that app by its name: Open,
    // Start Session and Delete all reached the other account.
    let namesake = Shortcut(name: holder.name, folder: holder.folder, source: .own)
    store.shortcuts = [holder, namesake]
    check(Installer.installedBundle(for: namesake, among: store.shortcuts) == nil,
          "a new shortcut named like another's app, on its folder, is not handed that app")
    check(store.isDraft(namesake), "so leaving it is Discard")
    Installer.uninstall(namesake, among: store.shortcuts)
    check(fm.fileExists(atPath: holderApp.path), "and discarding it leaves the other's app where it is")
    // Only a created shortcut owns an app, so one not created yet on the
    // folder does not hide the other's app once it is renamed in Finder.
    let holderRenamed = Installer.searchDirectories[0].appending(path: "Renamed Holder.app")
    try? fm.moveItem(at: holderApp, to: holderRenamed)
    check(Installer.installedBundle(for: holder, among: store.shortcuts).map { Graft.samePath($0, holderRenamed) } == true,
          "a created shortcut's app renamed in Finder is still found with a new shortcut on its folder")
    let collision = Shortcut(name: "Renamed Holder", source: .own)
    let created = try? Installer.install(collision, sourceDir: nil, among: [holder, collision])
    check(created == nil && Installer.describedProfile(of: holderRenamed).map { Graft.samePath($0, holder.profileDir) } == true,
          "a new shortcut cannot replace another shortcut's app under its Finder name")
    try? fm.moveItem(at: holderRenamed, to: holderApp)
    for leftover in [holderApp, holder.profileDir, spareFolder, spareNext] { try? fm.removeItem(at: leftover) }

    // Created as "Claude 2" on a folder of its own and renamed "Work"
    // without Update, a shortcut's app is still Claude 2.app. A new shortcut
    // called Claude 2 was written over it, and the first one lost its app.
    var work = Shortcut(name: "Claude 2", folder: "Claude-Work-Own", source: .own)
    let workApp = try? Installer.install(work, sourceDir: nil, among: [work])
    work.installedName = work.name
    work.name = "Work"
    store.shortcuts = [work]
    check(store.uniqueName() != "Claude 2", "a name another shortcut was created as is not offered")
    let latecomer = Shortcut(name: "Claude 2", source: .own)
    var nameRefusal: String?
    do { _ = try Installer.install(latecomer, sourceDir: nil, among: [work, latecomer]) }
    catch { nameRefusal = error.localizedDescription }
    check(nameRefusal?.contains("Work") == true && nameRefusal?.contains("Claude 2.app") == true,
          "and a new shortcut given it anyway is refused, told whose app it is")
    check(workApp.flatMap(Installer.describedProfile(of:)).map { Graft.samePath($0, work.profileDir) } == true,
          "so the first shortcut's app still opens its own folder")
    Installer.uninstall(work, among: [work])
    for leftover in [work.profileDir, latecomer.profileDir] { try? fm.removeItem(at: leftover) }

    // That overwrite left two shortcuts with one installed name. The one
    // whose app it is now can still be updated.
    var stale = Shortcut(name: "Old Owner", folder: "Claude-Old-Owner", source: .own)
    stale.installedName = "Claude 2"
    var owner = Shortcut(name: "Claude 2", folder: "Claude-Owner-Two", source: .own)
    let ownerApp = try? Installer.install(owner, sourceDir: nil, among: [stale, owner])
    owner.installedName = owner.name
    var recoloured = owner
    recoloured.iconPreset = .green
    var ownRefusal: String?
    do { _ = try Installer.install(recoloured, sourceDir: nil, replacing: owner, among: [stale, recoloured]) }
    catch { ownRefusal = error.localizedDescription }
    check(ownerApp != nil && ownRefusal == nil,
          "a shortcut sharing its installed name with a stale one can still update its own app (\(ownRefusal ?? ""))")
    Installer.uninstall(recoloured, among: [recoloured])
    for leftover in [owner.profileDir, stale.profileDir] { try? fm.removeItem(at: leftover) }

    // An app found by its name or its folder alone is not proof it is this
    // shortcut's. Here another shortcut's list entry has left the folder its
    // app still opens, so nothing listed claims that folder.
    var drifted = Shortcut(name: "Drift", folder: "Claude-Drift", source: .own)
    let driftedApp = try? Installer.install(drifted, sourceDir: nil, among: [drifted])
    drifted.installedName = drifted.name
    drifted.folder = "Claude-Drift-New"
    for (place, folder) in [("by its name", "Claude-Drift-2"), ("by the folder its app opens", "Claude-Drift")] {
        let newcomer = Shortcut(name: "Drift", folder: folder, source: .own)
        var refusal: String?
        do { _ = try Installer.install(newcomer, sourceDir: nil, among: [drifted, newcomer]) }
        catch { refusal = error.localizedDescription }
        check(refusal?.contains("Drift.app") == true
                && driftedApp.flatMap(Installer.describedProfile(of:)).map { $0.lastPathComponent == "Claude-Drift" } == true,
              "a new shortcut finding another's app \(place) is refused it, and the app still opens its folder")
        let list = [drifted, newcomer]
        check(ProfileOpener.bundle(for: newcomer, among: list) == nil
                && Installer.namedBundle(for: newcomer, among: list) == nil,
              "neither the folder scan nor the name fallback hands another shortcut's app to the newcomer \(place)")
    }
    if let driftedApp {
        let draft = Shortcut(name: "Drift", folder: "Claude-Drift-2", source: .own)
        let file = driftedApp.appending(path: "Contents/Resources/graft.json")
        try! Data("broken".utf8).write(to: file)
        check(!Installer.refreshConfig(for: draft, sourceDir: nil, among: [drifted, draft]),
              "a draft cannot repair a namesake's unreadable app onto its own folder")
        Installer.uninstall(draft, among: [drifted, draft])
        check(Installer.isGraftBundle(driftedApp), "discarding the draft leaves the unreadable app with its owner")
        try? fm.removeItem(at: driftedApp)
    }
    for folder in ["Claude-Drift", "Claude-Drift-New", "Claude-Drift-2"] {
        try? fm.removeItem(at: Graft.applicationSupport.appending(path: folder))
    }

    // A shortcut may not inherit from itself, directly or through a chain.
    var a = Shortcut(name: "A")
    var b = Shortcut(name: "B")
    b.source = .shortcut(a.id)
    a.source = .main
    store.shortcuts = [a, b]
    let options = store.availableSources(for: b)
    check(!options.contains(.shortcut(b.id)), "a shortcut is not offered itself as a source")

    a.source = .shortcut(b.id)
    store.shortcuts = [a, b]
    check(!store.availableSources(for: b).contains(.shortcut(a.id)),
          "nor one that would close a loop")
}

// MARK: - Running processes

section("Process helpers")

// runTool must not spin the caller's run loop. It is called from the main
// thread during a view update, and waitUntilExit there re-enters AppKit
// layout, which crashed the app when the status row asked whether Claude was
// running. Reaching these checks at all means the call returned on its own.
check(Graft.runTool("/usr/bin/true", []) == 0, "a tool that succeeds reports zero")
check(Graft.runTool("/usr/bin/false", []) != 0, "a tool that fails does not")
check(Graft.runTool("/nonexistent/tool", []) == -1, "a missing tool is reported, not fatal")
check(!Graft.isRunning(profile: support.appending(path: "Claude-NeverLaunched")),
      "an unused profile is not running")

// MARK: - Guarding against self-reference

section("Self-reference")

do {
    // A profile grafted from itself would stash every file it owns and leave
    // links pointing at their own empty names.
    let profile = makeProfile("Claude-Selfie", account: "AAAA", org: "ORG1", chats: ["1"])
    try! "kept".write(to: profile.appending(path: "window-state.json"), atomically: true, encoding: .utf8)

    Graft.graft(from: profile, into: profile)

    check(!Graft.isSymlink(profile.appending(path: "window-state.json")),
          "grafting a profile from itself changes nothing")
    check((try? String(contentsOf: profile.appending(path: "window-state.json"), encoding: .utf8)) == "kept",
          "and its own files are untouched")
    let store = profile.appending(path: "claude-code-sessions/AAAA/ORG1")
    check(fm.fileExists(atPath: store.appending(path: "local_1.json").path),
          "and its chats are still there")

    check(!Graft.relink(target: profile, at: profile), "relink refuses a link to itself")
    check(Graft.isDirectory(profile), "the folder survives that too")
}

do {
    let profile = makeProfile("Claude-Loop", account: "BBBB", org: "ORG2")
    var shortcut = Shortcut(name: "Loop", folder: "Claude-Loop", source: .own)
    shortcut.installedName = nil
    var thrown: Error?
    do { _ = try Installer.install(shortcut, sourceDir: profile) }
    catch { thrown = error }
    check(thrown != nil, "installing a shortcut sourced from its own profile is refused")
}

// MARK: - Folder names

section("Profile folder names")

check(Graft.validateFolder("Claude-Work") == nil, "an ordinary folder name is fine")
check(Graft.validateFolder("") != nil, "an empty one is not")
check(Graft.validateFolder("  ") != nil, "nor is whitespace")
check(Graft.validateFolder("../Claude") != nil, "nor one that climbs out")
check(Graft.validateFolder("a/b") != nil, "nor one with a separator")
check(Graft.validateFolder(".hidden") != nil, "nor a hidden name")
check(Graft.validateFolder("Claude") != nil, "Claude's own folder is refused")
check(Graft.validateFolder("ClaudeGraft") != nil, "and so is Graft's own")
check(Graft.validateFolder("claude") != nil, "Claude's folder is refused in any case, as the disk ignores it")
check(Graft.validateFolder("CLAUDEGRAFT") != nil, "and so is Graft's")
check(Graft.validateFolder("Claude-claude") == nil, "a name merely containing Claude is still fine")
check(Graft.validateFolder("Work\nFolder") != nil, "a control character cannot be part of a profile name")

do {
    let profile = support.appending(path: "Claude-Launch-Check")
    let outside = root.appending(path: "Other-App")
    let link = support.appending(path: "Claude-Linked-Profile")
    try! fm.createDirectory(at: outside, withIntermediateDirectories: true)
    try! fm.createSymbolicLink(at: link, withDestinationURL: outside)
    defer { try? fm.removeItem(at: link) }
    check(GraftConfig(profileDir: profile.path, sourceDir: Graft.mainProfile.path).validForShortcut,
          "a shortcut can still borrow from Claude's main profile")
    for unsafe in [outside.path, link.path, Graft.graftFolder.path, "relative", ""] {
        check(!GraftConfig(profileDir: unsafe).validForShortcut,
              "a shortcut cannot point at a redirected, reserved or unrelated profile")
    }
    check(!GraftConfig(profileDir: Graft.mainProfile.path).validForShortcut,
          "a stale shortcut cannot treat Claude's main profile as its own")
    let invalid = GraftConfig(profileDir: profile.path, sourceDir: outside.path)
    Graft.apply(invalid)
    check(!invalid.validForShortcut && !Graft.exists(profile),
          "a damaged shortcut source stops the pass before a new profile is created")
    let redirected = Shortcut(name: "Redirected", folder: link.lastPathComponent, source: .own)
    check((try? Installer.install(redirected, sourceDir: nil)) == nil,
          "installing a shortcut onto a folder link would open another profile and is refused")

    let source = support.appending(path: "Claude-Launch-Source")
    let file = root.appending(path: "launch-check.json")
    let config = GraftConfig(profileDir: profile.path, sourceDir: source.path)
    try! JSONEncoder().encode(config).write(to: file)
    check(config.isCurrent(at: file), "a launcher can use the same description after waiting for a lock")
    for path in [profile, source] {
        try! fm.createSymbolicLink(at: path, withDestinationURL: outside)
        check(!config.isCurrent(at: file), "redirecting \(path.lastPathComponent) invalidates a waiting launcher")
        try! fm.removeItem(at: path)
    }
    try! JSONEncoder().encode(GraftConfig(profileDir: profile.path)).write(to: file)
    check(!config.isCurrent(at: file), "changing the source cancels a launch with the old description")
    try! fm.removeItem(at: file)
    check(!config.isCurrent(at: file), "a deleted shortcut cannot recreate its profile after a wait")
}

do {
    var shortcut = Shortcut(name: "Escapee", folder: "../Escaped", source: .own)
    shortcut.installedName = nil
    var thrown: Error?
    do { _ = try Installer.install(shortcut, sourceDir: nil) } catch { thrown = error }
    check(thrown != nil, "a shortcut with a path for a folder cannot be installed")
    check(!fm.fileExists(atPath: support.appending(path: "../Escaped").path),
          "and nothing is created outside Application Support")
}

section("Custom base folders")

do {
    let saved = Graft.applicationSupportOverride
    Graft.applicationSupportOverride = root.appending(path: "custom-support")
    defer { Graft.applicationSupportOverride = saved }
    let base = root.appending(path: "New location")
    try fm.createDirectory(at: base, withIntermediateDirectories: false)
    let draft = Shortcut(name: "Travel", source: .own)
    let store = ShortcutStore()
    store.shortcuts = [draft]
    let original = store.shortcuts
    let alias = root.appending(path: "Linked location")
    try fm.createSymbolicLink(at: alias, withDestinationURL: base)
    for path in [alias, Graft.applicationSupport, Graft.graftFolder] {
        check((try? ProfileBase(choosing: path, owner: draft.id)) == nil,
              "neither a link nor a folder under Application Support is a custom base")
    }
    var target = draft
    let chosen = try ProfileBase(choosing: base, owner: draft.id)
    target.profileBase = chosen
    let profile = target.profileDir
    let config = GraftConfig(profileDir: profile.path)
    let borrower = GraftConfig(profileDir: draft.profileDir.path, sourceDir: profile.path)
    check(!config.validForShortcut && !borrower.validForShortcut,
          "a bundle alone cannot authorize a custom profile or source")
    try fm.createDirectory(at: profile, withIntermediateDirectories: false)
    check((try? Installer.install(target, sourceDir: nil)) == nil && Graft.isDirectory(profile),
          "a custom profile cannot adopt or remove an existing directory")
    try fm.removeItem(at: profile)
    let policy = chosen.url.appending(path: draft.folder + "-3p")
    check((try? chosen.create(policy)) == nil && !Graft.exists(policy),
          "a custom profile cannot be given the name of another profile's update folder")
    try fm.createSymbolicLink(at: policy, withDestinationURL: Graft.graftFolder)
    check((try? Installer.install(target, sourceDir: nil)) == nil && !Graft.exists(profile),
          "an existing update folder or link prevents custom profile creation")
    try fm.removeItem(at: policy)
    try ManualUpdates.setEnabled(true, profiles: [Graft.mainProfile])
    let refused = try? Installer.install(target, sourceDir: nil, replacing: draft, among: original) { publish in
        try publish()
        throw CocoaError(.fileWriteUnknown)
    }
    check(refused == nil && !Graft.exists(profile) && !Graft.exists(policy),
          "failed registration rolls back only the new empty profile and its policy")
    let bundle = try Installer.install(target, sourceDir: nil, replacing: draft, among: original) { publish in
        try store.recordInstallation(target, among: original, publish: publish)
    }
    guard let installed = store.shortcut(draft.id) else { throw CocoaError(.fileReadUnknown) }
    check(installed.profileBase == chosen && ShortcutStore().shortcut(draft.id)?.availableProfile == profile
            && !Graft.exists(draft.profileDir), "the selected base survives a reload without creating a default copy")
    check(config.validForShortcut && borrower.validForShortcut && Graft.shortcutProfiles().contains(profile),
          "a registered custom profile can launch, supply chats and receive session records")
    check((try? ProfileBase(choosing: profile, owner: UUID())) == nil,
          "a custom profile cannot be used as another profile's base")
    check(Graft.exists(policy.appending(path: "configLibrary/_meta.json")),
          "manual updates use the custom profile's own policy library")
    let moved = root.appending(path: "Original location")
    try fm.moveItem(at: chosen.url, to: moved)
    Graft.apply(config)
    try ManualUpdates.setEnabled(false, profiles: [Graft.mainProfile])
    try ManualUpdates.release(allBut: [Graft.mainProfile])
    try ManualUpdates.synchronize([Graft.mainProfile])
    check(try ManualUpdates.readState().changes.values.map(\.customBase) == [chosen],
          "an offline policy waits for its drive without blocking unrelated launches or settings")
    check(!config.validForShortcut && !borrower.validForShortcut && !Graft.exists(chosen.url)
            && (try? Installer.install(installed, sourceDir: nil, replacing: installed)) == nil,
          "an unplugged volume is not recreated by a launcher or update")
    try fm.createSymbolicLink(at: chosen.url, withDestinationURL: moved)
    check(!config.validForShortcut && installed.availableProfile == nil,
          "a redirected base is refused even when it leads to the original data")
    try fm.removeItem(at: chosen.url)
    try fm.moveItem(at: moved, to: chosen.url)
    try ManualUpdates.synchronize([profile])
    check(!Graft.exists(policy), "the pending update policy is restored after the drive returns")
    try ManualUpdates.setEnabled(true, profiles: [Graft.mainProfile, profile])
    let oldProfile = chosen.url.appending(path: "Saved profile")
    try fm.moveItem(at: profile, to: oldProfile)
    try fm.copyItem(at: oldProfile, to: profile)
    check(!config.validForShortcut && (try? ManualUpdates.library(for: profile)) == nil,
          "a substituted folder cannot borrow the old profile's receipt or settings")
    try fm.removeItem(at: profile)
    try fm.moveItem(at: oldProfile, to: profile)
    check(config.validForShortcut, "reconnecting the original folder restores access")
    let data = profile.appending(path: "keep-me")
    try Data("mine".utf8).write(to: data)
    check(store.delete(draft.id, deletingProfile: true) != nil && Graft.exists(bundle),
          "profile deletion outside Application Support is refused even by a direct request")
    check(store.delete(draft.id) == nil && !Graft.exists(bundle) && !config.validForShortcut,
          "removing the shortcut also revokes its launcher")
    try ManualUpdates.release(allBut: [Graft.mainProfile])
    check(Graft.exists(data) && !Graft.exists(policy), "the profile survives removal and only its update policy is undone")
} catch {
    check(false, "custom profile checks finish: \(error)")
}

// MARK: - Awkward names

section("Awkward names")

do {
    let shortcut = Shortcut(name: "Ben & Co <work>", folder: "Claude-Ben", source: .own)
    let bundle = try! Installer.install(shortcut, sourceDir: nil)
    let plist = try! String(contentsOf: bundle.appending(path: "Contents/Info.plist"), encoding: .utf8)
    check(!plist.contains("Ben & Co"), "an ampersand in a name is escaped")
    check(plist.contains("Ben &amp; Co &lt;work&gt;"), "and so are angle brackets")
    let parsed = (try? PropertyListSerialization.propertyList(
        from: Data(plist.utf8), options: [], format: nil)) as? [String: Any]
    check((parsed?["CFBundleName"] as? String) == "Ben & Co <work>",
          "the plist still reads back as the name typed")
}

// MARK: - Sharing a chat store

section("Chat store neighbours")

do {
    let store = ShortcutStore()
    let main = Shortcut(name: "From Main", folder: "Claude-A", source: .main)
    let alsoMain = Shortcut(name: "Also Main", folder: "Claude-B", source: .main)
    let alone = Shortcut(name: "Alone", folder: "Claude-C", source: .own)
    store.shortcuts = [main, alsoMain, alone]

    let neighbours = store.chatStoreNeighbours(of: main).map(\.name)
    check(neighbours.contains("Claude"), "the main profile counts as a neighbour")
    check(neighbours.contains("Also Main"), "so does another shortcut on the same source")
    check(!neighbours.contains("Alone"), "one with its own chats does not")
    check(!neighbours.contains("From Main"), "and neither does the shortcut itself")

    check(store.chatStoreNeighbours(of: alone).isEmpty, "a profile on its own has no neighbours")

    let chained = Shortcut(name: "Chained", folder: "Claude-D", source: .shortcut(main.id))
    store.shortcuts.append(chained)
    check(Graft.samePath(store.chatRoot(for: chained), Graft.mainProfile),
          "a chain of sources resolves to the profile at its end")
    check(store.chatStoreNeighbours(of: chained).map(\.name).contains("From Main"),
          "so everything along it shares the same store")

    // Claude's own profile has no shortcut to ask on its behalf, so nothing
    // ever asked: opening it while a shortcut grafted from it was running gave
    // no warning at all, which is the pairing this warning exists for.
    let fromMain = store.chatStoreNeighbours(of: nil).map(\.name)
    check(fromMain.contains("From Main") && fromMain.contains("Also Main"),
          "Claude's own profile can ask who else is on its chats")
    check(!fromMain.contains("Claude"),
          "without counting itself among them")
    check(!fromMain.contains("Alone"),
          "and a profile keeping its own chats is still nobody's neighbour")
}

// The wording is shared because three buttons say it, and only one of the
// three used to say anything at all.
do {
    check(ChatConflict.message(sharers: ["Claude 2"]).contains("Claude 2 is already open"),
          "one other instance reads as a sentence")
    check(ChatConflict.message(sharers: ["Claude 2", "Work"]).contains("Claude 2 and Work are"),
          "so does a pair")
    check(ChatConflict.message(sharers: ["A", "B", "C"]).contains("A, B and C are"),
          "and a list longer than that")
    check(ChatConflict.message(sharers: ["Claude 2"]).contains("can lose messages"),
          "and it says what is actually at stake, not just who is open")
}

// A profile that is already open is not about to be opened: pressing Open on
// it brings its own Claude forward, adds no second reader, and the Claude it
// brings forward has been on those chats all along.
do {
    check(ChatConflict.sharersToAskAbout(profileIsOpen: false,
                                         openNeighbours: ["Claude"]) == ["Claude"],
          "opening a profile onto chats something else is reading is worth asking about")
    check(ChatConflict.sharersToAskAbout(profileIsOpen: true,
                                         openNeighbours: ["Claude"]).isEmpty,
          "but a profile already open is only being brought forward, so nothing is asked")
    check(ChatConflict.sharersToAskAbout(profileIsOpen: false, openNeighbours: []).isEmpty,
          "and with nobody else on those chats there was never a question")
}

do {
    let store = ShortcutStore()
    let target = Shortcut(name: "Target", folder: "Claude-T", source: .own)
    let follower = Shortcut(name: "Follower", folder: "Claude-F", source: .shortcut(target.id))
    store.shortcuts = [target, follower]
    store.delete(target.id)
    check(store.shortcuts.first?.source == Shortcut.Source.own,
          "deleting a source leaves its followers on their own chats, not silently un-grafted")
}

// MARK: - Plan usage

section("Plan usage")

func writeUsage(_ profile: URL, _ samples: [(Double, Int, Int)]) {
    let payload: [String: Any] = [
        "version": 2,
        "samples": samples.map { ["t": $0.0, "org": "ORG1", "u": ["fh": $0.1, "sd": $0.2]] },
    ]
    let data = try! JSONSerialization.data(withJSONObject: payload)
    try! data.write(to: profile.appending(path: "plan-usage-history.json"))
}

/// Samples exactly as Claude writes them, for the ones `writeUsage` cannot
/// spell: a sample without `fh`, or one from another organization.
func writeSamples(_ profile: URL, _ samples: [[String: Any]]) {
    let payload: [String: Any] = ["version": 2, "samples": samples]
    try! JSONSerialization.data(withJSONObject: payload)
        .write(to: profile.appending(path: "plan-usage-history.json"))
}

do {
    let profile = makeProfile("Claude-Usage", account: "AAAA", org: "ORG1")
    check(Graft.usage(of: profile) == nil, "a profile with no history reports nothing")

    let now = Date().timeIntervalSince1970 * 1000
    writeUsage(profile, [(now - 60_000, 10, 20), (now, 45, 69)])
    let usage = Graft.usage(of: profile)
    check(usage?.fiveHour == 45, "the newest five-hour figure is the one reported")
    check(usage?.week == 69, "and so is the weekly one")
    check(usage?.organization == "ORG1", "the organization comes through")
    check(usage?.isStale == false, "a fresh sample is not stale")

    writeUsage(profile, [(now - 6 * 60 * 60 * 1000, 90, 90)])
    check(Graft.usage(of: profile)?.isStale == true,
          "a sample older than the five-hour window is stale")

    // What an account with no five-hour limit has written since November 2026,
    // after complete samples from before: `{"sd": 94}`, with no `fh` at all.
    let hour = 3_600_000.0
    writeSamples(profile, [["t": now - 8 * 24 * hour, "org": "ORG1", "u": ["fh": 50, "sd": 55]],
                           ["t": now - 2 * hour, "org": "ORG1", "u": ["sd": 93]],
                           ["t": now, "org": "ORG1", "u": ["sd": 94]]])
    let unlimited = Graft.usage(of: profile)
    check(unlimited.map { $0.fiveHour == nil } == true,
          "an account that has stopped writing the five-hour figure has no five-hour limit")
    check(unlimited.map { $0.week == 94 && !$0.isStale && $0.fiveHourReset == nil } == true,
          "and its newest weekly figure is the one reported, with no five-hour reset to count down to")
    check(unlimited?.headline == Graft.Usage.Headline(percent: 94, isWeekly: true),
          "and its week is the figure it gives the menu bar")

    writeSamples(profile, [["t": now, "org": "ORG1", "u": ["sd": 3]]])
    check(Graft.usage(of: profile).map { $0.fiveHour == nil && $0.week == 3 } == true,
          "so has an account whose whole history is without it")

    writeUsage(profile, [(now - hour, 0, 40), (now, 0, 41)])
    check(Graft.usage(of: profile)?.fiveHour == 0,
          "a limited account with nothing spent reads zero, keeping its limit")
    check(Graft.usage(of: profile)?.headline == Graft.Usage.Headline(percent: 0, isWeekly: false),
          "and still gives the menu bar its five-hour figure")

    writeSamples(profile, [["t": now - 2 * hour, "org": "ORG1", "u": ["fh": 30, "sd": 40]],
                           ["t": now - hour, "org": "ORG1", "u": ["fh": 35, "sd": 41]],
                           ["t": now, "org": "ORG1", "u": ["sd": 42]]])
    let gap = Graft.usage(of: profile)
    check(gap?.fiveHour == 35 && gap?.week == 41,
          "a limited account's sample without the figure is a gap, and the last complete one stands")
    check(gap.map { abs($0.sampled.timeIntervalSince1970 * 1000 - (now - hour)) < 1 } == true,
          "dated by when that one was taken")

    writeSamples(profile, [["t": now - 3 * hour, "org": "ORG1", "u": ["fh": 30, "sd": 40]],
                           ["t": now - hour, "org": "ORG1", "u": ["sd": 41]],
                           ["t": now, "org": "ORG1", "u": ["sd": 42]]])
    check(Graft.usage(of: profile)?.fiveHour == 30,
          "nor do two such samples end the limit while the figure was written in the five hours before")

    writeSamples(profile, [["t": now - 30 * hour, "org": "ORG1", "u": ["fh": 20, "sd": 40]],
                           ["t": now, "org": "ORG1", "u": ["sd": 42]]])
    check(Graft.usage(of: profile)?.fiveHour == 20,
          "and one on its own after a long silence is not enough to call the limit gone")

    writeSamples(profile, [["t": now - 2 * hour, "org": "ORG2", "u": ["fh": 60, "sd": 70]],
                           ["t": now - hour, "org": "ORG1", "u": ["sd": 20]],
                           ["t": now, "org": "ORG1", "u": ["sd": 21]]])
    check(Graft.usage(of: profile).map { $0.fiveHour == nil && $0.week == 21 && $0.organization == "ORG1" } == true,
          "an account signed in after a limited one is judged by its own samples alone")

    writeSamples(profile, [["t": now - 2 * hour, "org": "ORG1", "u": ["sd": 20]],
                           ["t": now - hour, "org": "ORG2", "u": ["fh": 60, "sd": 70]],
                           ["t": now, "org": "ORG1", "u": ["sd": 21]]])
    check(Graft.usage(of: profile).map { $0.fiveHour == nil && $0.organization == "ORG1" } == true,
          "including when the other account's sample comes between its own")

    try! Data("not json".utf8).write(to: profile.appending(path: "plan-usage-history.json"))
    check(Graft.usage(of: profile) == nil, "a corrupt history is ignored rather than fatal")

    // The parse is cached against the file's stamp and size; a later write has
    // to be picked up rather than served from that cache.
    writeUsage(profile, [(now, 1, 2)])
    check(Graft.usage(of: profile)?.fiveHour == 1, "a rewritten history is re-read")
    writeUsage(profile, [(now, 3, 4)])
    check(Graft.usage(of: profile)?.fiveHour == 3, "and re-read again when it changes")

    let empty: [String: Any] = ["version": 2, "samples": []]
    try! JSONSerialization.data(withJSONObject: empty)
        .write(to: profile.appending(path: "plan-usage-history.json"))
    check(Graft.usage(of: profile) == nil, "so is an empty one")
}

do {
    // The usage file belongs to one account and must never be linked away.
    check(!Graft.sharedItems.contains("plan-usage-history.json"),
          "usage history is not one of the shared files")
}

section("Command output")

check(Graft.output("/bin/echo", ["hello"]).trimmingCharacters(in: .whitespacesAndNewlines) == "hello",
      "output is captured")
check(Graft.output("/nonexistent/tool", []).isEmpty, "a missing tool yields nothing")

// MARK: - What the menu bar reports

section("Usage monitor")

/// Spins the run loop until the monitor has published, or gives up.
func settle(_ monitor: UsageMonitor, expecting count: Int) {
    let deadline = Date().addingTimeInterval(5)
    while monitor.entries.count != count, Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
}

do {
    let now = Date().timeIntervalSince1970 * 1000
    _ = makeProfile("Claude", account: "MAIN", org: "ORGM")
    writeUsage(support.appending(path: "Claude"), [(now, 12, 34)])

    let listed = makeProfile("Claude-Listed", account: "AAAA", org: "ORG1")
    writeUsage(listed, [(now, 77, 88)])
    _ = makeProfile("Claude-Draft", account: "BBBB", org: "ORG2")

    let store = ShortcutStore()
    var installed = Shortcut(name: "Listed", folder: "Claude-Listed", source: .main)
    installed.installedName = "Listed"
    let draft = Shortcut(name: "Draft", folder: "Claude-Draft", source: .main)
    store.shortcuts = [installed, draft]

    let monitor = UsageMonitor()
    monitor.refresh(store)
    settle(monitor, expecting: 2)

    check(monitor.entries.count == 2, "the main profile and each created shortcut are listed")
    check(monitor.entries.first?.name == "Claude", "the main profile comes first")
    check(!monitor.entries.contains { $0.name == "Draft" }, "a draft shortcut is not listed")
    check(monitor.entries.last?.usage?.fiveHour == 77, "each entry carries its own figures")
    check(monitor.entries.first?.shortcut == nil, "the main profile has no shortcut behind it")
    // Whether a Claude is open on the main profile is a fact about this machine
    // rather than about the fixture: that instance is recognised by carrying no
    // profile flag at all, which no temporary directory can redirect. The
    // figures this refresh read off disk are replayed with nothing open, since
    // which account is open has a section of its own below.
    monitor.setEntriesForTesting(monitor.entries.map {
        var settled = $0
        settled.isRunning = false
        return settled
    })
    check(monitor.headline?.percent == 77, "the headline comes from the figures a refresh read off disk")

    // One account, one figure. The two windows used to read the history file
    // for themselves while the menu bar showed what the endpoint had just said,
    // and the file is only written while that Claude runs — so a profile left
    // closed for days had the window reporting a week that had since reset,
    // beside a bar reporting the week actually in progress.
    check(monitor.entry(for: listed)?.usage?.fiveHour == 77,
          "the monitor answers for one profile by path")
    check(monitor.entry(for: support.appending(path: "Claude-Absent")) == nil,
          "and says nothing about a profile it does not carry")

    let views = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Sources/App")
    for view in ["ShortcutDetail.swift", "MainProfileDetail.swift"] {
        let source = (try? String(contentsOf: views.appending(path: view), encoding: .utf8)) ?? ""
        check(source.contains("UsageMonitor"),
              "\(view) is fed by the monitor the menu bar reads")
        check(!source.contains("Graft.usage("),
              "\(view) does not go back to the history file behind it")
        check(source.contains("usage.invalidate("),
              "\(view) drops the reading its own Start Session has just made wrong")
        check(source.contains("plan?.mayStartSession"),
              "\(view) offers no Start Session to an account with no five-hour window to open")
    }

    // A figure says when it was taken and where from. The profile's own
    // record was written at `now`, and that is the time the row reports —
    // not the moment the pass happened to run.
    if let entry = monitor.entry(for: listed), let refreshed = entry.refreshed {
        check(abs(refreshed.timeIntervalSince1970 * 1000 - now) < 1000 && !entry.isLive,
              "a figure read off the profile's own record is dated by that record")
        check(entry.freshness(now: refreshed.addingTimeInterval(600)).contains("own record"),
              "and the row says it came from the profile rather than from Anthropic")
    } else {
        check(false, "a figure read off the profile's own record is dated by that record")
    }
    var current = UsageMonitor.Entry(name: "Live", profile: listed, usage: nil, isRunning: false)
    current.isLive = true
    current.refreshed = Date()
    check(current.freshness() == L10n.format("Updated %@ from Anthropic", L10n.text("just now")),
          "a live figure taken a moment ago says so")
    check(UsageMonitor.Entry(name: "None", profile: listed, usage: nil, isRunning: false).freshness()
            == L10n.text("Not refreshed yet"),
          "and an account nobody has answered for yet says that instead of a time")

    let rows = (try? String(contentsOf: views.appending(path: "MenuBarContent.swift"), encoding: .utf8)) ?? ""
    let summary = (try? String(contentsOf: views.appending(path: "ShortcutDetail.swift"), encoding: .utf8)) ?? ""
    check(rows.contains("AccountFoot(entry: entry, account: entry.key, name: entry.name, refresh: refresh)")
            && rows.contains("AccountFoot(entry: entry, account: account.id, name: name, refresh: refresh)")
            && summary.contains("UsageFreshness(entry: entry, refresh: refresh)"),
          "every account in the dropdown and the window says when its figure was taken and offers a refresh")
    let bar = rows.components(separatedBy: "struct UsageBar").dropFirst().first?
        .components(separatedBy: "struct UsageFreshness").first ?? ""
    check(bar.contains("TimelineView") && bar.contains("from: context.date"),
          "a reset countdown keeps counting even when the figure behind it has not changed")

    // A stale figure says nothing about the window that is running now.
    writeUsage(listed, [(now - 8 * 60 * 60 * 1000, 99, 99)])
    let second = UsageMonitor()
    second.refresh(store)
    settle(second, expecting: 2)
    check(second.headline?.percent == 12, "a stale figure is left out of the headline")
}

do {
    // An account with no five-hour limit, in the shape its own record has had
    // since November 2026.
    let now = Date().timeIntervalSince1970 * 1000
    let unlimited = makeProfile("Claude-Unlimited", account: "CCCC", org: "ORG3")
    writeSamples(unlimited, [["t": now - 60_000, "org": "ORG3", "u": ["sd": 93]],
                             ["t": now, "org": "ORG3", "u": ["sd": 94]]])
    let store = ShortcutStore()
    var shortcut = Shortcut(name: "Unlimited", folder: "Claude-Unlimited", source: .main)
    shortcut.installedName = "Unlimited"
    store.shortcuts = [shortcut]

    let monitor = UsageMonitor()
    monitor.refresh(store)
    settle(monitor, expecting: 2)
    let entry = monitor.entry(for: unlimited)
    check(entry?.usage.map { $0.fiveHour == nil && $0.week == 94 } == true,
          "the monitor carries an account's missing five-hour limit through from its record")
    check(entry?.mayStartSession == false,
          "and offers that account no session, since there is no window for one to open")
    check(UsageMonitor.Entry(name: "New", profile: unlimited, usage: nil, isRunning: false).mayStartSession,
          "while an account nobody has answered for yet keeps the button")

    let status = (try? Data(contentsOf: UsageMonitor.statusFile))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    let row = (status?["profiles"] as? [[String: Any]])?.first { $0["name"] as? String == "Unlimited" }
    check(row?["noFiveHourLimit"] as? Bool == true && row?["fiveHour"] == nil && row?["week"] as? Int == 94,
          "the status file says the account has no five-hour limit rather than recording a zero")
}

section("Preferences")

do {
    let suite = UserDefaults(suiteName: "graft.tests.\(UUID().uuidString)")!
    let settings = AppSettings(defaults: suite)
    check(settings.showInMenuBar, "the menu bar item is on by default")

    settings.showInMenuBar = false
    let reopened = AppSettings(defaults: suite)
    check(!reopened.showInMenuBar, "and turning it off survives a restart")

    // Every machine this lands on arrives by updating, with no key written
    // for a setting that did not exist yet. Those must go on updating exactly
    // as they did, so an absent key has to read as no hold.
    check(!reopened.holdUpdates, "Graft's own updates are not held unless somebody holds them")
    reopened.holdUpdates = true
    check(AppSettings(defaults: suite).holdUpdates, "and a hold survives a restart")
    reopened.holdUpdates = false
    check(!AppSettings(defaults: suite).holdUpdates, "as does letting go of it")

    check(reopened.usageByAccount, "the dropdown lists usage by account unless somebody chooses otherwise")
    reopened.usageByAccount = false
    check(!AppSettings(defaults: suite).usageByAccount, "and listing it by Claude survives a restart")
    reopened.usageByAccount = true
    check(AppSettings(defaults: suite).usageByAccount, "as does going back")

    // The name widens the item, and a full bar drops an item rather than
    // squeezing it, so an update must not turn it on for anybody.
    check(!reopened.showFrontName, "the Claude in front is not named unless somebody asks for it")
    reopened.showFrontName = true
    check(AppSettings(defaults: suite).showFrontName, "and asking for it survives a restart")
    // The icon is the other way round, and an update has no key for it either.
    check(reopened.showFrontIcon, "the icon of the Claude in front is shown unless somebody turns it off")
    reopened.showFrontIcon = false
    check(!AppSettings(defaults: suite).showFrontIcon, "and turning it off survives a restart")
    check(reopened.showChatTitle, "the conversation's title runs across the bar unless somebody turns it off")
    reopened.showChatTitle = false
    check(!AppSettings(defaults: suite).showChatTitle, "and turning that off survives a restart")

    check(UpdatePolicy.sparkleChecksOnItsOwn(holding: false),
          "without a hold, Sparkle's schedule finds and installs updates as it always has")
    check(!UpdatePolicy.sparkleChecksOnItsOwn(holding: true),
          "with one, Sparkle's schedule is off, since it downloads whatever it finds")
    check(UpdatePolicy.showsInStatusItem(holding: true, available: "9.9.9"),
          "a held update shows on the status item")
    check(!UpdatePolicy.showsInStatusItem(holding: false, available: "9.9.9"),
          "an update about to install itself does not flicker the icon")
    check(!UpdatePolicy.showsInStatusItem(holding: true, available: nil),
          "and a hold with nothing waiting leaves the icon alone")
}

// MARK: - When the windows reset

section("Reset times")

do {
    let profile = makeProfile("Claude-Resets", account: "AAAA", org: "ORG1")
    let now = Date().timeIntervalSince1970 * 1000
    let hour = 3_600_000.0

    // Opened two hours ago: three of the five hours left.
    writeUsage(profile, [(now - 3 * hour, 0, 40), (now - 2 * hour, 5, 41), (now, 30, 45)])
    let usage = Graft.usage(of: profile)
    let remaining = usage?.fiveHourReset?.timeIntervalSinceNow ?? 0
    check(remaining > 2.9 * 3600 && remaining < 3.1 * 3600,
          "the five-hour window closes five hours after it opened")

    writeUsage(profile, [(now - hour, 0, 40), (now, 0, 40)])
    check(Graft.usage(of: profile)?.fiveHourReset == nil,
          "nothing to report when no window is open")

    // A history that starts partway through a window cannot say when it began.
    writeUsage(profile, [(now - hour, 20, 40), (now, 25, 41)])
    check(Graft.usage(of: profile)?.fiveHourReset == nil,
          "nor when the history never saw the window open")

    // Read as zero, a sample without the figure looked like the window closing
    // and the next one like it opening again, an hour and a half late.
    writeSamples(profile, [["t": now - 3 * hour, "org": "ORG1", "u": ["fh": 0, "sd": 40]],
                           ["t": now - 2 * hour, "org": "ORG1", "u": ["fh": 5, "sd": 41]],
                           ["t": now - hour, "org": "ORG1", "u": ["sd": 42]],
                           ["t": now - 0.5 * hour, "org": "ORG1", "u": ["fh": 30, "sd": 45]]])
    let across = Graft.usage(of: profile)?.fiveHourReset?.timeIntervalSinceNow ?? 0
    check(across > 2.9 * 3600 && across < 3.1 * 3600,
          "a sample without the five-hour figure does not move when a limited account's window closes")

    // Weekly resets roll forward across stretches Claude was not running.
    let day = 24 * hour
    writeUsage(profile, [(now - 20 * day, 0, 60), (now - 19.9 * day, 0, 2), (now, 10, 30)])
    let week = Graft.usage(of: profile)?.weekReset
    check(week != nil, "a weekly reset seen once gives the next one")
    check(week.map { $0 > Date() } == true, "and it is always in the future")
    check(week.map { $0.timeIntervalSinceNow < 7 * 24 * 3600 } == true,
          "within one cycle, however long ago it was seen")

    writeSamples(profile, [["t": now - 20 * day, "org": "ORG1", "u": ["fh": 0, "sd": 60]],
                           ["t": now - 19.9 * day, "org": "ORG1", "u": ["sd": 2]],
                           ["t": now, "org": "ORG1", "u": ["sd": 30]]])
    let unlimited = Graft.usage(of: profile)
    check(unlimited.map { $0.fiveHour == nil && $0.weekReset.map { $0 > Date() } == true } == true,
          "an account with no five-hour limit still has its weekly reset worked out")

    // One Claude moved between two organizations of its login writes samples
    // of both into one history.
    writeSamples(profile, [["t": now - 4 * hour, "org": "ORG1", "u": ["fh": 20, "sd": 40]],
                           ["t": now - 2 * hour, "org": "ORG2", "u": ["fh": 0, "sd": 3]],
                           ["t": now, "org": "ORG1", "u": ["fh": 30, "sd": 41]]])
    let moved = Graft.usage(of: profile)
    check(moved?.fiveHour == 30 && moved?.fiveHourReset == nil,
          "an idle sample from the other organization is not this one's window opening")
    check(moved?.weekReset == nil,
          "nor is the other organization's emptier week this one's week starting again")
}

section("Countdown wording")

do {
    let now = Date()
    func text(_ seconds: TimeInterval) -> String? {
        Graft.countdown(to: now.addingTimeInterval(seconds), from: now)
    }
    check(text(2 * 86_400 + 3 * 3_600 + 40 * 60) == "2d 3h 40m", "days, hours and minutes together")
    check(text(3 * 3_600 + 40 * 60) == "3h 40m", "hours and minutes once a day is gone")
    check(text(40 * 60) == "40m", "minutes alone under the hour")
    check(text(20) == "1m", "the last seconds round up rather than reading zero")
    check(text(-60) == nil, "a time already past reads as nothing")
}

// MARK: - The live usage endpoint

section("Usage endpoint")

do {
    let body: [String: Any] = [
        "five_hour": ["utilization": 42, "resets_at": "2026-08-24T09:30:00Z"],
        "seven_day": ["utilization": 71.4, "resets_at": "2026-08-25T22:51:00.000Z"],
        "limits": [[
            "kind": "weekly_scoped",
            "percent": 37.6,
            "resets_at": "2026-08-26T22:51:00.000Z",
            "scope": ["model": ["display_name": "Fable"]],
        ]],
        "subscription_type": "max",
    ]
    let reading = UsageAPI.reading(from: body)
    check(reading?.fiveHour == 42, "the five-hour figure is read")
    check(reading?.week == 71, "a fractional weekly figure rounds")
    check(reading?.fable == 38, "the Fable weekly figure is read")
    check(reading?.plan == "Max", "the plan name is tidied up")
    check(reading?.fiveHourReset != nil, "a plain ISO reset time parses")
    check(reading?.weekReset != nil, "and so does one with fractional seconds")
    check(reading?.fableReset != nil, "the Fable reset comes from its scoped window")
    let onClaudeAI = UsageAPI.reading(from: [
        "five_hour": ["utilization": 12, "resets_at": "2026-08-20T22:51:00Z"],
        "seven_day": ["utilization": 40, "resets_at": "2026-08-25T22:51:00.000Z"],
        "seven_day_opus": NSNull(),
        "extra_usage": NSNull(),
        "limits": [[
            "kind": "weekly_scoped", "group": "model", "percent": 68, "severity": "ok",
            "resets_at": "2026-08-26T22:51:00.000Z",
            "scope": ["model": ["display_name": "Claude Fable 5"], "surface": NSNull()],
        ]],
    ])
    check(onClaudeAI?.fiveHour == 12 && onClaudeAI?.week == 40 && onClaudeAI?.fable == 68 && onClaudeAI?.plan == nil,
          "claude.ai's own usage answer reads the same way, each model's week included")
    let whose = UsageAPI.identity(from: ["account": ["uuid": "a-1", "email": "one@example.com"],
                                         "organization": ["uuid": "o-1"]])
    check(whose?.account == "a-1" && whose?.address == "one@example.com",
          "a login's own answer says whose it is and the address it signs in with")
    check(UsageAPI.identity(from: ["account": ["uuid": "a-1", "email_address": "one@example.com"]])?.address
            == "one@example.com", "under either name the service gives the address")
    check(UsageAPI.identity(from: ["account": ["uuid": "a-1"]]) == nil,
          "and an answer with no address names nobody")

    let inferenceOnly = PoolAccount(id: "account:a-1", accountUuid: "a-1", email: "one@example.com",
                                    organizationName: nil, scopes: ["user:inference"],
                                    expires: Date().addingTimeInterval(3e7), added: Date(), sealed: "")
    var profileOnly = inferenceOnly
    profileOnly.scopes = [ClaudeCredentials.usageScope]
    check(inferenceOnly.permitsInference && !profileOnly.permitsInference,
          "a saved account with only profile access cannot lend or start a session")
    let sameSignIn = ArtifactAccount(id: UUID(), email: "one@example.com", accountUuid: "a-1", org: "o-1",
                                     organizations: [ArtifactOrganization(id: "o-1", name: "One"),
                                                     ArtifactOrganization(id: "O-2", name: "Two")])
    let otherSignIn = ArtifactAccount(id: UUID(), email: "two@example.com", accountUuid: "a-2", org: "o-9")
    let route = WebUsage.route(for: inferenceOnly, among: [otherSignIn, sameSignIn])
    check(route?.signIn == sameSignIn.id && route?.organization == "o-1",
          "an account's figures are asked through the claude.ai sign-in of that same account, about the organization it is on")
    var inOrganization = inferenceOnly
    inOrganization.organizationUuid = "o-2"
    check(WebUsage.route(for: inOrganization, among: [sameSignIn])?.organization == "O-2",
          "a login made in one organization is asked about that one, as the sign-in names it")
    inOrganization.organizationUuid = "o-7"
    check(WebUsage.route(for: inOrganization, among: [sameSignIn]) == nil,
          "and not at all where the sign-in cannot see that organization")
    check(WebUsage.route(for: inferenceOnly, among: [otherSignIn]) == nil,
          "an account with no claude.ai sign-in of its own here is asked nothing")
    check(WebUsage.path(organization: "o-1") == "/api/organizations/o-1/usage?skip_spend=1",
          "the figures are asked for without the spending the usage page also draws")
    let asked = Date()
    check(WebUsage.mayAsk(last: nil, pressed: false, now: asked)
            && !WebUsage.mayAsk(last: asked.addingTimeInterval(-60), pressed: false, now: asked)
            && WebUsage.mayAsk(last: asked.addingTimeInterval(-60), pressed: true, now: asked)
            && !WebUsage.mayAsk(last: asked.addingTimeInterval(-10), pressed: true, now: asked),
          "claude.ai is asked once on opening the dropdown and again after five minutes, or half a minute for a press")
    let alternateFable = UsageAPI.reading(from: [
        "five_hour": ["utilization": 1],
        "limits": [[
            "kind": "weekly_scoped",
            "percent": NSNull(),
            "utilization": 12.4,
            "scope": ["model": ["display_name": "Fable"]],
        ]],
    ])
    check(alternateFable?.fable == 12,
          "the Fable window accepts the same utilization spelling as other windows")

    // Reset times come from the service rather than being worked out, which is
    // the whole point of preferring it over the file on disk.
    let expected = ISO8601DateFormatter().date(from: "2026-08-24T09:30:00Z")
    check(reading?.fiveHourReset == expected, "the reset time is exactly what was sent")

    // The answer an account with no five-hour limit gets since November 2026.
    let weekOnly = UsageAPI.reading(from: [
        "five_hour": NSNull(),
        "seven_day": ["utilization": 94, "resets_at": "2026-11-09T18:00:00.000Z"],
        "subscription_type": "max",
    ])
    check(weekOnly?.week == 94 && weekOnly?.weekReset != nil, "an answer without the five-hour window is still read")
    check(weekOnly.map { $0.fiveHour == nil && $0.fiveHourReset == nil } == true,
          "as an account with no five-hour limit, not one with nothing used")
    check(UsageAPI.reading(from: ["seven_day": ["utilization": 10]]).map { $0.fiveHour == nil } == true,
          "and so is one that leaves the key out altogether")
    let idle = UsageAPI.reading(from: ["five_hour": ["utilization": 0, "resets_at": NSNull()],
                                       "seven_day": ["utilization": 12]])
    check(idle?.fiveHour == 0 && idle?.fiveHourReset == nil,
          "a limited account's idle window reads as nothing used, and the limit stays")
    check(UsageAPI.reading(from: ["five_hour": ["utilization": NSNull()], "seven_day": ["utilization": 12]]) == nil,
          "a five-hour window that cannot be read is refused rather than taken for no limit")
    check(UsageAPI.reading(from: ["five_hour": "none", "seven_day": ["utilization": 12]]) == nil,
          "and so is anything else under that key")
    check(UsageAPI.reading(from: ["five_hour": NSNull()]) == nil, "an answer with neither window is refused")
    check(UsageAPI.reading(from: [:]) == nil, "and so is an empty one")
    for invalid in [true, -1, Double.infinity, Double.nan, 1e100] as [Any] {
        check(UsageAPI.reading(from: ["five_hour": ["utilization": invalid]]) == nil,
              "a boolean, negative or unrepresentable usage value is not a percentage")
    }
    check(UsageAPI.reading(from: ["five_hour": ["utilization": 10], "seven_day": ["utilization": "x"]]) == nil,
          "a broken weekly window is not mistaken for a fresh allowance")
    let badReset = UsageAPI.reading(from: ["five_hour": ["utilization": 12.5, "resets_at": 1e100]])
    check(badReset?.fiveHour == 13 && badReset?.fiveHourReset == nil,
          "an impossible reset time leaves the rounded percentage intact")

    let epoch: [String: Any] = ["five_hour": ["utilization": 5, "resets_at": 1_800_000_000]]
    check(UsageAPI.reading(from: epoch)?.fiveHourReset != nil, "epoch seconds parse too")

    let missingWeek: [String: Any] = ["five_hour": ["utilization": 5]]
    check(UsageAPI.reading(from: missingWeek)?.week == 0,
          "a missing weekly window reads as nothing used, not as a failure")
    check(UsageAPI.reading(from: missingWeek)?.fable == nil,
          "an account without a Fable limit does not grow a made-up one")
}

section("Borrowed credentials")

do {
    // The endpoint is Anthropic's own; a token must never go anywhere else.
    check(UsageAPI.endpoint.host == "api.anthropic.com", "usage is read from Anthropic")
    check(UsageAPI.endpoint.scheme == "https", "over https")

    // The shared session's cache keeps each request beside its answer, its
    // Authorization header included, in a file anyone running as the person
    // can read, so a borrowed token never goes near it.
    check(UsageAPI.session.configuration.urlCache == nil
            && UsageAPI.session.configuration.requestCachePolicy == .reloadIgnoringLocalCacheData,
          "a borrowed token goes out through a session that writes nothing down")
    check(UsageAPI.session.configuration.httpCookieStorage == nil && UsageAPI.session.configuration.urlCredentialStorage == nil,
          "one account's requests cannot supply cookies or credentials to the next")
    let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let sourceFiles = (fm.enumerator(at: repoRoot.appending(path: "Sources"), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL } ?? []).filter { $0.pathExtension == "swift" }
    let usingShared = sourceFiles.filter {
        (try? String(contentsOf: $0, encoding: .utf8))?.contains("URLSession.shared") == true
    }
    check(sourceFiles.count > 10 && usingShared.isEmpty,
          "nothing in the app sends a request through the shared session and its cache")
    // On macOS 27 listing or removing WebKit stores crashes a process in which
    // no store has done any work yet, and launch lists them before any page
    // exists: every pane that reaches claude.ai took Graft down on opening.
    let storeCalls = sourceFiles.map { url -> (String, String) in
        (url.lastPathComponent, (try? String(contentsOf: url, encoding: .utf8)) ?? "")
    }.filter { $0.1.contains("WKWebsiteDataStore.fetchAllDataStoreIdentifiers")
        || $0.1.contains("WKWebsiteDataStore.remove(forIdentifier")
        || $0.1.contains("WKWebsiteDataStore.allDataStoreIdentifiers") }
    check(storeCalls.map(\.0) == ["ArtifactCenter.swift"]
            && storeCalls.allSatisfy { $0.1.components(separatedBy: "await prepareStores()").count == 3 }
            && !storeCalls.contains { $0.1.contains("await WKWebsiteDataStore.") },
          "WebKit is made ready before a store is listed or removed, in the one place that does either")
    let launch = (try? String(contentsOf: repoRoot.appending(path: "Sources/App/ClaudeGraftApp.swift"),
                              encoding: .utf8)) ?? ""
    check(launch.contains("URLCache.shared.removeAllCachedResponses()"),
          "and a launch empties that cache, so a token an older version left in it goes")

    // A profile with no cached login yields nothing rather than throwing.
    let bare = makeProfile("Claude-NoLogin", account: "AAAA")
    check((try? ClaudeCredentials.token(for: bare, prompting: .no)) ?? nil == nil,
          "a profile with no stored login has no token")

    // Claude renames a new config over the old, and a read landing between
    // the two sees a file that is there and will not parse.
    let midWrite = makeProfile("Claude-MidWrite", account: "AAAA")
    try? Data(#"{"oauth:tokenCacheV2": "djEw"#.utf8).write(to: midWrite.appending(path: "config.json"))
    var caught: Error?
    do { _ = try ClaudeCredentials.tokens(for: midWrite, prompting: .no) } catch { caught = error }
    check(caught as? ClaudeCredentials.Failure == .configUnreadable,
          "a config caught mid-write is a read to try again, not a profile with no login")

    // Starting a session goes to Anthropic, per profile, with a real model id.
    check(SessionStarter.endpoint.host == "api.anthropic.com", "sessions start against Anthropic")
    check(SessionStarter.endpoint.scheme == "https", "over https as well")
    check(SessionStarter.model.hasPrefix("claude-haiku"), "and on Haiku, the cheapest way to open a window")

    check(SessionStarter.start(profile: bare, interactive: false) != nil,
          "a profile with no login cannot start a session")

    // The two scopes are asked for separately: reading usage needs one, sending
    // a message needs the other.
    check(ClaudeCredentials.usageScope != ClaudeCredentials.inferenceScope,
          "reading usage and running the model are different permissions")
}

// MARK: - Localization follows macOS

section("Localization")

do {
    let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    func catalog(_ language: String) -> [String: String] {
        let file = repo.appending(path: "Resources/\(language).lproj/Localizable.strings")
        guard let data = try? Data(contentsOf: file),
              let strings = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: String]
        else { return [:] }
        return strings
    }

    let english = catalog("en")
    let russian = catalog("ru")
    check(!english.isEmpty && !russian.isEmpty, "the app carries English and Russian catalogs")
    check(Set(english.keys) == Set(russian.keys), "both catalogs cover the same strings")
    check(russian["New Shortcut"] == "Новый ярлык", "the Russian catalog is actually translated")
    let rebasedKeys = ["Claude Desktop is updating", "Claude Desktop %@ is available",
                       "Preparing the update…", "%@ · Up to date",
                       "Check for Claude Updates", "Check for Claude Graft Updates",
                       "Checking for Claude Graft Updates…", "Update Claude Desktop manually",
                       "Update Claude…", "Update Claude Desktop?", "Quit All Claude & Update",
                       "Chats found elsewhere", "Merge Them Here", "Copy Them Here",
                       "Open Without Them", "Do Not Show Again", "Leave Closed", "Dismiss",
                       "Hold Claude Graft updates", "Install Claude Graft %@"]
    check(rebasedKeys.allSatisfy { english[$0] != nil && russian[$0] != nil },
          "the update UI added upstream is localized too")
    let russianBundle = Bundle(path: repo.appending(path: "Resources/ru.lproj").path)!
    check(russianBundle.localizedString(forKey: "Check for Claude Graft Updates", value: nil, table: nil)
            == "Проверить обновления Claude Graft",
          "the current update action resolves through the Russian bundle")
    let recovered = russianBundle.localizedString(
        forKey: "Recovered %lld sessions that closed without records", value: nil, table: nil)
    check(String(format: recovered, 3) == "Восстановлено сессий, закрытых без записей: 3",
          "the numeric SwiftUI recovery message uses an integer placeholder")
    let placeholders = try! NSRegularExpression(pattern: "%[0-9$]*[l]*[@difus]")
    func arguments(_ value: String) -> [String] {
        placeholders.matches(in: value, range: NSRange(value.startIndex..., in: value))
            .map { (value as NSString).substring(with: $0.range) }.sorted()
    }
    check(english.allSatisfy { key, value in arguments(value) == arguments(russian[key] ?? "") },
          "every translation preserves its format arguments and their types")
    check(Bundle.preferredLocalizations(from: ["en", "ru"], forPreferences: ["ru-RU"]) == ["ru"],
          "a Russian system preference selects Russian")
    check(Bundle.preferredLocalizations(from: ["en", "ru"], forPreferences: ["de-DE"]) == ["en"],
          "an unsupported system language falls back to English")

    let plist = (try? String(contentsOf: repo.appending(path: "Resources/Info.plist"),
                             encoding: .utf8)) ?? ""
    check(plist.contains("<key>CFBundleDevelopmentRegion</key><string>en</string>"),
          "the bundle declares English as its development language")
}

// MARK: - One place the version is written down

section("Version")

do {
    let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let version = ((try? String(contentsOf: repo.appending(path: "VERSION"), encoding: .utf8)) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)

    check(version.first?.isNumber == true && version.split(separator: ".").count >= 2,
          "the VERSION file holds something that reads as a version")

    // A second copy of the number in the source plist is a second copy to
    // forget, and an update feed cannot tell two builds answering to one
    // number apart.
    let plist = (try? String(contentsOf: repo.appending(path: "Resources/Info.plist"),
                             encoding: .utf8)) ?? ""
    check(plist.contains("<string>0.0.0</string>"),
          "the source plist carries only the placeholder the build overwrites")
    check(!plist.contains("<string>\(version)</string>"),
          "so the number itself lives in exactly one file")

    // Outside a bundle there is no version to inherit, and the placeholder is
    // what says so rather than a plausible-looking number.
    check(Installer.graftVersion == "0.0.0",
          "a shortcut built by something that is not an app is stamped unmistakably")
}

// MARK: - Updating itself

section("Updates")

do {
    let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    func read(_ path: String) -> String {
        (try? String(contentsOf: repo.appending(path: path), encoding: .utf8)) ?? ""
    }
    let plist = read("Resources/Info.plist")

    // The feed is baked into every copy ever shipped and cannot be changed for
    // one already installed, so it is worth being sure about.
    check(plist.contains("<key>SUFeedURL</key><string>https://"),
          "the update feed is fetched over https")
    check(plist.contains("<key>SUPublicEDKey</key>") && !plist.contains("<key>SUPublicEDKey</key><string></string>"),
          "and an update is refused unless it is signed by the key shipped alongside it")

    // Two places name the account, and a rename that touched only one would
    // leave the feed advertising downloads nobody can reach.
    let release = read("release.sh")
    let owner = "aaditya-v-more"
    check(plist.contains("https://\(owner).github.io/"),
          "the feed and the release assets agree on whose account they are")
    check(release.contains("github.com/\(owner)/claude-graft/releases/download/"),
          "so a download the feed advertises resolves to something")
    // A release is installed from what people fetch before anyone is offered
    // it. Nothing can be added to a published release here, a prerelease
    // included: 2.2.1 was staged as one and refused the Windows files.
    func creation(in text: String) -> String {
        guard let start = text.range(of: "gh release create") else { return "" }
        var command = ""
        for line in text[start.lowerBound...].split(separator: "\n", omittingEmptySubsequences: false) {
            command += line
            if !line.hasSuffix("\\") { break }
        }
        return command
    }
    let staging = creation(in: release)
    check(staging.contains("--draft") && !staging.contains("--prerelease")
            && staging.contains("appcast-staged.xml") && release.contains("HEAD:release-$VERSION"),
          "a release is staged as a draft, with its feed beside it and its cask on a branch")
    check(release.contains("--draft=false --prerelease") && !release.contains("delete-asset"),
          "and made a prerelease to be tried once both systems' files are on it, since nothing comes off it after")
    let windowsStaging = creation(in: read(".github/workflows/windows-release.yml"))
    check(windowsStaging.contains("--draft") && !windowsStaging.contains("--prerelease")
            && read("windows/ClaudeGraft/GraftUpdates.cs").contains("new GithubSource(Updater.RepoUrl, null, false)"),
          "the Windows workflow starts a release as a draft too, and an installed Windows Graft is offered no prerelease")

    // 2.2.1 went out for the Mac alone and was made latest, which turned every
    // `releases/latest/download/` link to the Windows setup into a 404.
    func links(_ pattern: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return ["README.md", "windows/README.md", "docs/index.html"].flatMap { page -> [String] in
            let text = read(page) as NSString
            return regex.matches(in: text as String, range: NSRange(location: 0, length: text.length))
                .map { text.substring(with: $0.range) }
        }
    }
    func pinned(_ link: String) -> String? {
        link.components(separatedBy: "/download/v").dropFirst().first?.components(separatedBy: "/").first
    }
    // The Windows workflow will not build a version without its notes.
    func shipsOnWindows(_ version: String) -> Bool { !read("windows/release-notes/\(version).md").isEmpty }
    let releasing = read("VERSION").trimmingCharacters(in: .whitespacesAndNewlines)
    let macOnly = read("windows/mac-only.txt").split(separator: "\n").map(String.init)
    check(shipsOnWindows(releasing) != macOnly.contains(releasing),
          "the version being released has Windows notes or is listed as the Mac's alone, and never both")
    check(read(".github/workflows/windows-checks.yml").contains("grep -qxF \"$v\" windows/mac-only.txt")
            && read(".github/workflows/windows-release.yml").contains("if: needs.ships.outputs.windows == 'true'")
            && release.contains("windows/mac-only.txt"),
          "a version listed there asks for no Windows notes, builds no Windows packages and says so at release")
    let setups = links(#"releases/(latest/download|download/v[0-9.]+)/ClaudeGraftApp-win-Setup\.exe"#)
    check(!setups.isEmpty && Set(setups).count == 1,
          "every Windows download on the site and in both READMEs is the same setup")
    check(setups.first.map { pinned($0).map(shipsOnWindows) ?? shipsOnWindows(releasing) } == true,
          "from a release that carries one: a version the Mac ships alone is pinned past, not left to latest")
    let images = links(#"releases/download/v[0-9.]+/ClaudeGraft-[0-9.]+\.dmg"#)
    let feed = read("docs/appcast.xml")
    check(!images.isEmpty && Set(images).count == 1 && images.first.flatMap(pinned).map {
              feed.contains("<sparkle:shortVersionString>\($0)</sparkle:shortVersionString>") } == true,
          "and every Mac download is the same disk image, of a version the update feed offers")
    check(read(".github/workflows/distribution-checks.yml").contains("Tools/check-distribution.py"),
          "what people download is checked where they download it from")

    // Fetched over the wire, then trusted to verify every future update.
    let fetch = read("Tools/fetch-sparkle.sh")
    check(fetch.contains("SHA256=\"") && fetch.contains("VERSION=\""),
          "the update framework is pinned to one version and one checksum")

    // Present, they need entitlements and signing this app does not do, and
    // launchd refuses them for a non-sandboxed app.
    check(read("build.sh").contains("XPCServices"),
          "Sparkle's XPC services are stripped from the embedded copy")

    // Sparkle starts the new version by ending this one, and this app refuses a
    // terminate nobody asked for. Missing that is what left an update installed
    // and never started, twice. Sparkle's own header says the relaunch hook may
    // not be called, so one place to set the flag is not enough.
    let updater = read("Sources/App/Updater.swift")
    let marks = updater.components(separatedBy: "isRelaunchingForUpdate = true").count - 1
    check(marks >= 3,
          "the terminate is marked as asked-for at every hook before an install, not just one")
    check(updater.contains("automaticallyDownloadsUpdates = true"),
          "an update installs itself rather than waiting to be noticed")
    check(updater.contains("immediateInstallHandler()"),
          "and now, rather than on a quit that a menu bar app may not see for weeks")

    // Sparkle's interactive check puts up a panel and waits on Install and
    // Relaunch. The scheduled check installed silently and the button did not,
    // which is one app behaving two ways — and pressing a line that already
    // reads "version 1.0.6 is available" is not a request to be asked about it.
    check(updater.contains("checkForUpdatesInBackground()"),
          "the dropdown's check installs rather than asking")
    check(!updater.contains("updater.checkForUpdates()"),
          "so Sparkle's own panel is never what a press puts on screen")

    // A hold is only a hold if nothing else can download. Sparkle schedules
    // its launch check as it starts, so a controller started before the hold
    // was applied would fetch and install the held version on the way up.
    check(updater.contains("startingUpdater: false") && updater.contains("controller.startUpdater()"),
          "the updater is configured before it starts")
    if let applied = updater.range(of: "apply(holding: settings.holdUpdates)"),
       let started = updater.range(of: "controller.startUpdater()") {
        check(applied.lowerBound < started.lowerBound,
              "and the hold is in place before Sparkle's first check can run")
    } else {
        check(false, "and the hold is in place before Sparkle's first check can run")
    }
    check(updater.contains("checkForUpdateInformation()"),
          "a hold looks for updates with a probe, which downloads nothing")
    // Sparkle ties background downloading to its own schedule unless the
    // bundle says otherwise, and a hold turns the schedule off. Without the
    // key, pressing Install on a held version did nothing at all.
    check(read("Resources/Info.plist").contains("<key>SUAllowsAutomaticUpdates</key><true/>"),
          "a press installs a held version even with Sparkle's schedule off")
    let menu = read("Sources/App/MenuBarContent.swift")
    check(menu.contains("updater.install()") && menu.contains("HoldUpdatesControl()"),
          "the dropdown offers the held version and the switch that holds it")
    check(read("Sources/App/ClaudeGraftApp.swift").contains("HoldUpdatesControl()"),
          "and so does the settings window")

    // The app carries links of its own to the site and the source, compiled
    // into copies that will never be built again. GitHub redirects a renamed
    // repository but gives Pages nothing, so a rename that missed one of these
    // would take it quietly dead.
    let links = read("Sources/App/Links.swift")
    let site = read("docs/index.html")
    let readme = read("README.md")
    check(links.contains("static let owner = \"\(owner)\""),
          "the app sends people to the same account the feed does")
    check(site.contains("github.com/\(owner)/claude-graft"),
          "and so does the site")

    // Two and a half months after the site went up Google had indexed none of
    // it: no sitemap, nothing naming one, and Search Console listing the home
    // page as discovered and never fetched. A page left out of the sitemap is a
    // page nobody told Google about.
    let home = "https://graft.aadityamore.com/"
    let robots = read("docs/robots.txt")
    let sitemap = read("docs/sitemap.xml")
    check(robots.contains("Sitemap: \(home)sitemap.xml"),
          "the site tells crawlers where its sitemap is")
    check(robots.contains("Disallow: /release-notes/"),
          "and keeps the update dialog's fragments out of search results")
    check(site.contains("<link rel=\"canonical\" href=\"\(home)\">") && sitemap.contains("<loc>\(home)</loc>"),
          "the home page names its own address, and the sitemap lists it")
    let pages = ((try? FileManager.default.contentsOfDirectory(
        atPath: repo.appending(path: "docs").path(percentEncoded: false))) ?? [])
        .filter { $0.hasSuffix(".html") }
    check(!pages.isEmpty && pages.allSatisfy { page in
              sitemap.contains("<loc>\(home)\(page == "index.html" ? "" : page)</loc>") },
          "every page at the top of the site is in the sitemap")
    check(site.contains("\"@type\": \"SoftwareApplication\"") && site.contains("\"name\": \"Claude Graft\""),
          "the home page tells search engines what the app is called")
    check(readme.contains("href=\"\(home)\""),
          "the README sends people to the site's own address, not the one that redirects")

    // "Claude Graft" alone is a search the much larger projects called Graft
    // win, so this page is found by what it does, said the way people ask for
    // it. Until then the one heading on the page was the slogan, which names
    // neither the app nor anything a person would type.
    func between(_ open: String, _ close: String, in text: String) -> String {
        text.components(separatedBy: open).dropFirst().first?.components(separatedBy: close).first ?? ""
    }
    let heading = between("<h1", "</h1>", in: site)
    let title = between("<title>", "</title>", in: site)
    check(site.components(separatedBy: "<h1").count == 2,
          "the home page has one main heading")
    check(heading.contains("Claude Graft") && heading.contains("multiple Claude accounts"),
          "and it names the app and says what it does")
    check(title.hasPrefix("Claude Graft") && title.contains("multiple Claude accounts"),
          "and so does the title a search result shows")

    // Questions in the structured data that the page does not show are the
    // kind a search engine learns to ignore, and two copies drift apart the
    // first time one is edited without the other.
    let flat = site.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    let graph = ((try? JSONSerialization.jsonObject(
        with: Data(between("<script type=\"application/ld+json\">", "</script>", in: site).utf8)))
        as? [String: Any])?["@graph"] as? [[String: Any]] ?? []
    let answered: [(question: String, answer: String)] =
        (graph.first { $0["@type"] as? String == "FAQPage" }?["mainEntity"] as? [[String: Any]] ?? [])
        .compactMap { item in
            guard let question = item["name"] as? String,
                  let answer = (item["acceptedAnswer"] as? [String: Any])?["text"] as? String else { return nil }
            return (question, answer)
        }
    check(!answered.isEmpty && answered.allSatisfy { flat.contains("<h3>\($0.question)</h3> <p>\($0.answer)</p>") },
          "every question the structured data answers is on the page, answered word for word")
    check(site.components(separatedBy: "<div class=\"qa").count - 1 == answered.count,
          "and every question on the page is in the structured data")

    // The tip jar is a second account under a second spelling. GitHub Sponsors
    // cannot pay into an Indian account, so the money goes through Ko-fi, whose
    // handle carries no hyphens — neither name can be built out of the other,
    // which is why all four places are read rather than derived from one.
    let kofi = "aadityavmore"
    check(links.contains("static let kofiAccount = \"\(kofi)\"") && links.contains("https://ko-fi.com/"),
          "the app's support link goes to the tip jar")
    check(read(".github/FUNDING.yml").contains("ko_fi: \(kofi)"),
          "and so does the button at the top of the repository")
    check(site.contains("https://ko-fi.com/\(kofi)"),
          "and the one on the site")
    check(readme.contains("https://ko-fi.com/\(kofi)"),
          "and the one in the README")

    // The Help menu is the one place someone stuck inside the app looks for a
    // person, so every way to reach one has to be there and has to be right.
    check(links.contains("static let email = \"aadityavmore@gmail.com\""),
          "the Help menu writes to the developer's own address")
    check(links.contains("https://www.linkedin.com/in/aadityavmore/"),
          "and links to the developer's LinkedIn profile")
    let mail = Links.mail(version: "2.0.0", system: "Version 26.1")
    let mailParts = URLComponents(url: mail, resolvingAgainstBaseURL: false)
    check(mail.scheme == "mailto" && mailParts?.path == "aadityavmore@gmail.com",
          "an email from Help goes to that address")
    check(mailParts?.queryItems?.first { $0.name == "subject" }?.value == "Claude Graft 2.0.0"
            && mailParts?.queryItems?.first { $0.name == "body" }?.value?.contains("macOS Version 26.1") == true,
          "and already says which Graft and which macOS it comes from")
    check(Links.site.absoluteString == "https://graft.aadityamore.com/",
          "Help opens the site at its own address, not the one that only redirects")
    for item in ["Claude Graft Help", "Report a Problem…", "Email the Developer…",
                 "Aaditya More on LinkedIn", "View Source on GitHub", "Donate…"] {
        check(links.contains("L10n.text(\"\(item)\")"), "the Help menu offers \(item)")
    }
    check(read("Sources/App/ClaudeGraftApp.swift").contains("GraftHelpCommands()"),
          "and replaces SwiftUI's help-isn't-available item")

    // A sponsor page nobody can pay into is worse than no link at all: it reads
    // as an oversight rather than a decision, and it takes a press to find out
    // that the money has nowhere to go.
    check(![links, site, readme].contains(where: { $0.contains("github.com/sponsors") }),
          "and nothing still offers the sponsor page that cannot take the money")
    check(read("Sources/App/ShortcutDetail.swift").contains(".frame(width: Self.folderBoxWidth(for: folderDraft ?? shortcut.folder))"),
          "the folder box grows to show a new Claude's numbered folder whole")
    check(read("Sources/App/ContentView.swift").contains("ViewThatFits(in: .horizontal)")
            && read("Sources/App/Links.swift").contains(".fixedSize()"),
          "the sidebar's links never break a word: they stack when they can't sit side by side")
    check(read("Sources/App/ContentView.swift").contains(#"FooterLink("Donate", icon: "heart.fill", iconTint: .donateHeart"#)
            && read("Sources/App/MenuBarContent.swift").contains(#"MenuButton("Donate…", id: "support", icon: "heart.fill", iconTint: .donateHeart)"#),
          "the sidebar and the dropdown both say Donate beside a red heart")
    let windowsTheme = read("windows/ClaudeGraft/App.xaml")
    check(links.contains("0xE0 / 255, green: 0x49 / 255, blue: 0x2B / 255") && windowsTheme.contains("#E0492B")
            && links.contains("0xEE / 255, green: 0x5A / 255, blue: 0x3A / 255") && windowsTheme.contains("#EE5A3A"),
          "and the heart is the same red as on Windows, light and dark")

    // An enclosure without a signature is one every client refuses, and
    // generate_appcast omits it silently when the key does not match.
    let appcast = read("docs/appcast.xml")
    if !appcast.isEmpty {
        let enclosures = appcast.components(separatedBy: "<enclosure ").dropFirst()
        check(!enclosures.isEmpty && enclosures.allSatisfy { $0.contains("sparkle:edSignature") },
              "every download the published feed offers carries a signature")

        // generate_appcast prunes to a few entries per branch point by default,
        // so each release quietly dropped the oldest one. Nothing broke — the
        // newest is what gets offered — but the signature in an entry is over
        // an archive that is never built again, so a dropped entry is not one
        // that can be regenerated later.
        check(release.contains("--maximum-versions 0"),
              "the feed keeps every release it has ever carried")
        check(release.contains("[ \"$AFTER\" -eq \"$((BEFORE + 1))\" ]"),
              "and a run that adds one while losing another is caught, not waved through")
    }

    // Every older entry is signed, so a search of the whole feed found a
    // signature whether or not the new entry had one.
    check(release.contains("ENTRY=\"$(awk -v zip=\"ClaudeGraft-$VERSION.zip\"")
            && release.contains("grep -q \"sparkle:edSignature=\\\"[^\\\"]\" <<< \"$ENTRY\"")
            && release.contains("grep -q \"length=\\\"$ZIP_SIZE\\\"\" <<< \"$ENTRY\"")
            && release.contains("</sparkle:minimumAutoupdateVersion>\" <<< \"$ENTRY\""),
          "the release asks the new entry itself for its signature, its length and the floor")
    check(release.contains("[ \"$SIGNED_AFTER\" -eq \"$((SIGNED_BEFORE + 1))\" ]"),
          "and counts signatures like the items, so an old one lost on the way is caught")
    check(!release.contains("-o \"$ROOT/docs/appcast.xml\"") && release.contains("-o \"$FEED\""),
          "the feed is generated beside the archives, not in the live file")
    if let copied = release.range(of: "cp \"$FEED\" \"$ROOT/docs/appcast.xml\""),
       let cask = release.range(of: "TAP_READY=\"yes\""),
       let required = release.range(of: "[ \"$TAP_READY\" = \"yes\" ] || exit 1"),
       let signed = release.range(of: "appcast has a signed entry for"),
       let install = release.range(of: "if [ \"${1:-}\" = \"--install\" ]") {
        check(signed.lowerBound < copied.lowerBound && cask.lowerBound < required.lowerBound
                && required.lowerBound < copied.lowerBound
                && copied.lowerBound < install.lowerBound,
              "and the live file gets it only once every check and the cask have passed")
    } else {
        check(false, "and the live file gets it only once every check and the cask have passed")
    }

    // A Mac on 1.0.x is offered the newest entry and asked about it with that
    // entry's notes, so every release is the one that stops to ask.
    let version = read("VERSION").trimmingCharacters(in: .whitespacesAndNewlines)
    let notes = read("docs/release-notes/\(version).html")
    check(notes.contains("from 1.0.x"),
          "this version's notes say what upgrading from 1.0.x does to chats")
    check(release.contains("grep -q \"from 1\\.0\\.x\" \"$NOTES\"")
            && !release.contains("elif [ \"$VERSION\" = \"$CONFIRM_BELOW\" ]"),
          "and the release refuses any version whose notes are missing or do not say it")
}

// MARK: - Who is allowed to put a keychain dialog on screen

section("Asking for keychain access")

do {
    // Every case reads silently first, so none of this is reached while the
    // build is still on the item's ACL. It decides what happens the first time
    // a new build is not.
    check(!ClaudeCredentials.mayRaiseDialog(.no, alreadyAsked: false, declined: false),
          "a pass that must stay silent stays silent even with the keychain shut to it")
    check(ClaudeCredentials.mayRaiseDialog(.onceIfShut, alreadyAsked: false, declined: false),
          "the first pass to find it shut asks, rather than showing worse figures without saying why")
    check(!ClaudeCredentials.mayRaiseDialog(.onceIfShut, alreadyAsked: true, declined: false),
          "having asked once, the next thirty-second tick does not ask again")
    check(!ClaudeCredentials.mayRaiseDialog(.onceIfShut, alreadyAsked: false, declined: true),
          "and nothing asks again once the answer has been no")
    check(ClaudeCredentials.mayRaiseDialog(.yes, alreadyAsked: true, declined: true),
          "but pressing Refresh Usage asks whatever has gone before, since that is the way back in")

    // The dropdown tells someone to choose Always Allow. After a decline there
    // is no dialog to choose it in, so it must say something else.
    check(ClaudeCredentials.Failure.keychainDeclined.errorDescription
            != ClaudeCredentials.Failure.noKeychainAccess.errorDescription,
          "being declined reads differently from never having been asked")

    // A dialog nobody asked for is only fair while someone is looking at the
    // app. The monitor starts willing; the app turns it off for a login launch.
    let monitor = UsageMonitor()
    check(monitor.mayPromptUnasked, "a monitor is willing to ask until something says otherwise")

    // The key is one item for every profile, so a pass that has been told no
    // asks nobody after that.
    check(UsageMonitor.prompting(asking: .yes, elsewhere: .onceIfShut, focused: true, locked: false) == .yes,
          "a press asks the keychain for the account it is about")
    check(UsageMonitor.prompting(asking: .yes, elsewhere: .onceIfShut, focused: false, locked: false) == .onceIfShut,
          "and reads the others the way a tick would")
    check(UsageMonitor.prompting(asking: .no, elsewhere: .onceIfShut, focused: false, locked: false) == .no,
          "a silent refresh after Start Session cannot ask the keychain for another profile")
    check(UsageMonitor.prompting(asking: .yes, elsewhere: .onceIfShut, focused: true, locked: true) == .no
            && UsageMonitor.prompting(asking: .yes, elsewhere: .onceIfShut, focused: false, locked: true) == .no,
          "but once the keychain has said no in a pass, no profile after it raises another dialog")
}

// MARK: - Nothing asks for a session by itself

section("Starting a session")

do {
    let account = makeProfile("Claude-Session", account: nil)

    check(SessionStarter.claim(account), "the first press takes the account")
    check(!SessionStarter.claim(account), "a second press while that one is still open is turned away")
    SessionStarter.release(account)
    check(SessionStarter.claim(account), "and the account is free again once it finishes")
    SessionStarter.release(account)

    // A view refreshes when it appears and again every thirty seconds. A
    // session wired into one of those would open a five-hour window on every
    // account, over and over, without anybody pressing anything.
    let appSource = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Sources/App")
    let swiftFiles = ((try? fm.contentsOfDirectory(at: appSource, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "swift" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    check(swiftFiles.count > 5, "the app's own source is there to be read")

    let runsOnItsOwn = ["onAppear", "onReceive", "onChange", ".task", "Timer",
                        "asyncAfter", "FinishLaunching"]
    var callers: [String] = []
    var quiet: [String] = []
    var automatic: [String] = []
    for file in swiftFiles {
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
        for line in source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.contains("SessionStarter.start(") {
                callers.append(file.lastPathComponent)
                if !line.contains("interactive: true") { quiet.append(file.lastPathComponent) }
            }
            guard line.contains("startSession"), !line.contains("func startSession") else { continue }
            if runsOnItsOwn.contains(where: line.contains) { automatic.append(file.lastPathComponent) }
        }
    }

    check(callers.sorted() == ["MainProfileDetail.swift", "MenuBarContent.swift", "ShortcutDetail.swift",
                               "UsagePoolController.swift"],
          "only the Start Session buttons ask Anthropic for a session by a press, a signed-in account's through the pool")
    check(automatic.isEmpty, "and nothing that runs on its own is wired to one of those")

    // One starter runs with nobody pressing, for the accounts somebody
    // switched it on for. It is held to one caller, one clock and no dialog.
    var unasked: [String] = []
    var considering: [String] = []
    for file in swiftFiles {
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
        for line in source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.contains("SessionStarter.startUnasked(") { unasked.append(file.lastPathComponent) }
            if line.contains("consider(") { considering.append(file.lastPathComponent) }
        }
    }
    check(unasked == ["AutoSessions.swift"],
          "a session nobody pressed for is sent from one place, and from one line of it")
    check(Set(considering) == ["AutoSessions.swift"],
          "which nothing outside it can set going")
    check(swiftFiles.allSatisfy { (try? String(contentsOf: $0, encoding: .utf8))?.contains("ownFirst") != true },
          "nothing in the app asks for a new conversation to begin anywhere but by the order")
    let automaticSource = (try? String(contentsOf: appSource.appending(path: "AutoSessions.swift"),
                                       encoding: .utf8)) ?? ""
    check(!automaticSource.contains("interactive: true") && !automaticSource.contains("onceIfShut")
            && automaticSource.contains("prompting: .no"),
          "and it never lets the keychain ask, for the message or for the figures after it")
    let starterSource = (try? String(contentsOf: appSource.appending(path: "SessionStarter.swift"),
                                     encoding: .utf8)) ?? ""
    let unaskedBody = starterSource.components(separatedBy: "static func startUnasked(").dropFirst().first?
        .components(separatedBy: "\n    }\n").first ?? ""
    check(unaskedBody.components(separatedBy: "interactive: false").count == 3
            && !unaskedBody.contains("interactive: true"),
          "the way in it uses says nobody asked, for a Claude and for a signed-in account alike")
    check(quiet.isEmpty, "each of them says a person asked, which is what allows the keychain prompt")
    let throughThePool = swiftFiles.filter {
        (try? String(contentsOf: $0, encoding: .utf8))?.contains("pool.startSession(account:") == true
    }.map(\.lastPathComponent)
    check(throughThePool == ["AccountsView.swift", "MenuBarContent.swift"],
          "and the pool starts one only for the two buttons a signed-in account has")

    // Starting the session is where the press asks the keychain. The refresh
    // after it went out unfocused and allowed to ask, which after a Deny was a
    // dialog for every signed-in Claude in turn.
    let followUps = ["MainProfileDetail.swift", "MenuBarContent.swift", "ShortcutDetail.swift"].map { name in
        (try? String(contentsOf: appSource.appending(path: name), encoding: .utf8)) ?? ""
    }
    check(followUps.allSatisfy { $0.contains("usage.refresh(store, interactive: true, prompting: .no, focus: profile)") },
          "the refresh after a session starts asks nobody, and only about that account")

    // `.yes` asks unconditionally. Nothing should name it directly: it is
    // reached by saying a person pressed something, which is auditable.
    var namesYes: [String] = []
    for file in swiftFiles {
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
        if source.contains("prompting: .yes") { namesYes.append(file.lastPathComponent) }
    }
    check(namesYes.isEmpty, "and nothing reaches for the unconditional keychain prompt by hand")
}

section("Sessions that start by themselves")

do {
    let now = Date()
    func figures(fiveHour: Int? = 20, reset: Date? = nil, week: Int = 30, weekReset: Date? = nil) -> Graft.Usage {
        Graft.Usage(fiveHour: fiveHour, week: week, organization: nil, sampled: now,
                    fiveHourReset: reset, weekReset: weekReset)
    }
    check(AutoSessions.due(nil, last: nil, unknownSince: now - 120, now: now),
          "an account nothing is known of is sent to, which is how its figures are learnt")
    check(!AutoSessions.due(nil, last: nil, unknownSince: now - 5, now: now) && !AutoSessions.due(nil, last: nil, now: now),
          "but not in the moment before its figures have had time to arrive")
    check(!AutoSessions.due(figures(reset: now + 3600), last: nil, now: now),
          "an account with a window open is left alone")
    check(AutoSessions.due(figures(reset: now - 60), last: nil, now: now),
          "one whose window has run out is sent to")
    check(AutoSessions.due(figures(fiveHour: 0), last: nil, now: now),
          "and so is one with no window open at all")
    var midWindow = figures(fiveHour: 56)
    check(!AutoSessions.due(midWindow, last: nil, now: now),
          "a figure above zero with no reset known is a window already open, and is left alone")
    midWindow.sampled = now - 5 * 3600 - 60
    check(AutoSessions.due(midWindow, last: nil, now: now),
          "unless that figure is older than a window, which has closed since")
    check(!AutoSessions.due(figures(fiveHour: nil), last: nil, now: now),
          "an account with no five-hour limit has no window to open")
    check(!AutoSessions.due(figures(reset: now - 60, week: 100, weekReset: now + 86_400), last: nil, now: now),
          "an account whose week is used up is not sent a message it would refuse")
    check(AutoSessions.due(figures(reset: now - 60, week: 100, weekReset: now - 60), last: nil, now: now),
          "until that week has started again")
    let tried = AutoSessions.Attempt(at: now - 60, notBefore: now + 600, problem: "refused")
    check(!AutoSessions.due(figures(reset: now - 60), last: tried, now: now),
          "an account just tried is not tried again before its time")
    check(!AutoSessions.due(nil, last: tried, unknownSince: now - 120, now: now),
          "even one nothing is known of")
    check(AutoSessions.due(figures(reset: now - 60), last: tried, now: now + 601),
          "and is once that time has come")

    let closes = now + AutoSessions.window - 10
    let opened = PoolLimits(fiveHourPercent: 1, fiveHourReset: closes, weekPercent: 30, weekReset: nil,
                            observed: now)
    check(AutoSessions.next(after: nil, limits: opened, now: now) == closes,
          "a window that opened is not opened again until it closes")
    check(AutoSessions.next(after: nil, limits: nil, now: now) == now + AutoSessions.window,
          "which is five hours on where the answer did not say")
    check(AutoSessions.next(after: .http(401, ""), limits: nil, now: now) == now + AutoSessions.retryRefused,
          "a login the service refused is not asked with again for an hour")
    check(AutoSessions.next(after: .refused("sign in again"), limits: nil, now: now) == now + AutoSessions.retryRefused,
          "nor is a signed-in account's, which only signing in again renews")
    check(AutoSessions.next(after: .unreachable("offline"), limits: nil, now: now) == now + AutoSessions.retry
            && AutoSessions.next(after: .noLogin, limits: nil, now: now) == now + AutoSessions.retry,
          "anything else that went wrong is tried again in a quarter of an hour")
    var refused = opened
    refused.refusedUntil = now + 2 * 3600
    check(AutoSessions.next(after: .http(429, ""), limits: refused, now: now) == now + 2 * 3600
            && AutoSessions.next(after: .http(429, ""), limits: nil, now: now) == now + AutoSessions.retry,
          "an account that is full is left until the service says it has room")
    check(AutoSessions.next(after: .inFlight, limits: nil, now: now) == now + AutoSessions.interval,
          "and a press that got there first is looked at again a minute later")

    let weekEnds = now + 3 * 24 * 3600
    let weekFull = PoolLimits(fiveHourPercent: 10, fiveHourReset: now + 3600, weekPercent: 100, weekReset: weekEnds,
                              observed: now)
    check(PoolPolicy.fullUntil(weekFull, now: now) == weekEnds,
          "an account full for the week is full until the week ends, not until its five hours do")
    var bothFull = weekFull
    bothFull.fiveHour = 1
    bothFull.refusedUntil = now + 600
    check(PoolPolicy.fullUntil(bothFull, now: now) == weekEnds,
          "with several windows shut it is the last of them to open")
    var unsaid = weekFull
    unsaid.weekReset = nil
    check(PoolPolicy.fullUntil(unsaid, now: now) == nil,
          "and a full week that did not say when it ends is not given a time")

    try? fm.removeItem(at: AutoSessions.file)
    let switches = AutoSessions()
    check(!switches.isOn(UsagePoolController.mainKey) && switches.state(of: UsagePoolController.mainKey) == nil,
          "no account starts its own sessions until somebody says so")
    switches.set(UsagePoolController.mainKey, on: true)
    check(AutoSessions().isOn(UsagePoolController.mainKey),
          "an account switched on is still on after Graft starts again")
    check(switches.state(of: UsagePoolController.mainKey) == L10n.text("Starts within a minute"),
          "and says a session is on its way while no window is known to be open")
    switches.set(UsagePoolController.mainKey, on: false)
    check(!AutoSessions().isOn(UsagePoolController.mainKey), "switched off, it stays off")

    var clock = Calendar(identifier: .gregorian)
    clock.timeZone = TimeZone(identifier: "UTC")!
    let midnight = clock.startOfDay(for: now)
    let six = midnight + 6 * 3600, eleven = midnight + 23 * 3600
    check(AutoSessions.latest([360, 1380], by: six + 30, calendar: clock) == six
            && AutoSessions.latest([360, 1380], by: six - 30, calendar: clock) == eleven - 86_400,
          "the last of an account's times to come round may be yesterday's")
    check(AutoSessions.following([360, 1380], after: six, calendar: clock) == eleven
            && AutoSessions.following([360], after: six, calendar: clock) == six + 86_400,
          "and the next of them may be tomorrow's")
    check(AutoSessions.called([360], since: six - 3600, now: six + 30, calendar: clock),
          "a time that has just come round asks for a window")
    check(!AutoSessions.called([360], since: six - 3600, now: six - 30, calendar: clock),
          "and asks for none before it has")
    check(AutoSessions.called([360], since: six - 3600, now: six + AutoSessions.grace, calendar: clock)
            && !AutoSessions.called([360], since: six - 3600, now: six + AutoSessions.grace + 60, calendar: clock),
          "a time slept through is acted on for half an hour and then let go")
    check(!AutoSessions.called([360], since: six + 10, now: six + 30, calendar: clock),
          "a time that passed before it was given, or that already opened a window, asks for nothing")
    check(!AutoSessions.called([], since: .distantPast, now: six, calendar: clock),
          "an account with no times is never asked for by one")

    switches.add(360, to: UsagePoolController.mainKey)
    switches.add(360, to: UsagePoolController.mainKey)
    switches.add(75, to: UsagePoolController.mainKey)
    check(switches.times(of: UsagePoolController.mainKey) == [75, 360],
          "an account's times are kept in order, each once")
    check(switches.isOn(UsagePoolController.mainKey), "and giving one turns its sessions on")
    check(AutoSessions().times(of: UsagePoolController.mainKey) == [75, 360],
          "its times are still there after Graft starts again")
    check(switches.state(of: UsagePoolController.mainKey)?.hasPrefix(
            L10n.format("Next session at %@", "").trimmingCharacters(in: .whitespaces)) == true,
          "and beside its switch it says when the next of them is")
    switches.set(UsagePoolController.mainKey, on: false)
    check(AutoSessions().times(of: UsagePoolController.mainKey) == [75, 360],
          "switched off, an account keeps its times for when it is switched on again")
    switches.remove(75, from: UsagePoolController.mainKey)
    switches.remove(360, from: UsagePoolController.mainKey)
    check(AutoSessions().times(of: UsagePoolController.mainKey).isEmpty, "a time removed stays removed")
    try? #"{"accounts":["main"],"attempts":{}}"#.write(to: AutoSessions.file, atomically: true, encoding: .utf8)
    check(AutoSessions().isOn("main") && AutoSessions().times(of: "main").isEmpty,
          "switches saved before there were times are still on, with none")
    let queued = AutoSessions()
    let pool = UsagePoolController()
    let usage = UsageMonitor()
    let store = ShortcutStore()
    queued.attach(store: store, usage: usage, pool: pool)
    let idle = UsageMonitor.Entry(name: "Claude", profile: Graft.mainProfile, usage: figures(fiveHour: 0),
                                  isRunning: false, shortcut: nil)
    usage.setEntriesForTesting([idle])
    check(queued.dueTarget(for: "main", now: now) == .profile(Graft.mainProfile),
          "an enabled profile with a closed window is ready to start")
    var busy = idle
    busy.usage = figures(reset: now + 3600)
    usage.setEntriesForTesting([busy])
    check(queued.dueTarget(for: "main", now: now + 10) == nil,
          "a queued start stands down if the window opened in the meantime")
    usage.setEntriesForTesting([idle])
    queued.set("main", on: false)
    check(queued.dueTarget(for: "main", now: now + 20) == nil,
          "switching off while another account is starting cancels the queued start")
    try? fm.removeItem(at: AutoSessions.file)

    do {
        let previous = Graft.applicationSupportOverride
        defer { Graft.applicationSupportOverride = previous }
        for damagedShortcuts in [true, false] {
            Graft.applicationSupportOverride = root.appending(path: damagedShortcuts ? "duplicate-shortcuts" : "duplicate-accounts")
            let another = Shortcut(name: "Another")
            let kept = Shortcut(name: "Kept")
            let lender = PoolAccount(id: "account:a", accountUuid: "a", email: nil, organizationName: nil,
                                     scopes: [], expires: now, added: now, sealed: "fixture")
            let saved = PoolAccount(id: "account:b", accountUuid: "b", email: nil, organizationName: nil,
                                    scopes: [], expires: now, added: now, sealed: "fixture")
            let shortcuts = damagedShortcuts ? [another, another, kept] : [another, kept]
            let accounts = damagedShortcuts ? [lender, saved] : [lender, lender, saved]
            check(Graft.writePrivateJSON(shortcuts, to: Graft.shortcutsFile)
                    && Graft.writePrivateJSON(accounts, to: UsagePool.accountsFile),
                  "the fixture has one ambiguous list and an unrelated entry")
            let damaged = ShortcutStore()
            let blocked = UsagePoolController()
            let readings = UsageMonitor()
            let ready = UsageMonitor.Entry(name: "Claude", profile: Graft.mainProfile, usage: figures(fiveHour: 0),
                                           isRunning: false, shortcut: nil)
            readings.setEntriesForTesting([ready])
            blocked.attach(store: damaged, usage: readings)
            let key = damagedShortcuts ? UsagePoolController.key(for: kept) : saved.id
            let planned = AutoSessions()
            planned.add(600, to: key)
            planned.attach(store: damaged, usage: readings, pool: blocked)
            planned.set("missing", on: true)
            let restored = AutoSessions()
            check(blocked.loadProblem != nil && restored.isOn(key) && restored.times(of: key) == [600],
                  "an incomplete profile or account list cannot erase another entry's automatic start time")
            restored.set("main", on: true)
            restored.attach(store: damaged, usage: readings, pool: blocked)
            check(restored.dueTarget(for: "main", now: now) == nil,
                  "an incomplete list also stops an otherwise eligible queued start")
            check(Graft.writePrivateJSON([another, kept], to: Graft.shortcutsFile)
                    && Graft.writePrivateJSON([lender, saved], to: UsagePool.accountsFile),
                  "the duplicate entry can be removed")
            let repaired = ShortcutStore()
            let complete = UsagePoolController()
            complete.attach(store: repaired, usage: readings)
            let reopened = AutoSessions()
            reopened.attach(store: repaired, usage: readings, pool: complete)
            check(reopened.dueTarget(for: "main", now: now) == .profile(Graft.mainProfile)
                    && reopened.isOn(key) && reopened.times(of: key) == [600],
                  "reopening the repaired lists restores eligibility and keeps the unrelated schedule")
        }
    }

    let resets: [String: Date] = ["a": now + 3 * 86_400, "b": now + 86_400]
    func ordered(_ first: [String], account: @escaping (String) -> String? = { _ in nil }) -> [String] {
        UsagePoolController.order(["a", "b", "c"], first: first, account: account,
                                  reset: { resets[$0] }, now: now)
    }
    check(ordered([]) == ["b", "a", "c"],
          "left to the resets, the account whose week starts again soonest is used first, one unknown last")
    check(ordered(["c"]) == ["c", "b", "a"],
          "an account somebody put first goes first, and the rest still go by their resets")
    check(ordered(["a", "c"]) == ["a", "c", "b"], "several put first keep the order they were given")
    check(ordered(["a-again"], account: { $0.hasPrefix("a") ? "A" : nil }) == ["a", "b", "c"],
          "an account put first under its other name is still that account")

    let twenty = (1...20).map { "claude-\($0)" }
    let weeks = Dictionary(uniqueKeysWithValues: twenty.enumerated().map { ($1, now + Double(20 - $0) * 3600) })
    let byReset = UsagePoolController.order(twenty, first: [], account: { _ in nil }, reset: { weeks[$0] }, now: now)
    check(byReset == Array(twenty.reversed()), "twenty accounts are ranked the same way as three")
    let lastFirst = UsagePoolController.moved("claude-1", to: 0, in: byReset)
    check(lastFirst.first == "claude-1" && lastFirst.count == 20 && Set(lastFirst) == Set(twenty)
            && Array(lastFirst.dropFirst()) == Array(byReset.dropLast()),
          "the last of twenty put first moves the rest down one, and loses none")
    check(UsagePoolController.order(twenty, first: lastFirst, account: { _ in nil }, reset: { weeks[$0] }, now: now)
            == lastFirst, "and the order set is the order shown")
    check(UsagePoolController.moved("claude-1", to: 20, in: byReset) == byReset
            && UsagePoolController.moved("nobody", to: 0, in: byReset) == byReset,
          "a place that does not exist, or an account that is not there, moves nothing")
}

// MARK: - Opening a Claude onto chats something else is already reading

section("Warning before a shared store is opened")

do {
    let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Sources/App")
    func read(_ name: String) -> String {
        (try? String(contentsOf: sources.appending(path: name), encoding: .utf8)) ?? ""
    }

    // The dropdown went straight to openApplication, so the same click that
    // asked from the window asked nothing from the menu bar.
    for file in ["MenuBarContent.swift", "MainProfileDetail.swift", "ShortcutDetail.swift"] {
        check(read(file).contains("ChatConflict"),
              "\(file) asks before opening a profile something else is on")
    }

    // A popover gives up key window the moment anything else appears, taking a
    // sheet with it, which is why the dropdown's question is an NSAlert.
    check(read("MenuBarContent.swift").contains("askInPopover"),
          "and the dropdown asks in the one way a popover can")
}

// MARK: - How hard the endpoint is asked

section("Polling and backoff")

do {
    check(UsageMonitor.liveInterval == 300,
          "a tick nobody asked for reuses a figure up to five minutes old")

    // The cache used to be consulted before anyone asked who was waiting, so
    // Refresh Usage handed back whatever was already in hand and the figure
    // could sit five minutes stale with no way to hurry it.
    check(UsageMonitor.mayUseCache(age: 120, freshness: .cached),
          "two minutes old is fresh enough for a background pass")
    check(!UsageMonitor.mayUseCache(age: 120, freshness: .recent),
          "but not for someone who just asked to see the number")
    check(UsageMonitor.mayUseCache(age: 10, freshness: .recent),
          "asking twice in ten seconds still only asks the service once")
    check(UsageMonitor.recentInterval < UsageMonitor.liveInterval,
          "someone looking gets a shorter cache than a timer does")
    check(UsageMonitor.recentInterval >= 30,
          "with a floor, since a button can be pressed faster than a service wants to answer")

    // Opening the dropdown starts a pass, so a figure a few seconds old was
    // always the one Refresh Usage found — and the minute-long floor meant it
    // handed that straight back and asked nobody anything.
    check(!UsageMonitor.mayUseCache(age: 30, freshness: .now),
          "someone who pressed the button gets the service asked, not the last answer")
    check(UsageMonitor.mayUseCache(age: 1, freshness: .now),
          "though a double-click is still one request")
    check(UsageMonitor.nowInterval < UsageMonitor.recentInterval,
          "pressing for a figure beats merely looking at one")

    // A press landing inside the pass the dropdown itself started used to be
    // dropped on the floor, which is indistinguishable from a button that does
    // nothing at all.
    check(UsageMonitor.arrival(passInFlight: false, interactive: true) == .start,
          "with nothing running, a press goes straight out")
    check(UsageMonitor.arrival(passInFlight: false, interactive: false) == .start,
          "and so does a tick")
    check(UsageMonitor.arrival(passInFlight: true, interactive: true) == .queue,
          "a press arriving mid-pass waits for its turn rather than being lost")
    check(UsageMonitor.arrival(passInFlight: true, interactive: false) == .drop,
          "but a tick is worth dropping, since the pass will answer it anyway")
    // Opening the dropdown is no press, and used to be dropped like a tick —
    // so the figure someone opened it to see was whatever the timer's pass
    // happened to reuse.
    check(UsageMonitor.arrival(passInFlight: true, interactive: false, freshness: .recent) == .queue,
          "opening the dropdown mid-pass waits for its turn too")
    check(UsageMonitor.stronger(.recent, .now) == .now && UsageMonitor.stronger(.cached, .recent) == .recent,
          "two requests waiting on one pass become one request for the stronger")

    // An account in use moves while nobody looks; one closed does not.
    check(!UsageMonitor.mayUseCache(age: 150, freshness: .cached, running: true),
          "an open Claude's figure is asked for again within a couple of minutes")
    check(UsageMonitor.mayUseCache(age: 150, freshness: .cached, running: false),
          "while a closed one keeps the five-minute interval")
    check(UsageMonitor.activeInterval >= 60,
          "and even an open one is not asked more than once a minute by the timer")

    // The profile's own record can be newer than the last live answer.
    let fetched = Date()
    check(UsageMonitor.prefersLocal(liveFetched: fetched, localSampled: fetched.addingTimeInterval(30)),
          "a record the profile wrote after the last live answer is the better figure")
    check(!UsageMonitor.prefersLocal(liveFetched: fetched, localSampled: fetched.addingTimeInterval(-30)),
          "and an older one is not")
    check(!UsageMonitor.prefersLocal(liveFetched: fetched, localSampled: nil),
          "and no record at all leaves the live answer standing")

    // That record guesses its resets from when it sampled; the service's stand.
    let said = UsageAPI.Reading(fiveHour: 10, week: 40, fiveHourReset: fetched.addingTimeInterval(3_600),
                                weekReset: fetched.addingTimeInterval(86_400), fable: 7,
                                fableReset: fetched.addingTimeInterval(86_400))
    let own = Graft.Usage(fiveHour: 12, week: 41, organization: "org", sampled: fetched.addingTimeInterval(30),
                          fiveHourReset: nil, weekReset: fetched.addingTimeInterval(6 * 86_400))
    let kept = UsageMonitor.keepingResets(of: said, in: own)
    check(kept.week == 41 && kept.fiveHour == 12 && kept.sampled == own.sampled,
          "a newer record of the profile's own keeps its figures")
    check(kept.weekReset == said.weekReset && kept.fiveHourReset == said.fiveHourReset,
          "and takes its resets from what the service last said, not from when it happened to sample")
    check(kept.fable == 7 && kept.fableReset == said.fableReset,
          "with the one model's week it never records")
    var later = own
    later.sampled = fetched.addingTimeInterval(2 * 86_400)
    check(UsageMonitor.keepingResets(of: said, in: later).weekReset == own.weekReset,
          "a reset the service named that has since passed gives way to the record's own")

    // Switching to a Claude is switching to that account.
    let main = Graft.mainProfile
    let two = Graft.applicationSupport.appending(path: "Claude-2")
    let twenty = Graft.applicationSupport.appending(path: "Claude-20")
    let binary = Graft.claudeApp.appending(path: "Contents/MacOS/Claude").path
    check(UsageMonitor.profile(launchedBy: "\(binary) --user-data-dir=\(two.path)", among: [main, twenty, two])?.path
            == two.path,
          "a Claude brought forward is matched to the profile it was launched on")
    check(UsageMonitor.profile(launchedBy: binary, among: [main, two])?.path == main.path,
          "one launched with no profile at all is Claude's own")
    check(UsageMonitor.profile(launchedBy: "\(binary) Helper --user-data-dir=\(two.path)", among: [two]) == nil,
          "and a helper process is nobody's account")

    // Without backoff a refused call would be retried on the next tick, turning
    // one failure into a hundred and twenty attempts an hour.
    let first = UsageMonitor.retryDelay(afterFailures: 1, retryAfter: nil)
    let second = UsageMonitor.retryDelay(afterFailures: 2, retryAfter: nil)
    let fifth = UsageMonitor.retryDelay(afterFailures: 5, retryAfter: nil)
    check(first >= 60, "the first failure waits at least a minute")
    check(second > first, "and each further one waits longer")
    check(fifth >= 1800, "settling at half an hour")
    check(UsageMonitor.retryDelay(afterFailures: 50, retryAfter: nil) == fifth,
          "the wait is capped rather than growing without end")

    check(UsageMonitor.retryDelay(afterFailures: 1, retryAfter: 900) == 900,
          "a Retry-After from the service is honoured exactly")
    check(UsageMonitor.retryDelay(afterFailures: 4, retryAfter: 30) >= 60,
          "a suspiciously short one is still floored at a minute")

    let now = Date()
    check(UsageMonitor.mayAttempt(now: now, until: nil, interactive: false, serverAsked: false),
          "nothing outstanding means go ahead")
    check(!UsageMonitor.mayAttempt(now: now, until: now.addingTimeInterval(300),
                                   interactive: false, serverAsked: false),
          "a background pass waits its turn")
    check(UsageMonitor.mayAttempt(now: now, until: now.addingTimeInterval(300),
                                  interactive: true, serverAsked: false),
          "a person pressing refresh may skip our own wait")
    check(!UsageMonitor.mayAttempt(now: now, until: now.addingTimeInterval(300),
                                   interactive: true, serverAsked: true),
          "but not one the service asked for")
    check(UsageMonitor.mayAttempt(now: now, until: now.addingTimeInterval(-1),
                                  interactive: false, serverAsked: true),
          "and an expired wait releases either way")

    // Only the service's own answer is the service's wait. A failure after a
    // Retry-After that carries none starts a wait a press may skip again.
    check(UsageMonitor.waitAsked(by: UsageAPI.Failure.http(429, retryAfter: 900)) == 900,
          "a refusal that says how long to wait is the service asking")
    check(UsageMonitor.waitAsked(by: UsageAPI.Failure.http(500, retryAfter: nil)) == nil
            && UsageMonitor.waitAsked(by: URLError(.timedOut)) == nil,
          "and one that does not, or no answer at all, asks nothing of a press")

    // A failure on this Mac is not the service failing, and waiting longer
    // between tries fixes none of them.
    let local: [ClaudeCredentials.Failure] = [.notSignedIn, .expired, .configUnreadable,
                                              .noKeychainAccess, .keychainDeclined]
    check(local.allSatisfy { !UsageMonitor.cameFromService($0) },
          "a login that cannot be read here is retried on the next pass, with no backoff")
    check(UsageMonitor.cameFromService(UsageAPI.Failure.http(503, retryAfter: nil))
            && UsageMonitor.cameFromService(UsageAPI.Failure.unreadable)
            && UsageMonitor.cameFromService(URLError(.notConnectedToInternet)),
          "while an answer from the service, or none, backs off as before")
    let anthropic = L10n.text("Anthropic didn't answer")
    check(local.allSatisfy { UsageMonitor.failureLine($0) != anthropic },
          "and a local failure never reads as Anthropic not answering")
    check(UsageMonitor.failureLine(URLError(.timedOut)) == anthropic,
          "which is kept for the service")
}

// MARK: - Telling instances apart

section("Which Claude is running")

func matches(_ pattern: String, _ command: String) -> Bool {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
    let range = NSRange(command.startIndex..., in: command)
    return regex.firstMatch(in: command, range: range) != nil
}

do {
    let main = support.appending(path: "Claude")
    let second = support.appending(path: "Claude-2")

    let mainPattern = Graft.dataDirPattern(for: main)
    let secondPattern = Graft.dataDirPattern(for: second)

    let runningSecond = "/Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(second.path)"
    // One profile's path sits inside another's, so an unanchored match made
    // every shorter-named profile look like it was running.
    check(matches(secondPattern, runningSecond), "a profile matches its own instance")
    check(!matches(mainPattern, runningSecond),
          "and not one whose folder merely starts with the same name")

    let runningMainWithFlag = "/Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(main.path)"
    check(matches(mainPattern, runningMainWithFlag), "an exact path still matches")
    check(matches(mainPattern, runningMainWithFlag + " --other-flag"),
          "including when further arguments follow")

    // Paths land inside a regex, so anything special in them has to be quoted.
    let awkward = support.appending(path: "Claude (work)")
    check(matches(Graft.dataDirPattern(for: awkward),
                  "Claude --user-data-dir=\(awkward.path)"),
          "a folder name with brackets in it still matches itself")
}

do {
    // Claude launched normally carries no --user-data-dir at all, so the main
    // profile cannot be recognised by one.
    check(Graft.isDefaultInstance("/Applications/Claude.app/Contents/MacOS/Claude"),
          "a plain launch is the default instance")
    check(!Graft.isDefaultInstance(
            "/Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=/tmp/Claude-2"),
          "one launched on a profile is not")
    check(!Graft.isDefaultInstance(
            "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper --type=gpu-process"),
          "nor is a helper process")
    check(!Graft.isDefaultInstance(
            "/Users/x/Library/Application Support/Claude/claude-code/2.1.237/claude.app/Contents/MacOS/claude -p hi"),
          "nor the bundled command line, whose path is lowercase")
}

// MARK: - Opening a profile that is already open

section("Showing the Claude that is already there")

do {
    // Claude Desktop never takes Electron's single-instance lock, so a second
    // launch on one --user-data-dir is two processes writing one chat store.
    // Pressing Open twice was all it took, so a profile that is already open
    // has to be shown rather than opened.
    let two = support.appending(path: "Claude-2")
    let running = "/Applications/Claude.app/Contents/MacOS/Claude --user-data-dir=\(two.path)"
    check(Graft.carriesDataDir(running, two), "a Claude on this profile is recognised as being on it")
    check(Graft.carriesDataDir(running + " --enable-logging", two),
          "including when further arguments follow")

    // Profile paths are prefixes of each other, and an unanchored match makes
    // every shorter-named profile look like it is the one running.
    let one = support.appending(path: "Claude")
    check(!Graft.carriesDataDir(running, one),
          "and a shorter profile whose path it starts with is not that profile")
    check(!Graft.carriesDataDir("/Applications/Claude.app/Contents/MacOS/Claude", two),
          "nor is a Claude carrying no profile at all")

    // Only the browser process answers to being brought forward. Every helper
    // Claude starts repeats the same --user-data-dir, which is why the pid
    // cannot come from the pgrep that answers isRunning.
    let helper = "/Applications/Claude.app/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper --type=renderer --user-data-dir=\(two.path)"
    check(Graft.carriesDataDir(helper, two), "a helper carries its profile too")
    check(!Graft.isClaudeProcess(helper), "but a helper is not the Claude to show")
    check(Graft.isClaudeProcess(running), "the browser process is")
    check(!Graft.isClaudeProcess(
            "/Users/x/Library/Application Support/Claude/claude-code/2.1.237/claude.app/Contents/MacOS/claude -p hi"),
          "and neither is the bundled command line")

    // ps rather than pgrep, which leaves out its own ancestors: a Claude that
    // started the process doing the asking is one pgrep will not report.
    let mine = Graft.processes().first { $0.id == getpid() }
    check(mine != nil, "the process list finds the process reading it")
    check(mine?.command.isEmpty == false, "and pairs every pid with the command that started it")

    check(Graft.processIdentifier(of: support.appending(path: "Claude-NeverLaunched")) == nil,
          "a profile nothing is running on has no Claude to show")

    // Claude launched the ordinary way carries no --user-data-dir at all, and
    // that absence is the only mark the main profile has: naming it would
    // start a Claude nothing afterwards recognises as the main one.
    let mainArguments = Graft.launchArguments(for: Graft.mainProfile)
    check(!mainArguments.contains { $0.contains("user-data-dir") },
          "the main profile is launched with no profile named")
    check(Graft.launchArguments(for: two).contains("--user-data-dir=\(two.path)"),
          "and any other profile is launched with its own")
    check(mainArguments.contains("-n"),
          "always as a new instance, since LaunchServices reopens whichever started first")
}

do {
    let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "Sources")
    func read(_ name: String) -> String {
        (try? String(contentsOf: sources.appending(path: name), encoding: .utf8)) ?? ""
    }

    // Handing Claude's own bundle to LaunchServices reopens whichever instance
    // of it started first, and with a shortcut running that is a grafted
    // profile — so Open on the main profile brought a graft forward instead.
    for file in ["App/MainProfileDetail.swift", "App/MenuBarContent.swift"] {
        check(!read(file).contains("openApplication(at: Graft.claudeApp"),
              "\(file) does not ask LaunchServices to pick an instance of Claude")
    }

    // Everything that opens a profile goes through the rule, so there is one
    // place that knows a running profile is shown rather than opened again.
    let appSources = (try? fm.contentsOfDirectory(at: sources.appending(path: "App"),
                                                  includingPropertiesForKeys: nil)) ?? []
    var launchers: [String] = []
    for file in appSources where file.pathExtension == "swift" {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
        if text.contains("Graft.launch(") { launchers.append(file.lastPathComponent) }
    }
    check(launchers.isEmpty, "and nothing in the app launches a Claude without asking who is there")

    // The layout suite walks every SwiftUI surface's accessibility tree and
    // never reaches the status item, which is AppKit's and whose title is a
    // figure that changes on every pass.
    let menuBar = read("App/MenuBarController.swift")
    check(menuBar.contains("setAccessibilityIdentifier(\"status-item\")"),
          "the menu bar item can be asked for by a name that does not change with its figure")
    let conversationsSource = read("App/ConversationsBar.swift")
    check(!conversationsSource.contains("fontWeight(source ==") && !conversationsSource.contains("withAnimation(.easeOut(duration: 0.18)) { source = option }"),
          "choosing All, Desktop or CLI keeps every tab's label where it was, and only the highlight moves")
    check(menuBar.contains("conversations.toggle(from: button, at: chats)") && menuBar.contains("NSEvent.mouseLocation")
            && menuBar.contains("NSAccessibilityCustomAction(name: L10n.text(\"Show Conversations\")")
            && !read("App/ConversationsBar.swift").contains("NSStatusBar.system.statusItem"),
          "a click on the bubbles at the end of the item, told by where the pointer is, opens the conversations, which have no item of their own, and assistive clients reach them as one of its actions")
    check(menuBar.contains("spokenTitle = [borrowed, spoken, drawing?.spoken, updateTip]") && menuBar.contains("setAccessibilityTitle([spokenTitle, next, chat]"),
          "and says in words whose figure it shows, which account answers, what its symbol stands for, which conversation has just begun and where the next one starts")
    check(menuBar.contains("FrontTitle.headline(front: front, answering: answering, entry: pool.entry(of:))")
            && menuBar.contains("statusEntry(front: nil, besides: pool.accountsWeighed())"),
          "the figure beside a Claude is the answering account's, and accounts signed in here are weighed when no Claude is named")
    let switched = menuBar.components(separatedBy: "Shared.frontmost.$profile").dropFirst().first?
        .components(separatedBy: ".store(in:").first ?? ""
    check(switched.contains("self?.showNewChat()") && switched.contains("self?.updateTitle()"),
          "switching apps changes the conversation and the figure without waiting for a relay change")
    check(menuBar.contains("usage.$entries.combineLatest(usage.$accountEntries)"),
          "a lender's own refresh reaches the bar even when no profile's reading changes")
    let dropdownSource = read("App/MenuBarContent.swift")
    check(dropdownSource.contains("AutoSessionToggle(key: pool.autoStartKey(of: account)")
            && read("App/AccountsView.swift").contains("AutoSessionToggle(key: pool.autoStartKey(of: key)"),
          "an account has one Auto-start switch, under every Claude that draws on it and in Shared usage alike")
    let webReader = read("App/WebUsageReader.swift")
    check(!webReader.isEmpty && !webReader.contains("Timer") && dropdownSource.contains("pool.askSignIns()")
            && dropdownSource.contains("pool.askSignIns(pressed: true)")
            && read("App/AccountsView.swift").contains(".onAppear { pool.askSignIns() }"),
          "claude.ai is asked for usage when the dropdown or the accounts page opens or is refreshed, never on a timer")
    check(menuBar.contains("window.setAccessibilityParent(NSApp)"),
          "the open dropdown is among the app's windows, where a client looking for its controls searches")
    check(!menuBar.contains("setAccessibilityWindows("),
          "and the app's own list of windows is never replaced, which clearing again leaves empty")
}

section("Opening the selected shortcut")
do {
    var shortcut = Shortcut(name: "Selected", source: .own)
    shortcut.installedName = shortcut.name
    let original = try! Installer.install(shortcut, sourceDir: nil)
    check(try! ProfileOpener.destination(profile: shortcut.profileDir, shortcut: shortcut) == .shortcut(original),
          "opening an installed shortcut selects its own bundle")
    shortcut.name = "Unsaved name"
    check(ProfileOpener.bundle(for: shortcut) == original,
          "editing the display name still finds the previously installed shortcut")
    let renamed = apps.appending(path: "Renamed in Finder.app")
    try! fm.moveItem(at: original, to: renamed)
    check(Installer.installedBundle(for: shortcut).map { Graft.samePath($0, renamed) } == true,
          "the repairs and Delete find a renamed bundle the way Open does")
    let resolved = try! ProfileOpener.destination(profile: shortcut.profileDir, shortcut: shortcut)
    let renamedDestination: Bool
    if case .shortcut(let bundle) = resolved { renamedDestination = Graft.samePath(bundle, renamed) }
    else { renamedDestination = false }
    check(renamedDestination,
          "a Finder rename still opens the profile recorded inside the bundle")
    let other = Shortcut(name: shortcut.name, source: .own)
    let wrong = try! Installer.install(other, sourceDir: nil)
    check(ProfileOpener.bundle(for: shortcut).map { Graft.samePath($0, renamed) } == true,
          "a matching app name cannot redirect the click to another profile")
    try! fm.removeItem(at: renamed)
    check((try? ProfileOpener.destination(profile: shortcut.profileDir, shortcut: shortcut)) == nil,
          "a missing shortcut fails instead of opening the default profile")
    check((try? ProfileOpener.destination(profile: shortcut.profileDir, shortcut: nil)) == nil,
          "a stale menu entry cannot fall back to the default profile either")
    check((try? ProfileOpener.destination(profile: other.profileDir, shortcut: shortcut)) == nil,
          "a shortcut for a different profile is refused")
    check(try! ProfileOpener.destination(profile: Graft.mainProfile, shortcut: nil) == .main,
          "only the actual default profile selects the default launch route")
    try! Data("broken".utf8).write(to: wrong.appending(path: "Contents/Resources/graft.json"))
    check(ProfileOpener.bundle(for: other) == nil,
          "an unreadable profile description is not trusted because its name matches")
    try? fm.removeItem(at: wrong)

    // The folder field saved every keystroke into the list, which every
    // launcher and the next start read as the profile the shortcut opens.
    let detail = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/ShortcutDetail.swift"), encoding: .utf8)) ?? ""
    check(!detail.contains("text: $shortcut.folder") && detail.contains("folderDraft = typed"),
          "a created shortcut's folder edit waits for Update instead of going straight into the list")
    check(detail.contains("let previous = shortcut") && detail.contains("replacing: previous")
            && detail.contains("store.recordInstallation(target, among: list, publish: publish)"),
          "and Update hands the installer the shortcut as it was, so the old app is the one replaced")

    do {
        let edited = ShortcutStore()
        let original = edited.shortcuts
        defer { edited.shortcuts = original }
        var target = Shortcut(name: "Before", source: .own)
        edited.shortcuts = [target]
        let before = edited.shortcuts
        edited.shortcuts[0].stopAskingChatsFor = "account"
        target.name = "After"
        target.folder = "Claude-After"
        var writes: [[Shortcut]] = []
        let watch = edited.$savedShortcuts.dropFirst().sink { writes.append($0) }
        try! edited.recordInstallation(target, among: before) {}
        watch.cancel()
        target.installedName = target.name
        target.stopAskingChatsFor = "account"
        check(edited.shortcut(target.id) == target && writes == [[target]] && ShortcutStore().shortcuts == [target],
              "a completed Update saves the folder and both names in one change while keeping a later choice")
        let draft = Shortcut(name: "Unrelated draft")
        edited.shortcuts.append(draft)
        var accepted = false
        try? edited.recordInstallation(target, among: [target]) { accepted = true }
        check(accepted && ShortcutStore().shortcuts == [target, draft],
              "adding an unrelated draft during signing leaves it in the list and allows the update")
        var conflicting = target
        conflicting.folder = draft.folder
        accepted = false
        try? edited.recordInstallation(conflicting, among: [target]) { accepted = true }
        check(!accepted && ShortcutStore().shortcuts == [target, draft],
              "a draft that took the requested folder during signing prevents publication")
        edited.shortcuts = []
        var published = false
        try? edited.recordInstallation(target, among: [target]) { published = true }
        check(!published && ShortcutStore().shortcuts.isEmpty,
              "a late Update does not bring a removed shortcut back")
    }

    // Create and Update end in a mirror pass, which on a newly shared profile
    // copies every chat both ways; on the main thread the window stopped
    // answering for as long as that took.
    let pressed = detail.components(separatedBy: "private func install()").dropFirst().first?
        .components(separatedBy: "private func refresh(").first ?? ""
    if let away = pressed.range(of: "DispatchQueue.global"),
       let call = pressed.range(of: "try Installer.install("),
       let back = pressed.range(of: "DispatchQueue.main.async") {
        check(away.lowerBound < call.lowerBound && call.lowerBound < back.lowerBound,
              "Create and Update write the shortcut off the main thread and answer on it")
    } else {
        check(false, "Create and Update write the shortcut off the main thread and answer on it")
    }
    check(pressed.contains("guard !installing") && detail.contains(".disabled(installing)")
            && detail.contains("ProgressView().controlSize(.small) } }"),
          "with the button held and a spinner in it until the answer comes back")
}

do {
    let saved = Graft.applicationSupportOverride
    Graft.applicationSupportOverride = root.appending(path: "shortcut-registration")
    defer { Graft.applicationSupportOverride = saved }
    let store = ShortcutStore()
    var original = Shortcut(name: "Register safely", source: .own)
    original.installedName = original.name
    store.shortcuts = [original]
    let old = try! Installer.install(original, sourceDir: nil)
    let settings = old.appending(path: "Contents/Resources/graft.json")
    let oldData = try! Data(contentsOf: settings)
    let source = Graft.mainProfile
    let org = source.appending(path: "claude-code-sessions/ORG/ONE")
    try! fm.createDirectory(at: org, withIntermediateDirectories: true)
    try! Data(#"{"lastKnownAccountUuid":"ORG"}"#.utf8).write(to: source.appending(path: "config.json"))
    try! Data("{}".utf8).write(to: org.appending(path: "local_never.json"))
    let list = Graft.shortcutsFile
    let backup = list.appendingPathExtension("saved")
    var target = original
    target.folder = "Claude-Register-Safely-Next"
    target.source = .main
    store.shortcuts[0].source = .main
    let snapshot = store.shortcuts
    try! ManualUpdates.setEnabled(true, profiles: [Graft.mainProfile, original.profileDir])
    let priorPolicies = Set(try! ManualUpdates.readState().changes.keys)
    let newPolicy = try! ManualUpdates.library(for: target.profileDir)

    func update(_ target: Shortcut, refuseSave: Bool) throws -> URL {
        try Installer.install(target, sourceDir: source, replacing: original, among: snapshot) { publish in
            try store.recordInstallation(target, among: snapshot) {
                try publish()
                if refuseSave {
                    try fm.moveItem(at: list, to: backup)
                    try fm.createSymbolicLink(at: list, withDestinationURL: backup)
                }
            }
        }
    }

    for name in [original.name, "Register safely renamed"] {
        target.name = name
        let result = try? update(target, refuseSave: true)
        check(result == nil && Graft.isSymlink(list) && (try? Data(contentsOf: settings)) == oldData
              && ShortcutStore().shortcuts == snapshot && store.shortcuts == snapshot,
              "a failed list write restores the previous shortcut and leaves the saved folder alone")
        check((name == original.name || !Graft.exists(Installer.bundleURL(for: target)))
              && !Graft.exists(target.profileDir) && Graft.loadMirrorState().pairs.isEmpty,
              "a failed update leaves behind neither a renamed app nor an applied graft")
        check(!Graft.exists(newPolicy) && Set(try! ManualUpdates.readState().changes.keys) == priorPolicies,
              "a failed update releases only the protection requested for the new folder")
        try! fm.removeItem(at: list)
        try! fm.moveItem(at: backup, to: list)
    }

    let installed = try! update(target, refuseSave: false)
    guard let current = store.shortcut(target.id) else { fatalError("the shortcut disappeared") }
    check(Installer.describedProfile(of: installed)?.path == current.profileDir.path
          && current.folder == target.folder && !Graft.exists(old) && ShortcutStore().shortcuts == store.shortcuts
          && Graft.exists(newPolicy),
          "a successful retry saves the new app and folder together")
    try! fm.moveItem(at: source, to: source.appendingPathExtension("backing"))
    try! fm.createSymbolicLink(at: source, withDestinationURL: source.appendingPathExtension("backing"))
    var refused = false
    do { _ = try ProfileOpener.destination(profile: current.profileDir, shortcut: current) }
    catch ProfileOpener.Failure.invalidSource(let path) { refused = path == source.path }
    catch {}
    check(refused, "Open reports the linked source from the installed app before launching it")
    try? fm.removeItem(at: installed)
}

// MARK: - Profiles lost during Claude's update restart

section("Bringing back the profile an update left behind")

do {
    let profile = makeProfile("Claude-Update-Recovery", account: nil)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func marker(_ seconds: TimeInterval = 1) -> UpdateRelaunchMarker {
        UpdateRelaunchMarker(ts: now.addingTimeInterval(seconds).timeIntervalSince1970 * 1000,
                            windowVisible: true)
    }
    func sample(running: Bool, mark: UpdateRelaunchMarker? = nil,
                pid: pid_t = 123) -> UpdateRecovery.Sample {
        UpdateRecovery.Sample(name: "Claude 2", profile: profile,
                              pids: running ? [pid] : [], marker: mark)
    }
    func ready(_ events: [UpdateRecovery.Event]) -> [UpdateRecovery.Request] {
        events.compactMap { if case .ready(let request) = $0 { return request }; return nil }
    }
    func restored(_ events: [UpdateRecovery.Event]) -> Bool {
        events.contains { if case .restored = $0 { return true }; return false }
    }
    func failed(_ events: [UpdateRecovery.Event]) -> Bool {
        events.contains { if case .failed = $0 { return true }; return false }
    }
    func cancelled(_ events: [UpdateRecovery.Event]) -> Bool {
        events.contains { if case .cancelled = $0 { return true }; return false }
    }
    let afterQuit = now.addingTimeInterval(2)
    let afterGrace = afterQuit.addingTimeInterval(UpdateRecovery.grace)
    let fresh = marker()

    check(fresh.isFresh(at: afterQuit), "Claude's millisecond timestamp identifies a fresh restart")
    check(!marker(3).isFresh(at: afterQuit), "a timestamp in the future cannot authorize a launch")
    check(!marker(-300).isFresh(at: now), "a marker five minutes old has expired")
    check(!UpdateRelaunchMarker(ts: .infinity, windowVisible: true).isFresh(at: now),
          "an infinite timestamp cannot authorize a launch")
    check(!UpdateRelaunchMarker(ts: fresh.ts, navOnly: true).isFresh(at: afterQuit),
          "navigation-only relaunches are not mistaken for stealth updates")
    check(!UpdateRelaunchMarker(ts: fresh.ts).isFresh(at: afterQuit),
          "an unfamiliar marker without window state cannot authorize a launch")
    check(UpdateRelaunchMarker(ts: fresh.ts, windowVisible: false).isFresh(at: afterQuit),
          "a hidden profile is still restored after an update")

    let markerFile = profile.appending(path: "stealth-relaunch")
    check(UpdateRelaunchMarker.read(from: profile) == nil, "a missing marker is not an update")
    try! Data("{\"ts\":".utf8).write(to: markerFile)
    check(UpdateRelaunchMarker.read(from: profile) == nil, "a partially written marker is left for a later pass")
    try! Data("{\"ts\":true,\"windowVisible\":true}".utf8).write(to: markerFile)
    check(UpdateRelaunchMarker.read(from: profile) == nil, "a boolean is not read as a timestamp")
    let payload = "{\"ts\":\(fresh.ts),\"windowVisible\":true,\"navEntries\":[{\"url\":\"saved-navigation\"}],\"navIndex\":0}"
    try! Data(payload.utf8).write(to: markerFile)
    check(UpdateRelaunchMarker.read(from: profile) == fresh, "Claude's navigation fields do not prevent reading its marker")
    check((try! Data(contentsOf: markerFile)) == Data(payload.utf8),
          "reading the marker leaves the navigation for Claude to restore")

    var recovery = UpdateRecovery()
    check(recovery.observe([sample(running: false, mark: fresh)], at: afterGrace).isEmpty,
          "starting Graft beside a closed profile does not bring it back")
    _ = recovery.observe([sample(running: true)], at: now)
    check(recovery.observe([sample(running: false)], at: afterQuit).isEmpty,
          "an ordinary quit creates no recovery request")
    check(recovery.observe([sample(running: false)], at: afterGrace).isEmpty,
          "waiting after an ordinary quit does not reopen it either")

    for (description, mark) in [("stale", marker(-400)), ("future", marker(200)),
                                 ("written after the quit", marker(3))] {
        var state = UpdateRecovery()
        _ = state.observe([sample(running: true)], at: now)
        _ = state.observe([sample(running: false, mark: mark)], at: afterQuit)
        check(ready(state.observe([sample(running: false, mark: mark)], at: afterGrace)).isEmpty,
              "a marker \(description) cannot turn a quit into an update")
    }

    var leftover = UpdateRecovery()
    _ = leftover.observe([sample(running: true, mark: marker(-1))], at: now)
    _ = leftover.observe([sample(running: false, mark: marker(-1))], at: afterQuit)
    check(leftover.observe([sample(running: false, mark: marker(-1))], at: afterGrace).isEmpty,
          "a fresh marker already present when monitoring began is not a new update")

    recovery = UpdateRecovery()
    _ = recovery.observe([sample(running: true)], at: now)
    check(recovery.observe([sample(running: false, mark: fresh)], at: afterQuit).isEmpty,
          "Claude gets time to finish its own relaunch first")
    check(recovery.observe([sample(running: false, mark: fresh)], at: afterGrace,
                           installerRunning: true).isEmpty,
          "a profile is not opened while ShipIt is replacing the bundle")
    let requests = ready(recovery.observe([sample(running: false, mark: fresh)], at: afterGrace))
    check(requests.count == 1, "a running profile lost during an update is reopened once installation finishes")
    if let request = requests.first {
        check(request.profile == profile, "recovery names the lost profile rather than the default Claude")
        check(recovery.observe([sample(running: false, mark: fresh)], at: afterGrace).isEmpty,
              "a pending request is not offered on every tick")
        check(recovery.started(request, at: afterGrace), "the recovery launch can be claimed once")
        check(!recovery.started(request, at: afterGrace), "a second click cannot claim the same launch")
        check(recovery.observe([sample(running: false)], at: afterGrace.addingTimeInterval(5)).isEmpty,
              "a consumed marker does not count as a successful launch")
        check(restored(recovery.observe([sample(running: true, mark: fresh, pid: 456)],
                                         at: afterGrace.addingTimeInterval(6))),
              "success is reported only when the profile's process is seen")
        _ = recovery.observe([sample(running: false, mark: fresh)], at: afterGrace.addingTimeInterval(7))
        check(recovery.observe([sample(running: false, mark: fresh)], at: afterGrace.addingTimeInterval(30)).isEmpty,
              "quitting the recovered profile stays closed even if its old marker survives")
    }

    var selfRestart = UpdateRecovery()
    _ = selfRestart.observe([sample(running: true)], at: now)
    _ = selfRestart.observe([sample(running: false, mark: fresh)], at: afterQuit)
    check(selfRestart.observe([sample(running: true, pid: 456)], at: afterQuit.addingTimeInterval(5)).isEmpty,
          "Claude preserving its own profile argument needs no recovery")
    check(selfRestart.observe([sample(running: true, pid: 456)], at: afterGrace).isEmpty,
          "an already restored profile is never launched a second time")

    func pendingRecovery() -> (UpdateRecovery, UpdateRecovery.Request) {
        var state = UpdateRecovery()
        _ = state.observe([sample(running: true)], at: now)
        _ = state.observe([sample(running: false, mark: fresh)], at: afterQuit)
        let request = ready(state.observe([sample(running: false, mark: fresh)], at: afterGrace)).first!
        return (state, request)
    }
    var (interrupted, unoffered) = pendingRecovery()
    interrupted.retryOffer(unoffered)
    check(!interrupted.started(unoffered, at: afterGrace),
          "an unreadable final process check cannot authorize a recovery launch")
    let later = afterGrace.addingTimeInterval(5)
    let pending = sample(running: false, mark: fresh)
    check(interrupted.observe([pending], at: later, installerRunning: true).isEmpty,
          "a recovery waiting for another process check still waits for the installer")
    let retried = ready(interrupted.observe([pending], at: later))
    check(retried.count == 1 && retried.first?.marker == fresh,
          "a failed process check before the first offer leaves recovery for the next pass")
    var (failure, request) = pendingRecovery()
    _ = failure.started(request, at: afterGrace)
    failure.retryOffer(request)
    check(failure.observe([pending], at: later).isEmpty,
          "a launch already claimed cannot be offered a second time")
    let timeout = afterGrace.addingTimeInterval(UpdateRecovery.launchTimeout)
    check(failed(failure.observe([sample(running: false, mark: fresh)], at: timeout)),
          "a launch without a returning process reports failure after a bounded wait")
    check(failure.observe([sample(running: false, mark: fresh)], at: timeout.addingTimeInterval(30)).isEmpty,
          "a failed launch does not become an endless restart loop")

    var (declined, declinedRequest) = pendingRecovery()
    declined.dismiss(declinedRequest)
    check(!declined.started(declinedRequest, at: afterGrace), "a dismissed request can no longer start a profile")
    check(declined.observe([sample(running: false, mark: fresh)], at: afterGrace).isEmpty,
          "leaving a profile closed does not ask again for the same update")

    var (removed, _) = pendingRecovery()
    check(cancelled(removed.observe([], at: afterGrace)), "removing a shortcut cancels its pending recovery")
    var (expired, _) = pendingRecovery()
    check(cancelled(expired.observe([sample(running: false, mark: fresh)], at: now.addingTimeInterval(400))),
          "a recovery question expires with the marker that justified it")
    var (manual, _) = pendingRecovery()
    check(cancelled(manual.observe([sample(running: true, pid: 789)], at: afterGrace)),
          "opening the shortcut by hand clears a recovery question without claiming credit")

    var linked = UpdateRecovery()
    var two = sample(running: true)
    let threeProfile = makeProfile("Claude-Update-Three", account: nil)
    var three = UpdateRecovery.Sample(name: "Claude 3", profile: threeProfile, pids: [789])
    two.openNeighbours = [threeProfile.path: "Claude 3"]
    two.defaultPIDs = [10]
    _ = linked.observe([two, three], at: now)
    two.pids = []; two.marker = fresh; two.defaultPIDs = [10, 11]
    three.pids = []; three.marker = fresh
    _ = linked.observe([two, three], at: afterQuit)
    let both = ready(linked.observe([two, three], at: afterGrace))
    check(Set(both.map(\.profile)) == [profile, threeProfile], "two profiles lost together are each recovered on their own directory")
    if let request = both.first(where: { $0.profile == profile }) {
        check(UpdateRecovery.newSharers(for: request, in: two).isEmpty,
              "a linked profile already open before the update does not require another confirmation")
        two.openNeighbours[Graft.mainProfile.path] = "Claude"
        check(UpdateRecovery.newSharers(for: request, in: two) == ["Claude"],
              "a default Claude newly reading shared chats requires confirmation")
        check(request.previousDefaultPIDs == [10], "the default Claude that was already open is kept out of the extra-instance offer")
        two.openNeighbours = [threeProfile.path: "Claude 3"]
        check(UpdateRecovery.newSharers(for: request, in: two).isEmpty,
              "a separate default profile such as Ollama does not block recovery of the linked pair")
    }

    let arguments = Graft.launchArguments(for: profile, inBackground: true)
    check(arguments.contains("-g") && arguments.contains("-n"),
          "recovery opens a new instance in the background")
    check(arguments.contains("--user-data-dir=\(profile.path)"),
          "the background launch keeps the exact profile path, including spaces")
    check(!Graft.launchArguments(for: profile).contains("-g"),
          "opening a shortcut by hand keeps its normal foreground behavior")
}

// MARK: - Keeping workflows out of automatic update restarts

section("Choosing when Claude updates")

do {
    let originalSupport = Graft.applicationSupportOverride
    Graft.applicationSupportOverride = support.appending(path: "ManualUpdates")
    defer { Graft.applicationSupportOverride = originalSupport }
    let main = Graft.mainProfile
    let two = Graft.applicationSupport.appending(path: "Claude-2")
    let three = Graft.applicationSupport.appending(path: "Claude-3")
    let profiles = [main, two, three]
    func write(_ object: [String: Any], to file: URL) {
        try! fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: file, options: .atomic)
    }
    func read(_ file: URL) -> [String: Any] {
        (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    func selected(_ profile: URL) -> URL {
        let library = try! ManualUpdates.library(for: profile)
        let id = read(library.appending(path: "_meta.json"))["appliedId"] as! String
        return library.appending(path: id + ".json")
    }
    func refuses(_ action: () throws -> Void) -> Bool {
        do { try action(); return false } catch { return true }
    }
    check(try! !ManualUpdates.readState().enabled, "manual updates are opt-in")
    try! ManualUpdates.synchronize(profiles)
    check(!Graft.exists(ManualUpdates.stateFile), "normal launches do not create update policy state")
    check((try! ManualUpdates.library(for: main)).path.hasSuffix("Claude-3p/configLibrary"),
          "the default Claude reads its policy from its configuration library")
    check((try! ManualUpdates.library(for: two)).path.hasSuffix("Claude-2-3p/configLibrary"),
          "a shortcut has its own policy location rather than borrowing Claude 1's")
    check(try! ManualUpdates.library(for: Graft.applicationSupport.appending(path: "Claude-3p"))
          == ManualUpdates.library(for: main), "an existing third-party profile is not given a second suffix")
    check(refuses { _ = try ManualUpdates.library(for: root.appending(path: "Elsewhere")) },
          "a profile outside Application Support is not modified")

    let relocatedSupport = root.appending(path: "RelocatedSupport")
    let supportAlias = root.appending(path: "SupportAlias")
    try! fm.createDirectory(at: relocatedSupport, withIntermediateDirectories: true)
    try! fm.createSymbolicLink(at: supportAlias, withDestinationURL: relocatedSupport)
    Graft.applicationSupportOverride = supportAlias
    check(!refuses { _ = try ManualUpdates.library(for: Graft.mainProfile) },
          "a new policy directory works when Application Support has a filesystem alias")
    Graft.applicationSupportOverride = support.appending(path: "ManualUpdates")

    let library = try! ManualUpdates.library(for: main)
    let configID = UUID().uuidString.lowercased()
    let configFile = library.appending(path: configID + ".json")
    let metadataFile = library.appending(path: "_meta.json")
    write(["appliedId": configID, "entries": [["id": configID, "name": "Local provider"]]], to: metadataFile)
    let originalMetadata = try! Data(contentsOf: metadataFile)
    write(["inferenceProvider": "gateway", "inferenceGatewayApiKey": "private-fixture-value",
           "inferenceGatewayBaseUrl": "http://127.0.0.1:11436", "disableAutoUpdates": false], to: configFile)
    write(["login": "unchanged"], to: two.appending(path: "config.json"))
    let login = try! Data(contentsOf: two.appending(path: "config.json"))
    try! ManualUpdates.setEnabled(true, profiles: profiles)
    check(try! ManualUpdates.readState().enabled, "enabling manual updates is remembered for future launches")
    for profile in profiles {
        check(read(selected(profile))["disableAutoUpdates"] as? Bool == true,
              "automatic updates are disabled for \(profile.lastPathComponent)")
    }
    check(read(configFile)["inferenceProvider"] as? String == "gateway"
          && read(configFile)["inferenceGatewayBaseUrl"] as? String == "http://127.0.0.1:11436",
          "the local provider and its endpoint are preserved")
    check(read(configFile)["inferenceGatewayApiKey"] as? String == "private-fixture-value",
          "provider credentials are not replaced")
    check(try! Data(contentsOf: metadataFile) == originalMetadata,
          "an existing selected configuration and its metadata stay in place")
    check(try! Data(contentsOf: two.appending(path: "config.json")) == login,
          "the profile's login file is not touched")
    check(!(try! String(contentsOf: ManualUpdates.stateFile)).contains("private-fixture-value"),
          "the undo record holds only update settings, never a copy of credentials")
    let originalChanges = try! ManualUpdates.readState().changes.count
    let before = try! fm.attributesOfItem(atPath: configFile.path)[.modificationDate] as! Date
    try! ManualUpdates.synchronize(profiles)
    check(try! ManualUpdates.readState().changes.count == originalChanges,
          "opening the same profiles again keeps their original undo records")
    check(try! fm.attributesOfItem(atPath: configFile.path)[.modificationDate] as? Date == before,
          "a policy already in place is not rewritten underneath another running Claude")

    let later = Graft.applicationSupport.appending(path: "Claude-Later")
    try! ManualUpdates.synchronize([later])
    check(read(selected(later))["disableAutoUpdates"] as? Bool == true,
          "a shortcut created after manual mode was enabled is protected too")
    let gone = Graft.applicationSupport.appending(path: "Claude-Gone")
    try! ManualUpdates.synchronize([gone])
    let goneLibrary = try! ManualUpdates.library(for: gone)
    try! ManualUpdates.release(allBut: profiles + [later])
    check(!Graft.exists(goneLibrary.deletingLastPathComponent())
          && !(try! ManualUpdates.readState().changes.values.contains { $0.folder == "Claude-Gone-3p" }),
          "a deleted shortcut's policy folder and undo record go with it")
    check(read(selected(later))["disableAutoUpdates"] as? Bool == true
          && read(configFile)["disableAutoUpdates"] as? Bool == true,
          "and every Claude that is still here keeps its policy")
    var edited = read(configFile)
    edited["deploymentDisplayName"] = "Renamed while protected"
    write(edited, to: configFile)
    try! ManualUpdates.setEnabled(false, profiles: profiles)
    check(read(configFile)["disableAutoUpdates"] as? Bool == false,
          "turning manual mode off restores the previous automatic-update setting")
    check(read(configFile)["deploymentDisplayName"] as? String == "Renamed while protected",
          "restoring updates preserves other configuration edits made meanwhile")
    check(!Graft.exists((try! ManualUpdates.library(for: two)).appending(path: "_meta.json")),
          "the temporary update-only selection is removed on disable")
    check(!Graft.exists((try! ManualUpdates.library(for: two)).deletingLastPathComponent()),
          "an empty policy folder created by manual mode does not remain as a ghost profile")
    check(!Graft.exists((try! ManualUpdates.library(for: later)).appending(path: "_meta.json")),
          "restoration also covers a profile no longer included in the shortcut list")
    check(try! ManualUpdates.readState().changes.isEmpty, "completed restorations leave no outstanding undo records")

    write(["disableAutoUpdates": true, "autoUpdate.disabled": false, "other": "preserved"], to: configFile)
    try! ManualUpdates.setEnabled(true, profiles: [main])
    check(read(configFile)["autoUpdate.disabled"] as? Bool == true,
          "a canonical policy key cannot override the protection with a stale false value")
    try! ManualUpdates.setEnabled(false, profiles: [])
    check(read(configFile)["disableAutoUpdates"] as? Bool == true
          && read(configFile)["autoUpdate.disabled"] as? Bool == false,
          "both existing spellings are restored exactly, including an originally disabled updater")

    write(["disableAutoUpdates": false], to: configFile)
    try! ManualUpdates.setEnabled(true, profiles: [main])
    write(["disableAutoUpdates": true, "autoUpdate.disabled": false], to: configFile)
    try! ManualUpdates.synchronize([main])
    check(read(configFile)["autoUpdate.disabled"] as? Bool == true,
          "a newly added canonical spelling is protected on the next launch too")
    try! ManualUpdates.setEnabled(false, profiles: [])
    check(read(configFile)["disableAutoUpdates"] as? Bool == false
          && read(configFile)["autoUpdate.disabled"] as? Bool == false,
          "the original value of a policy spelling added later is also remembered")

    try! ManualUpdates.setEnabled(true, profiles: [two])
    let twoFile = selected(two)
    write(["disableAutoUpdates": false, "newSetting": "keep"], to: twoFile)
    try! ManualUpdates.setEnabled(false, profiles: [])
    check(read(twoFile)["disableAutoUpdates"] as? Bool == false && read(twoFile)["newSetting"] as? String == "keep",
          "a configuration edited by its owner while protected is retained, including an explicit update change")

    try! ManualUpdates.setEnabled(true, profiles: [main])
    let journal = try! Data(contentsOf: ManualUpdates.stateFile)
    let damaged = Data(String(decoding: journal, as: UTF8.self)
        .replacingOccurrences(of: "disableAutoUpdates", with: "other").utf8)
    try! damaged.write(to: ManualUpdates.stateFile)
    write(["disableAutoUpdates": true, "other": "keep"], to: configFile)
    check(refuses { try ManualUpdates.synchronize([main]) },
          "an undo record naming an unrelated key cannot authorize a policy write")
    check(read(configFile)["other"] as? String == "keep" && (try! Data(contentsOf: ManualUpdates.stateFile)) == damaged,
          "a damaged undo record leaves both the original setting and the journal intact")
    try! journal.write(to: ManualUpdates.stateFile)
    try! ManualUpdates.setEnabled(false, profiles: [])

    let broken = Graft.applicationSupport.appending(path: "Claude-Broken")
    let brokenMeta = (try! ManualUpdates.library(for: broken)).appending(path: "_meta.json")
    try! fm.createDirectory(at: brokenMeta.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data("{partial".utf8).write(to: brokenMeta)
    check(refuses { try ManualUpdates.setEnabled(true, profiles: [broken]) },
          "an unreadable configuration list cannot be replaced with an empty one")
    check(try! Data(contentsOf: brokenMeta) == Data("{partial".utf8), "the unreadable list is left intact")
    write(["appliedId": "../../outside", "entries": []], to: brokenMeta)
    check(refuses { try ManualUpdates.synchronize([broken]) }, "a selected configuration cannot escape its library")
    write(["appliedId": UUID().uuidString.uppercased(), "entries": []], to: brokenMeta)
    check(refuses { try ManualUpdates.synchronize([broken]) },
          "a configuration id Claude's reader would ignore is not reported as protected")
    write(["hybridPointer": "https://example.invalid/config", "entries": []], to: brokenMeta)
    check(refuses { try ManualUpdates.synchronize([broken]) },
          "a remotely supplied configuration is not presented as locally protected")
    let symlinked = Graft.applicationSupport.appending(path: "Claude-Linked")
    let linkedLibrary = try! ManualUpdates.library(for: symlinked)
    try! fm.createDirectory(at: linkedLibrary.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! fm.createSymbolicLink(at: linkedLibrary, withDestinationURL: library)
    check(refuses { try ManualUpdates.synchronize([symlinked]) },
          "a symlink cannot redirect update-policy writes into another profile")
    let linkedFolder = Graft.applicationSupport.appending(path: "Claude-LinkedFolder-3p")
    try! fm.createSymbolicLink(at: linkedFolder, withDestinationURL: library.deletingLastPathComponent())
    check(refuses { _ = try ManualUpdates.library(for: linkedFolder) },
          "a symlinked policy profile cannot redirect writes into another profile")
    try! ManualUpdates.setEnabled(false, profiles: [])
    try! Data("{partial".utf8).write(to: ManualUpdates.stateFile)
    check(refuses { try ManualUpdates.synchronize([main]) },
          "unreadable undo state stops the write rather than forgetting how to restore settings")
}

// MARK: - Explicit Claude Desktop updates

section("Showing and applying Claude Desktop updates")

do {
    func feed(_ version: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["currentRelease": version, "releases": []])
    }
    check(try! ClaudeUpdateFeed.available(in: feed("1.46388.4"), installed: "1.46388.4") == nil,
          "an installed release is shown as up to date")
    check(try! ClaudeUpdateFeed.available(in: feed("1.46388.10"), installed: "1.46388.9") == "1.46388.10",
          "version numbers compare numerically rather than alphabetically")
    check(try! ClaudeUpdateFeed.available(in: feed("1.40000.1"), installed: "1.46388.4") == nil,
          "a rolled-back feed does not offer to downgrade Claude")
    for invalid in ["", "1.2", "1.2.3.4", "1.2.bad", "1..3", "1.2.-3", "1.2.３", "1.2.3<script>"] {
        do {
            _ = try ClaudeUpdateFeed.available(in: feed(invalid), installed: "1.2.3")
            check(false, "an invalid feed version is rejected: \(invalid)")
        } catch { check(true, "an invalid feed version is rejected: \(invalid)") }
    }
    do {
        _ = try ClaudeUpdateFeed.available(in: Data("<html>Offline</html>".utf8), installed: "1.2.3")
        check(false, "an error page is not reported as up to date")
    } catch { check(true, "an error page is not reported as up to date") }
    let endpoint = ClaudeUpdateFeed.url(version: "1.2.3", deviceID: "fixture&version=0")
    check(endpoint.scheme == "https" && endpoint.host == "api.anthropic.com",
          "availability checks use Claude's own update service")
    check(URLComponents(url: endpoint, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "device_id" }?.value == "fixture&version=0",
          "device identifiers cannot inject another feed parameter")
    let shipIt = Graft.claudeApp.appending(path: "Contents/Frameworks/Squirrel.framework/Versions/A/Resources/ShipIt").path
    check(Graft.isClaudeInstallerProcess(shipIt + " com.anthropic.claudefordesktop.ShipIt"),
          "Claude's native ShipIt process keeps installation pending")
    check(!Graft.isClaudeInstallerProcess("/usr/bin/tail -f /tmp/com.anthropic.claudefordesktop.ShipIt/ShipIt_stderr.log"),
          "reading the updater log cannot block an update forever")
    check(!Graft.isClaudeInstallerProcess("/bin/zsh -c '" + shipIt + " com.anthropic.claudefordesktop.ShipIt'"),
          "a command mentioning the installer is not the installer itself")
    let cachedShipIt = Graft.fm.homeDirectoryForCurrentUser
        .appending(path: "Library/Caches/com.anthropic.claudefordesktop.ShipIt/ShipIt").path
    let isInstaller = Graft.installerProcessCheck()
    check(isInstaller(cachedShipIt) && isInstaller(cachedShipIt + " com.anthropic.claudefordesktop.ShipIt")
            && isInstaller(shipIt + " com.anthropic.claudefordesktop.ShipIt")
            && !isInstaller("/bin/zsh -c '" + shipIt + "'") && !isInstaller(cachedShipIt + "_stderr.log"),
          "a listing's installer check, its paths worked out once, finds ShipIt from Claude or its cache and nothing that names it")

    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let one = ClaudeUpdateFlow.Instance(pid: 101, launched: now.addingTimeInterval(-100))
    let two = ClaudeUpdateFlow.Instance(pid: 102, launched: now.addingTimeInterval(-90))
    let three = ClaudeUpdateFlow.Instance(pid: 103, launched: now.addingTimeInterval(-80))
    let helper = ClaudeUpdateFlow.Instance(pid: 104, launched: now)
    let all: Set<ClaudeUpdateFlow.Instance> = [one, two, three]
    func flow() -> ClaudeUpdateFlow { ClaudeUpdateFlow(target: "1.2.4", original: all, phaseStarted: now) }
    func sample(_ instances: Set<ClaudeUpdateFlow.Instance>, helper: ClaudeUpdateFlow.Instance? = nil,
                installed: String = "1.2.3", staged: String? = nil, installing: Bool = false) -> ClaudeUpdateFlow.Sample {
        ClaudeUpdateFlow.Sample(instances: instances, helper: helper, installed: installed, staged: staged, installerRunning: installing)
    }
    func failed(_ action: ClaudeUpdateFlow.Action) -> Bool { if case .fail = action { return true }; return false }
    var update = flow()
    check(update.advance(sample([two, three]), at: now) == .wait,
          "closing only Claude 1 cannot start the update while Claude 2 and 3 remain")
    check(update.advance(sample([three]), at: now) == .wait,
          "the updater waits for the final linked instance to exit")
    check(update.advance(sample([]), at: now) == .launch,
          "only a complete shutdown starts the native updater")
    check(update.advance(sample([]), at: now) == .wait,
          "polling cannot launch a second updater")
    check(update.advance(sample([], staged: "1.2.4"), at: now) == .wait,
          "an old staged update does not bypass identifying the new updater process")
    check(update.advance(sample([helper], helper: helper), at: now) == .wait,
          "the native updater gets time to download its release")
    check(update.advance(sample([helper], helper: helper, staged: "1.2.3"), at: now) == .wait,
          "an older staged bundle is not installed as the offered update")
    check(update.advance(sample([helper], helper: helper, staged: "1.2.4"), at: now) == .quitHelper,
          "a prepared update quits only its dedicated updater instance to install")
    check(update.advance(sample([helper], helper: helper, staged: "1.2.4"), at: now) == .wait,
          "the install request is issued once")
    check(update.advance(sample([], installed: "1.2.4", installing: true), at: now) == .wait,
          "a changed version is not success while ShipIt is still installing")
    check(update.advance(sample([], installed: "1.2.4"), at: now) == .complete,
          "success requires the new bundle version and a finished installer")

    update = flow()
    let reused = ClaudeUpdateFlow.Instance(pid: one.pid, launched: now)
    check(failed(update.advance(sample([reused]), at: now)),
          "a reused pid cannot authorize quitting a newly opened Claude")
    update = flow()
    check(failed(update.advance(sample([three]), at: now.addingTimeInterval(90))),
          "a Claude refusing to quit aborts the update without force quitting it")
    update = flow()
    check(update.advance(sample([]), at: now) == .launch, "a retry starts with its own shutdown barrier")
    check(failed(update.advance(sample([one]), at: now)),
          "a Claude reopened after the shutdown stops the update instead of being killed")
    update = flow()
    _ = update.advance(sample([]), at: now)
    check(failed(update.advance(sample([]), at: now.addingTimeInterval(30))),
          "an updater that never starts reports failure")
    update = flow()
    _ = update.advance(sample([]), at: now)
    _ = update.advance(sample([helper], helper: helper), at: now)
    check(failed(update.advance(sample([helper], helper: helper), at: now.addingTimeInterval(1200))),
          "a stalled download does not hold shortcuts closed indefinitely without an error")
    update = flow()
    _ = update.advance(sample([]), at: now)
    _ = update.advance(sample([helper], helper: helper, staged: "1.2.4"), at: now)
    check(failed(update.advance(sample([]), at: now.addingTimeInterval(180))),
          "a quit alone is not mistaken for a successful installation")

    check(ClaudeUpdateResume.decide(sample([helper], helper: helper), target: "1.2.4") == .follow(.downloading),
          "a Graft restarted mid-update follows the updater it finds running")
    check(ClaudeUpdateResume.decide(sample([], installing: true), target: "1.2.4") == .follow(.installing),
          "and the installer it finds running")
    check(ClaudeUpdateResume.decide(sample([], installed: "1.2.4"), target: "1.2.4") == .finished,
          "a run whose version is already in place is finished")
    check(ClaudeUpdateResume.decide(sample([one]), target: "1.2.4") == .abandoned,
          "and one with nothing running and nothing installed is reported unfinished, not started again")
    let updaterSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/ClaudeDesktopUpdater.swift"), encoding: .utf8)) ?? ""

    check(ClaudeUpdateStop.resendsQuit(lastQuit: now.addingTimeInterval(-10), now: now)
            && !ClaudeUpdateStop.resendsQuit(lastQuit: now.addingTimeInterval(-4), now: now),
          "an updater that has not closed is asked again every ten seconds, not every poll")
    check(ClaudeUpdateStop.keepsHiding(stoppingSince: now.addingTimeInterval(-30), now: now)
            && !ClaudeUpdateStop.keepsHiding(stoppingSince: now.addingTimeInterval(-60), now: now),
          "and is no longer kept hidden a minute after the first quit")
    check(updaterSource.contains("ClaudeUpdateStop.resendsQuit(lastQuit: lastQuit, now: now)")
            && updaterSource.contains("guard !showingUpdater else { return }"),
          "the stopping updater is quit again and, once shown, never hidden again")

    let previousSupport = Graft.applicationSupportOverride
    Graft.applicationSupportOverride = support.appending(path: "UpdateGate")
    defer { Graft.applicationSupportOverride = previousSupport }

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ClaudeFeedFixture.self]
    let monitor = ClaudeDesktopUpdater(session: URLSession(configuration: configuration), version: { "1.2.3" })
    func waitForCheck() {
        let deadline = Date().addingTimeInterval(5)
        while (monitor.checking || monitor.isUpdating) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
    monitor.check()
    waitForCheck()
    check(monitor.availableVersion == "1.2.4" && monitor.installedVersion == "1.2.3",
          "the shared window and menu model publishes an available Desktop update")
    check(!monitor.isUpdating && !Graft.exists(ClaudeUpdateGate.file),
          "a background availability check does not start an update or close anything")
    ClaudeFeedFixture.status = 503
    monitor.install()
    waitForCheck()
    check(monitor.problem != nil && !Graft.exists(ClaudeUpdateGate.file),
          "a failed preflight leaves Claude running instead of closing it for an unavailable download")
    ClaudeFeedFixture.status = 200
    ClaudeFeedFixture.response = Data("{\"currentRelease\":\"1.2.3\"}".utf8)
    monitor.install()
    waitForCheck()
    check(monitor.availableVersion == nil && !monitor.isUpdating && !Graft.exists(ClaudeUpdateGate.file),
          "a withdrawn update is rechecked before any Claude is asked to quit")
    ClaudeFeedFixture.response = Data("not json".utf8)
    monitor.check()
    waitForCheck()
    check(monitor.problem != nil && !monitor.checking,
          "a malformed response becomes a visible check error rather than a stuck spinner")

    try! ClaudeUpdateGate.requireLaunchAllowed()
    try! ClaudeUpdateGate.withLaunchPermission {
        check((try? ClaudeUpdateGate.acquire()) == nil,
              "even the first shortcut holds off an update until it has finished launching")
        check((try? ClaudeUpdateGate.withLaunchPermission { true }) == true,
              "a launch does not take the updater's exclusive lock")
    }
    var lease: ClaudeUpdateGate.Lease? = try! ClaudeUpdateGate.acquire()
    check(lease != nil, "an explicit update holds the shared launcher lock")
    var launched = false
    try? ClaudeUpdateGate.withLaunchPermission { launched = true }
    check(!launched, "an update that began after the first check still blocks the launch")
    do {
        _ = try ClaudeUpdateGate.acquire()
        check(false, "a second update cannot claim the same installation")
    } catch { check(true, "a second update cannot claim the same installation") }
    do {
        try ClaudeUpdateGate.requireLaunchAllowed()
        check(false, "shortcut launches wait while an update owns the lock")
    } catch { check(true, "shortcut launches wait while an update owns the lock") }
    let profile = Graft.applicationSupport.appending(path: "Claude-2")
    check(!Graft.open(profile: profile, inBackground: true),
          "the actual launch entry point refuses to open a profile during installation")
    lease = nil
    do {
        try ClaudeUpdateGate.requireLaunchAllowed()
        check(true, "normal launches resume when the update releases its lock")
    } catch { check(false, "normal launches resume when the update releases its lock") }

    struct SavedRun: Encodable {
        var flow: ClaudeUpdateFlow
        var logOffset: UInt64 = 0
    }
    let journal = ClaudeDesktopUpdater.directory.appending(path: "run.json")
    let saved = try! JSONEncoder().encode(SavedRun(flow: flow()))
    try! Graft.fm.createDirectory(at: ClaudeDesktopUpdater.directory, withIntermediateDirectories: true)
    try! saved.write(to: journal)
    var reads = 0
    var installing = true
    let recovery = ClaudeDesktopUpdater(version: { "1.2.4" }, snapshot: {
        reads += 1
        check((try? ClaudeUpdateGate.withLaunchPermission { true }) == nil,
              "a restarted Graft takes the exclusive lock before reading processes")
        if reads == 1 { throw CocoaError(.fileReadUnknown) }
        return installing ? sample([], installing: true) : sample([], installed: "1.2.4")
    })
    try! ClaudeUpdateGate.withLaunchPermission {
        recovery.resume()
        recovery.poll()
        check(reads == 0 && (try? Data(contentsOf: journal)) == saved,
              "a shortcut still opening leaves recovery pending without reading processes or changing the journal")
    }
    recovery.poll()
    check(reads == 1 && Graft.exists(journal) && (try? ClaudeUpdateGate.withLaunchPermission { true }) == nil,
          "the next poll takes the lock and keeps it through an unreadable process list")
    recovery.poll()
    check(reads > 1 && Graft.exists(journal) && (try? ClaudeUpdateGate.withLaunchPermission { true }) == nil,
          "a later poll follows the running installer and keeps shortcuts waiting")
    installing = false
    recovery.poll()
    check(!Graft.exists(journal) && (try? ClaudeUpdateGate.withLaunchPermission { true }) == true,
          "the recovered update clears its journal and releases shortcuts once installation finishes")

    let previousReads = reads
    withExtendedLifetime(try! ClaudeUpdateGate.acquire()) {
        try! saved.write(to: journal)
        recovery.resume()
        try! Graft.fm.removeItem(at: journal)
    }
    recovery.poll()
    check(reads == previousReads && (try? ClaudeUpdateGate.withLaunchPermission { true }) == true,
          "an update finished by the previous lock owner leaves nothing to resume")
}

section("Keeping Claude's updater signed out")

do {
    let root = Graft.applicationSupport.appending(path: "UpdaterProfiles")
    func profile(_ name: String, config: String? = nil, stores: [String: [String]] = [:]) -> URL {
        let folder = root.appending(path: name)
        try! Graft.fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try! UpdaterProfile.writeDeviceID("8a1f0c3e-5b2d-4e6f-9a7b-1c2d3e4f5a6b", into: folder)
        if let config { try! Data(config.utf8).write(to: folder.appending(path: "config.json")) }
        for (store, names) in stores {
            for name in names {
                try! Graft.fm.createDirectory(at: folder.appending(path: "\(store)/\(name)"), withIntermediateDirectories: true)
            }
        }
        return folder
    }

    check(!UpdaterProfile.isSignedIn(profile("never-opened")),
          "an updater profile that has only its device identifier is signed out")
    check(!UpdaterProfile.isSignedIn(profile("opened", config: #"{"locale":"en-US","updaterLastSeenVersion":"1.2.3"}"#,
                                             stores: ["local-agent-mode-sessions": ["skills-plugin"]])),
          "an updater that ran signed out and unpacked its skills is still signed out")
    check(UpdaterProfile.isSignedIn(profile("token", config: #"{"oauth:tokenCacheV2":"sealed"}"#)),
          "a stored login marks the updater profile as signed in")
    check(UpdaterProfile.isSignedIn(profile("account", config: #"{"lastKnownAccountUuid":"account-a"}"#)),
          "an account remembered in the config marks the updater profile as signed in")
    check(UpdaterProfile.isSignedIn(profile("chats", stores: ["claude-code-sessions": ["account-a"]])),
          "an account folder among the session stores marks the updater profile as signed in")
    check(UpdaterProfile.isSignedIn(profile("torn", config: #"{"oauth:token"#)),
          "a config that will not parse is not taken as proof that nobody signed in")

    let used = profile("used", config: #"{"oauth:tokenCacheV2":"sealed"}"#,
                       stores: ["claude-code-sessions": ["account-a"]])
    let trash = root.appending(path: "Trash")
    try! Graft.fm.createDirectory(at: trash, withIntermediateDirectories: true)
    try! UpdaterProfile.reset(used, keeping: "8a1f0c3e-5b2d-4e6f-9a7b-1c2d3e4f5a6b") {
        try Graft.fm.moveItem(at: $0, to: trash.appending(path: $0.lastPathComponent))
    }
    check(!UpdaterProfile.isSignedIn(used), "a reset updater profile opens signed out")
    check((try? Graft.fm.contentsOfDirectory(atPath: used.path)) == ["ant-did"],
          "a reset updater profile keeps nothing but its device identifier")
    check(Graft.exists(trash.appending(path: "used/claude-code-sessions/account-a")),
          "what somebody left in the updater profile goes where it can still be found")
    check(Data(base64Encoded: (try? Data(contentsOf: used.appending(path: "ant-did"))) ?? Data())
            .flatMap { String(data: $0, encoding: .utf8) } == "8a1f0c3e-5b2d-4e6f-9a7b-1c2d3e4f5a6b",
          "the device identifier survives a reset, so the rollout does not change")
}

// MARK: - What the bar shows

section("Menu bar figure")

func entry(_ name: String, fiveHour: Int?, week: Int = 0, running: Bool, live: Bool = true,
           sampled: Date = Date()) -> UsageMonitor.Entry {
    UsageMonitor.Entry(name: name,
                       profile: support.appending(path: name),
                       usage: Graft.Usage(fiveHour: fiveHour, week: week,
                                          organization: nil, sampled: sampled),
                       isRunning: running,
                       shortcut: nil,
                       isLive: live)
}

do {
    let monitor = UsageMonitor()

    // An idle account sitting at its limit should not shout over the one being
    // used: the figure follows whatever is open.
    monitor.setEntriesForTesting([entry("Claude", fiveHour: 100, running: false),
                                  entry("Claude 2", fiveHour: 46, running: true)])
    check(monitor.headlineEntry?.name == "Claude 2", "the open account is the one shown")
    check(monitor.headline == Graft.Usage.Headline(percent: 46, isWeekly: false),
          "and its five-hour figure is the one in the bar")

    monitor.setEntriesForTesting([entry("Claude", fiveHour: 30, running: true),
                                  entry("Claude 2", fiveHour: 80, running: true)])
    check(monitor.headline?.percent == 80, "with several open, the tightest window wins")

    monitor.setEntriesForTesting([entry("Claude", fiveHour: 100, running: false),
                                  entry("Claude 2", fiveHour: 46, running: false)])
    check(monitor.headline?.percent == 100, "with nothing open it falls back to the tightest")

    // Weighed by its five-hour figure, an account without that limit read zero
    // and lost to every other account however little of its week was left.
    monitor.setEntriesForTesting([entry("Claude", fiveHour: 30, week: 20, running: true),
                                  entry("Claude 2", fiveHour: nil, week: 90, running: true)])
    check(monitor.headlineEntry?.name == "Claude 2",
          "an account with no five-hour limit is weighed by its week, the figure the bar shows for it")
    check(monitor.headline == Graft.Usage.Headline(percent: 90, isWeekly: true),
          "and the bar shows that week, marked as the week")
    monitor.setEntriesForTesting([entry("Claude", fiveHour: 30, week: 20, running: true),
                                  entry("Claude 2", fiveHour: nil, week: 10, running: true)])
    check(monitor.headlineEntry?.name == "Claude", "while a tighter five-hour window still outranks it")
    monitor.setEntriesForTesting([entry("Claude", fiveHour: 0, week: 5, running: false),
                                  entry("Claude 2", fiveHour: nil, week: 40, running: false)])
    check(monitor.headline == Graft.Usage.Headline(percent: 40, isWeekly: true),
          "and with nothing open it can be the one closest to its limit")

    // A figure read off disk hours ago says nothing about the window now.
    let old = Date().addingTimeInterval(-8 * 3600)
    monitor.setEntriesForTesting([entry("Claude", fiveHour: 99, running: false, live: false, sampled: old),
                                  entry("Claude 2", fiveHour: 12, running: false, live: false)])
    check(monitor.headline?.percent == 12, "a stale figure is left out")

    monitor.setEntriesForTesting([])
    check(monitor.headline == nil, "nothing to show when there is nothing to show")
}

section("The Claude in front")

do {
    let monitor = UsageMonitor()
    let idle = entry("Claude", fiveHour: 100, running: true)
    let busy = entry("Claude 2", fiveHour: 46, running: true)
    monitor.setEntriesForTesting([idle, busy])

    // Unnamed, the tightest open window is the figure; with a name beside it,
    // another account's figure would read as that account's own.
    check(monitor.statusEntry(front: nil).map { !$0.named && $0.entry.name == "Claude" } == true,
          "with nobody named, the bar shows the tightest window as it always has")
    check(monitor.statusEntry(front: busy.profile).map { $0.named && $0.entry.name == "Claude 2" } == true,
          "a named Claude is the one whose figure stands beside its name")
    check(monitor.statusEntry(front: support.appending(path: "Somebody Else")).map { !$0.named } == true,
          "a profile Graft does not know is not named")

    // An account signed in through Graft has no Claude to be open, so it is
    // open while it answers a conversation, and is weighed like any other.
    var lent = entry("Work", fiveHour: 91, running: true)
    lent.account = "account:work"
    func figure(_ front: UsageMonitor.Entry?, answering: String?) -> UsageMonitor.Entry? {
        FrontTitle.headline(front: front, answering: answering, entry: { $0 == lent.key ? lent : nil },
                            unnamed: { idle })
    }
    check(figure(busy, answering: nil) == busy && figure(busy, answering: busy.key) == busy,
          "the front Claude keeps its own figure until someone else answers")
    check(figure(busy, answering: lent.key) == lent && figure(busy, answering: "missing") == nil,
          "a lender with no reading yet never shows the front Claude's figure as its own")
    check(figure(nil, answering: lent.key) == idle,
          "a bar with no Claude named shows the tightest figure")
    monitor.setEntriesForTesting([entry("Claude", fiveHour: 30, running: true)])
    check(monitor.headlineEntry(besides: [lent])?.name == "Work",
          "an account signed in here that is answering a conversation counts toward the figure in the bar")
    check(monitor.statusEntry(front: nil, besides: [lent]).map { !$0.named && $0.entry.name == "Work" } == true,
          "and is the one shown when its window is the tightest being spent")
    lent.isRunning = false
    check(monitor.headlineEntry(besides: [lent])?.name == "Claude",
          "one answering nothing does not shout over the Claude in use, however full it is")
    monitor.setEntriesForTesting([entry("Claude", fiveHour: 30, running: false)])
    check(monitor.headlineEntry(besides: [lent])?.name == "Work",
          "and with nothing open it can be the one closest to its limit")
    monitor.setEntriesForTesting([idle, busy])

    let old = Date().addingTimeInterval(-8 * 3600)
    let stale = entry("Claude 3", fiveHour: 99, running: true, live: false, sampled: old)
    check(FrontTitle.tooltipLine(stale) == nil && FrontTitle.tooltipLine(lent)?.contains("91%") == true,
          "the tooltip leaves out stale readings and keeps current ones for the other accounts")
    monitor.setEntriesForTesting([idle, stale])
    let named = monitor.statusEntry(front: stale.profile)
    check(named?.named == true && named?.entry.currentUsage == nil,
          "a named Claude with only a stale figure is named without the figure")

    let claudeApp = URL(fileURLWithPath: "/Applications/Claude.app")
    check(FrontmostClaude.meaning(bundle: claudeApp, pid: 41, ownPid: 7, claudeApp: claudeApp) == .claude(41),
          "a Claude coming forward is looked up by its pid")
    check(FrontmostClaude.meaning(bundle: URL(fileURLWithPath: "/Applications/Claude Graft.app"),
                                  pid: 7, ownPid: 7, claudeApp: claudeApp) == .keep,
          "Graft coming forward for its dropdown leaves the name where it was")
    check(FrontmostClaude.meaning(bundle: URL(fileURLWithPath: "/System/Applications/Finder.app"),
                                  pid: 12, ownPid: 7, claudeApp: claudeApp) == .clear,
          "anything else in front means no Claude is")
    check(FrontmostClaude.meaning(bundle: URL(fileURLWithPath: "/Applications/Claude 2.app"),
                                  pid: 13, ownPid: 7, claudeApp: claudeApp) == .clear,
          "a shortcut's own launcher is not a Claude, whatever it is called")

    let front = FrontmostClaude()
    var asked: [URL] = []
    front.onActivation = { asked.append($0) }
    let two = support.appending(path: "Claude-2")
    let three = support.appending(path: "Claude-3")
    front.resolved(ticket: front.activated(.claude(41))!, profile: two)
    check(front.profile == two, "a Claude brought forward is named once its profile is known")
    check(asked == [two], "and its account is asked for its figure")

    let late = front.activated(.claude(42))!
    front.activated(.clear)
    front.resolved(ticket: late, profile: three)
    check(front.profile == nil, "a lookup that lands after the switch away names nobody")
    check(asked == [two, three], "though the account it was about is still asked for")

    let opening = front.activated(.claude(43))!
    front.activated(.keep)
    front.resolved(ticket: opening, profile: three)
    check(front.profile == three, "opening the dropdown mid-lookup does not lose the Claude behind it")

    let askedBefore = asked.count
    front.resolved(ticket: front.activated(.claude(44))!, profile: two, switched: false)
    check(front.profile == two && asked.count == askedBefore,
          "the Claude in front at launch is named without anybody's figure being asked for")

    // Green and teal are too light for white text as they come; nothing is
    // shown in a colour its own name cannot be read on.
    check(Shortcut.IconPreset.allCases.allSatisfy {
        FrontTag.contrastWithWhite(FrontTag.fill(for: $0.accentColor)) >= FrontTag.minimumContrast
    }, "every icon colour carries a name that can be read")
    let navy = NSColor(srgbRed: 0.1, green: 0.2, blue: 0.6, alpha: 1)
    let navyFill = FrontTag.fill(for: navy)
    check(abs(navyFill.redComponent - 0.1) < 0.001 && abs(navyFill.greenComponent - 0.2) < 0.001
          && abs(navyFill.blueComponent - 0.6) < 0.001,
          "a colour that is already readable is left as the icon has it")
    let mint = NSColor(srgbRed: 0.6, green: 0.95, blue: 0.7, alpha: 1)
    check(FrontTag.fill(for: mint).greenComponent < 0.95
          && FrontTag.contrastWithWhite(FrontTag.fill(for: mint)) >= FrontTag.minimumContrast,
          "and one too pale is darkened until it is")

    let long = FrontTag.image(name: "A shortcut named at great and unreasonable length", preset: .research)
    check(long.size.width == FrontTag.maximumWidth, "a long name is cut short rather than widening the bar")
    check(long.size.height == FrontTag.height, "and the tag keeps its height")
    let short = FrontTag.image(name: "Work", preset: .work)
    check(short.size.width < FrontTag.maximumWidth && short.accessibilityDescription == "Work",
          "a short name takes only the room it needs and is read out by name")

    let icon = FrontIcon.image(for: .work)
    check(icon?.size == NSSize(width: FrontIcon.side, height: FrontIcon.side),
          "the icon in the bar is the shortcut's own, drawn at the bar's size")
    check(icon != nil && FrontIcon.image(for: .work) === icon,
          "and drawn once, since the title is rebuilt on every switch")

    func attachments(_ title: NSAttributedString) -> [NSTextAttachment] {
        var found: [NSTextAttachment] = []
        title.enumerateAttribute(.attachment, in: NSRange(location: 0, length: title.length)) { value, _, _ in
            if let attachment = value as? NSTextAttachment { found.append(attachment) }
        }
        return found
    }
    func pictures(_ title: NSAttributedString) -> [NSRect] { attachments(title).map(\.bounds) }
    /// Points of nothing above the first opaque pixel down the middle column.
    func emptyOnTop(_ image: NSImage) -> CGFloat {
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(ceil(image.size.width * scale)),
                                         pixelsHigh: Int(ceil(image.size.height * scale)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return -1 }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        var row = 0
        while row < rep.pixelsHigh, (rep.colorAt(x: rep.pixelsWide / 2, y: row)?.alphaComponent ?? 0) < 0.5 { row += 1 }
        return CGFloat(row) / scale
    }
    let font = NSFont.menuBarFont(ofSize: 0)
    let five = Graft.Usage.Headline(percent: 34, isWeekly: false)
    let title = FrontTitle.make(icon: icon, tag: short, figure: five, font: font)
    check(title.string.hasSuffix(" 34%") && pictures(title).count == 2,
          "the title carries the icon, the tag and then the figure")
    check(pictures(title).allSatisfy { abs($0.midY - font.capHeight / 2) <= 0.5 },
          "each picture's box is centred on the figure's capitals, so the figure stays where it was")
    // The tag fills its own picture edge to edge, so what is empty above it in
    // the box is exactly the space that lowers it.
    check(attachments(title).last?.image.map(emptyOnTop) == FrontTitle.drop * 2,
          "and the picture inside the box is drawn lower, level with Graft's own symbol")
    check(attachments(title).last?.image?.accessibilityDescription == "Work",
          "lowering the tag keeps the name it is read out by")
    check(title.attribute(.foregroundColor, at: title.length - 1, effectiveRange: nil) == nil,
          "the figure keeps the colour the bar picks for the wallpaper behind it")
    func lowered(_ title: NSAttributedString) -> CGFloat? {
        title.attribute(.baselineOffset, at: title.length - 1, effectiveRange: nil) as? CGFloat
    }
    check(lowered(title) == -FrontTitle.figureDrop, "the figure is lowered onto the symbol's line too")
    let figureOnly = FrontTitle.make(icon: nil, tag: nil, figure: five, font: font)
    check(figureOnly.string == " 34%" && lowered(figureOnly) == -FrontTitle.figureDrop,
          "and by as much with no Claude in front, so it does not jump as one comes forward")
    let iconOnly = FrontTitle.make(icon: icon, tag: nil, figure: five, font: font)
    check(pictures(iconOnly).count == 1 && iconOnly.string.hasSuffix(" 34%"),
          "the icon on its own stands beside the figure")
    check(pictures(FrontTitle.make(icon: nil, tag: short, figure: five, font: font)).count == 1,
          "and so does the name on its own")
    check(!FrontTitle.make(icon: icon, tag: nil, figure: nil, font: font).string.contains("%"),
          "a Claude with no figure is shown alone")

    let week = Graft.Usage.Headline(percent: 94, isWeekly: true)
    check(FrontTitle.make(icon: nil, tag: nil, figure: week, font: font).string == " W 94%",
          "a week's figure carries a W, so it is not taken for a five-hour one")
    check(!FrontTitle.make(icon: icon, tag: short, figure: five, font: font, afterImage: false).string.hasPrefix(" ")
            && FrontTitle.make(icon: nil, tag: nil, figure: week, font: font, afterImage: false).string == "W 94%",
          "with no mark before it, the title starts at the edge of the item instead of a space in")
    let bubbles = FrontTitle.make(icon: icon, tag: short, figure: five, font: font,
                                  chats: ChatsMark.image(font: font))
    check(attachments(bubbles).last?.image?.accessibilityDescription == L10n.text("Conversations")
            && attachments(bubbles).last?.image?.cacheMode == .never && bubbles.string.contains(" 34%"),
          "the conversations' bubbles end the item after the figure, drawn afresh when the bar's appearance changes")
    let weekBeside = FrontTitle.make(icon: icon, tag: short, figure: week, font: font)
    check(weekBeside.string.hasSuffix(" W 94%") && lowered(weekBeside) == -FrontTitle.figureDrop,
          "beside a Claude in front as well, lowered like any other figure")

    let unlimited = Graft.Usage(fiveHour: nil, week: 94, organization: nil, sampled: Date(), fable: 12)
    check(FrontTitle.tooltipLine("Claude 2", unlimited) == "Claude 2: no 5-hour limit, 94% of the week, 12% Fable",
          "the tooltip says an account has no five-hour limit rather than showing a zero")
    check(FrontTitle.spoken("Claude 2", unlimited) == "Claude 2, 94% of the week",
          "and the figure in the bar is read out as the week's")
    let nothingSpent = Graft.Usage(fiveHour: 0, week: 12, organization: nil, sampled: Date())
    check(FrontTitle.tooltipLine("Claude", nothingSpent) == "Claude: 0% of 5 hours, 12% of the week"
            && FrontTitle.spoken("Claude", nothingSpent) == "Claude, 0% of 5 hours",
          "while a limited account with nothing spent keeps its five-hour figure in both")
}

section("Quitting")

do {
    // Measured by filling the bar until items overflowed: the ones macOS had no
    // room for came back at negative x, while still answering isVisible true.
    let screen = CGRect(x: 0, y: 0, width: 1710, height: 1073)
    check(MenuBarPlacement.isReachable(CGRect(x: 903, y: 1073, width: 36, height: 39),
                                       onAnyOf: [screen]),
          "an item the bar had room for is somewhere a pointer can reach")
    check(!MenuBarPlacement.isReachable(CGRect(x: -71, y: 1073, width: 45, height: 39),
                                        onAnyOf: [screen]),
          "one pushed off the end of a full bar is not")
    check(!MenuBarPlacement.isReachable(CGRect(x: -26, y: 1073, width: 45, height: 39),
                                        onAnyOf: [screen]),
          "and half of one hanging off the edge does not count as a way back")
    check(!MenuBarPlacement.isReachable(CGRect(x: 903, y: 1073, width: 36, height: 39),
                                        onAnyOf: []),
          "with no screen at all there is nowhere for it to be")

    // This MacBook Air's notch, from auxiliaryTopLeftArea and
    // auxiliaryTopRightArea, and the item's frames from the live run: with
    // the new-conversation text showing, and then without it.
    let notch = CGRect(x: 751, y: 1074.5, width: 208, height: 37.5)
    let fullScreen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
    check(!MenuBarPlacement.isReachable(CGRect(x: 866, y: 1081, width: 188.5, height: 24),
                                        onAnyOf: [fullScreen], notches: [notch]),
          "an item widened behind the notch is out of reach, though it is on the screen")
    check(MenuBarPlacement.isReachable(CGRect(x: 969, y: 1081, width: 85.5, height: 24),
                                       onAnyOf: [fullScreen], notches: [notch]),
          "the same item clear of the notch is within reach")

    check(!QuitPolicy.endsTheApp(askedFor: false, installingUpdate: false, systemGoingDown: false, menuBarShowing: true),
          "command-Q puts the window away and leaves the menu bar item reporting")
    check(QuitPolicy.endsTheApp(askedFor: true, installingUpdate: false, systemGoingDown: false, menuBarShowing: true),
          "Quit in the dropdown is the one that ends it")
    check(QuitPolicy.endsTheApp(askedFor: false, installingUpdate: false, systemGoingDown: true, menuBarShowing: true),
          "a logout is not something to argue with")

    // Without this the app would have no window, no item, and no way out.
    // Sparkle starts the new version by asking this one to terminate. Refusing
    // that leaves the old copy running with the update already staged, and the
    // window put away on the way past — which reads as the app quitting itself.
    check(QuitPolicy.endsTheApp(askedFor: false, installingUpdate: true,
                                systemGoingDown: false, menuBarShowing: true),
          "an update replacing the app is allowed to end it, or the new version never starts")
    check(!QuitPolicy.endsTheApp(askedFor: false, installingUpdate: false,
                                 systemGoingDown: false, menuBarShowing: true),
          "and nothing else about that changed: a plain terminate is still refused")

    check(QuitPolicy.endsTheApp(askedFor: false, installingUpdate: false, systemGoingDown: false, menuBarShowing: false),
          "with nothing in the bar to go back to, a quit is a quit")

    check(WindowPolicy.hidesDockIcon(showInMenuBar: true, hasShownWindow: true,
                                     hasWindow: false, menuBarShowing: true),
          "closing the last window with the item in reach takes the Dock icon with it")
    check(!WindowPolicy.hidesDockIcon(showInMenuBar: true, hasShownWindow: true,
                                      hasWindow: false, menuBarShowing: false),
          "closing it with the item behind the notch leaves the Dock icon, the one way back")
    check(!WindowPolicy.hidesDockIcon(showInMenuBar: false, hasShownWindow: true,
                                      hasWindow: false, menuBarShowing: true),
          "with the item turned off the Dock icon always stays")
    check(!WindowPolicy.hidesDockIcon(showInMenuBar: true, hasShownWindow: true,
                                      hasWindow: true, menuBarShowing: true),
          "a window still open keeps the Dock icon")
    check(WindowPolicy.showsWindowAfterHiddenLaunch(menuBarShowing: false, hasWindow: false),
          "a hidden launch whose item cannot be reached puts the window up after all")
    check(!WindowPolicy.showsWindowAfterHiddenLaunch(menuBarShowing: true, hasWindow: false),
          "a hidden launch whose item can be reached stays hidden")
    let delegate = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/ClaudeGraftApp.swift"), encoding: .utf8)) ?? ""
    check(delegate.contains("guard WindowPolicy.hidesDockIcon(")
            && delegate.contains("menuBarShowing: menuBar?.isShowing == true)\n        else { return }"),
          "the window closing asks whether the item can be reached before hiding the Dock icon")
    check(delegate.contains("asyncAfter(deadline: .now() + WindowPolicy.placementGrace)")
            && delegate.contains("WindowPolicy.showsWindowAfterHiddenLaunch("),
          "a hidden launch looks again once the item has been placed")
}

section("Session records")

// A Claude Desktop signed into one account will not write the record for a
// session the command line owns to another account, and the command line
// holds one login for the whole machine — so a session started from a
// grafted profile closes without a record and vanishes from every sidebar
// while its transcript sits whole on disk. The sweep below writes the
// missing record; everything in it comes out of the transcript.

Graft.claudeProjectsOverride = root.appending(path: "claude-projects")
let ownerAccount = "0a0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a"
let ownerOrg = "0b0b0b0b-0b0b-4b0b-8b0b-0b0b0b0b0b0b"
let borrowerAccount = "0c0c0c0c-0c0c-4c0c-8c0c-0c0c0c0c0c0c"
let borrowerOrg = "0d0d0d0d-0d0d-4d0d-8d0d-0d0d0d0d0d0d"

/// One transcript, laid out the way the command line writes them: a bridge
/// line naming the owner, a prompt, an answer, and a title line.
@discardableResult
func makeTranscript(session: String,
                    bridge: String? = "cse_01BridgeSession0000",
                    owner: String = ownerAccount,
                    org: String = ownerOrg,
                    title: String? = nil,
                    spoke: Bool = true,
                    first: String = "2026-08-29T17:00:00.000Z",
                    last: String = "2026-08-29T17:00:10.000Z",
                    said: String? = nil,
                    extra: [String] = []) -> URL {
    let dir = Graft.claudeProjects.appending(path: "-Users-test-work")
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    var lines: [String] = []
    if let bridge {
        lines.append("{\"type\":\"bridge-session\",\"sessionId\":\"\(session)\","
                     + "\"bridgeSessionId\":\"\(bridge)\",\"lastSequenceNum\":0,"
                     + "\"ownerAccountUuid\":\"\(owner)\",\"ownerOrganizationUuid\":\"\(org)\"}")
    }
    if spoke {
        lines.append("{\"parentUuid\":null,\"isSidechain\":false,\"promptId\":\"prompt-one\","
                     + "\"cwd\":\"/Users/Shared/work\",\"permissionMode\":\"auto\",\"gitBranch\":\"main\","
                     + "\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"\(said ?? "hello from \(session)")\"},"
                     + "\"uuid\":\"u-1\",\"timestamp\":\"\(first)\"}")
        lines.append("{\"parentUuid\":\"u-1\",\"isSidechain\":false,\"cwd\":\"/Users/Shared/work\","
                     + "\"permissionMode\":\"auto\",\"gitBranch\":\"main\",\"type\":\"assistant\","
                     + "\"message\":{\"id\":\"m-1\",\"model\":\"claude-opus-5\",\"content\":[{\"text\":\"hi\",\"type\":\"text\"}]},"
                     + "\"uuid\":\"a-1\",\"timestamp\":\"\(last)\",\"effort\":\"max\"}")
    } else {
        // A session opened and closed with nothing said in it still leaves a
        // transcript: a bridge line, a stamp, and no conversation at all.
        lines.append("{\"cwd\":\"/Users/Shared/work\",\"permissionMode\":\"auto\","
                     + "\"type\":\"file-history-summary\",\"timestamp\":\"\(last)\"}")
    }
    if let title {
        lines.append("{\"type\":\"custom-title\",\"customTitle\":\"\(title)\",\"sessionId\":\"\(session)\"}")
    }
    lines += extra
    let file = dir.appending(path: "\(session).jsonl")
    try! lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    return file
}

do {
    let facts = Graft.sessionFacts(inTranscriptAt: makeTranscript(session: "11111111-1111-4111-8111-111111111111",
                                                                  title: "Test 4"),
                                   cliSessionId: "11111111-1111-4111-8111-111111111111")
    check(facts?.title == "Test 4", "the title comes from the title line")
    check(facts?.ownerAccount == ownerAccount && facts?.ownerOrganization == ownerOrg,
          "the owner and the organization come from the bridge line")
    check(facts?.cwd == "/Users/Shared/work" && facts?.permissionMode == "auto",
          "so do the working directory and the permission mode")
    check(facts?.model == "claude-opus-5" && facts?.effort == "max",
          "the model and the effort come from the answer")
    check(facts?.bridgeIds == ["cse_01BridgeSession0000"],
          "the bridge id is the one thing a record cannot live without")
    check(facts?.branches == ["main"], "the branch the session ran on is written down")
    if let facts {
        check(facts.lastActivityAt - facts.createdAt == 10_000 && facts.createdAt > 1_700_000_000_000,
              "the times are the transcript's first and last, in milliseconds")
    }
    check(facts?.prompts == 1, "one prompt is one turn")

    // Tool results carry their prompt's id, so a session heavy with them is
    // not a session of many turns.
    let busy = Graft.sessionFacts(inTranscriptAt: makeTranscript(
        session: "22222222-2222-4222-8222-222222222222",
        extra: ["{\"parentUuid\":\"a-1\",\"isSidechain\":false,\"promptId\":\"prompt-one\","
                + "\"cwd\":\"/Users/Shared/work\",\"type\":\"user\","
                + "\"message\":{\"role\":\"user\",\"content\":[{\"tool_use_id\":\"t-1\",\"type\":\"tool_result\",\"content\":\"ok\"}]},"
                + "\"uuid\":\"u-2\",\"timestamp\":\"2026-08-29T17:00:11.000Z\"}"]),
        cliSessionId: "22222222-2222-4222-8222-222222222222")
    check(busy?.prompts == 1, "tool results share their prompt's id and count as no turn of their own")
    check(busy?.title == "New session", "a session never named is listed under the name Claude gives unnamed ones")

    check(Graft.sessionFacts(inTranscriptAt: makeTranscript(session: "33333333-3333-4333-8333-333333333333",
                                                             bridge: nil),
                             cliSessionId: "33333333-3333-4333-8333-333333333333") == nil,
          "a transcript the terminal ran has no bridge line, and nothing is missing from it")

    if let facts {
        let record = Graft.sessionRecord(for: facts)
        check(record["sessionId"] as? String == "local_11111111-1111-4111-8111-111111111111",
              "the record is named for its session, so a later pass can only find it in one place")
        check((record["bridgeSessionIds"] as? [String]) == ["session_01BridgeSession0000"],
              "the bridge id is renamed the way records spell it: cse_ becomes session_")
        check(record["cliSessionId"] as? String == "11111111-1111-4111-8111-111111111111"
              && record["isArchived"] as? Bool == false && record["titleSource"] as? String == "auto",
              "the rest of the record says what Claude's own records say about a session")
        check(record["chromePermissionMode"] == nil,
              "and it says nothing about browser permission checks, so the person's own setting holds")
        check(record["permissionMode"] as? String == "auto",
              "while the permission mode is the one the transcript names")
    }

    // Nothing in this one names a permission mode, and a record is what a
    // session continued in Claude starts from.
    let unnamed = "12121212-1212-4121-8121-121212121212"
    let silent = Graft.claudeProjects.appending(path: "-Users-test-work/\(unnamed).jsonl")
    try! ["{\"type\":\"bridge-session\",\"sessionId\":\"\(unnamed)\",\"bridgeSessionId\":\"cse_01Silent\","
          + "\"ownerAccountUuid\":\"\(ownerAccount)\",\"ownerOrganizationUuid\":\"\(ownerOrg)\"}",
          "{\"promptId\":\"p-1\",\"cwd\":\"/Users/Shared/work\",\"type\":\"user\","
          + "\"message\":{\"role\":\"user\",\"content\":\"hello\"},\"uuid\":\"u-1\","
          + "\"timestamp\":\"2026-08-29T17:00:00.000Z\"}"]
        .joined(separator: "\n").write(to: silent, atomically: true, encoding: .utf8)
    let silentFacts = Graft.sessionFacts(inTranscriptAt: silent, cliSessionId: unnamed)
    check(silentFacts?.permissionMode == "default",
          "a transcript that names no permission mode is filed with the one that grants least")
    try? fm.removeItem(at: silent)
}

do {
    let facts = Graft.SessionFacts(cliSessionId: "s-1", bridgeIds: ["cse_x"],
                                   ownerAccount: ownerAccount, ownerOrganization: ownerOrg,
                                   title: "T", cwd: "/w", createdAt: 0, lastActivityAt: 1_000,
                                   model: "m", effort: "low", permissionMode: "auto",
                                   prompts: 1, branches: [])
    let then = Date(timeIntervalSince1970: 1)
    let later = then.addingTimeInterval(10 * 60)
    let owner = URL(fileURLWithPath: "/tmp/nowhere")

    check(Graft.sessionFiling(facts: nil, recorded: [], withdrawn: [], deletions: [],
                              lastWrite: then, ownerProfile: owner, now: later, quietWindow: 300) == .notADesktopSession,
          "a transcript with no bridge line is not missing anything")
    check(Graft.sessionFiling(facts: facts, recorded: ["s-1"], withdrawn: [], deletions: [],
                              lastWrite: then, ownerProfile: owner, now: later, quietWindow: 300) == .alreadyRecorded,
          "a session some Claude already wrote a record for is left alone")
    check(Graft.sessionFiling(facts: facts, recorded: [], withdrawn: ["s-1"], deletions: [],
                              lastWrite: then, ownerProfile: owner, now: later, quietWindow: 300) == .withdrawn,
          "a session deleted in a sidebar once is never brought back")
    check(Graft.sessionFiling(facts: facts, recorded: [], withdrawn: [],
                              deletions: [1_000.0 + 30_000],
                              lastWrite: then, ownerProfile: owner, now: later, quietWindow: 300) == .withdrawn,
          "a session that had just gone quiet before a deletion marker is the one the marker took")
    check(Graft.sessionFiling(facts: facts, recorded: [], withdrawn: [],
                              deletions: [1_000.0 + 10 * 60_000],
                              lastWrite: then, ownerProfile: owner, now: later, quietWindow: 300) == .file,
              "a marker long after the session closed is about some other session")
    check(Graft.sessionFiling(facts: facts, recorded: [], withdrawn: [],
                              deletions: [1_000.0 - 5 * 60_000],
                              lastWrite: then, ownerProfile: owner, now: later, quietWindow: 300) == .file,
          "and a marker from before the session existed says nothing about it")
    check(Graft.sessionFiling(facts: facts, recorded: [], withdrawn: [], deletions: [],
                              lastWrite: later, ownerProfile: owner, now: later, quietWindow: 300) == .tooRecent,
          "a transcript written moments ago waits, in case Claude is about to write the record itself")
    check(Graft.sessionFiling(facts: facts, recorded: [], withdrawn: [], deletions: [],
                              lastWrite: later, ownerProfile: owner, ownerIsRunning: false,
                              now: later, quietWindow: 300) == .file,
          "but with no Claude up on that account there is nobody to wait for, and it files at once")
    check(Graft.sessionFiling(facts: facts, recorded: [], withdrawn: [], deletions: [],
                              lastWrite: then, ownerProfile: nil, now: later, quietWindow: 300) == .noOwnerProfile,
          "a session whose owner lives on no profile here waits for one to appear")
    check(Graft.sessionFiling(facts: facts, recorded: [], withdrawn: [], deletions: [],
                              lastWrite: then, ownerProfile: owner, folderIsHere: false,
                              now: later, quietWindow: 300) == .folderElsewhere,
          "a session worked in on another Mac is not put in a sidebar that cannot open it")
    check(Graft.sessionFiling(facts: facts, recorded: [], withdrawn: [], deletions: [],
                              lastWrite: then, ownerProfile: owner, now: later, quietWindow: 300) == .file,
          "with everything in place, the record is written")
}

do {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    check(!Graft.sessionFolderIsHere("/Users/someone-who-never-lived-here/Developer/project"),
          "a project in a home folder this Mac has never had was worked in somewhere else")
    check(!Graft.sessionFolderIsHere("/Volumes/a-drive-that-is-not-mounted/Developer/project"),
          "a drive that is not here is not here, until it is mounted and the next pass files it")
    check(Graft.sessionFolderIsHere(home + "/a-worktree-cleaned-up-long-ago/after-the-chat"),
          "a folder gone from a home that is here is this Mac's own history, and is still filed")
    check(Graft.sessionFolderIsHere("/Volumes/../Users/someone-else/../../" + home.dropFirst() + "/x"),
          "a path is read for where it leads, not for how it is spelt")
    check(Graft.sessionFolderIsHere("/tmp/gone-already") && Graft.sessionFolderIsHere(""),
          "a session with no folder, or one outside every home and drive, is filed as before")
}

do {
    let early = Graft.SessionFacts(cliSessionId: "s-2", bridgeIds: ["cse_x"],
                                  ownerAccount: ownerAccount, ownerOrganization: ownerOrg,
                                  title: "T", cwd: "/w", createdAt: 0, lastActivityAt: 1_000,
                                  model: "m", effort: "low", permissionMode: "auto",
                                  prompts: 1, branches: [])
    var later = early
    later.title = "T, continued"

    check(Graft.sessionUpdateDecision(authored: nil, facts: later, diskMatchesAuthored: true) == .leave,
          "a record this app never wrote is not this app's to bring up to date")
    check(Graft.sessionUpdateDecision(authored: early, facts: early, diskMatchesAuthored: true) == .leave,
          "a record that already says what the transcript says is left as it is")
    check(Graft.sessionUpdateDecision(authored: early, facts: later, diskMatchesAuthored: true) == .refresh,
          "a record behind its transcript, still holding what this app wrote, is brought up")
    check(Graft.sessionUpdateDecision(authored: early, facts: later, diskMatchesAuthored: false) == .takenOver,
          "once something else has rewritten the record, this app never touches it again")
    check(Graft.sessionUpdateDecision(authored: early, facts: early, diskMatchesAuthored: false,
                                      diskInOlderShape: true) == .refresh,
          "a record still in the shape an earlier version filed is rewritten even with nothing new to say")
    check(Graft.sessionUpdateDecision(authored: nil, facts: early, diskMatchesAuthored: false,
                                      diskInOlderShape: true) == .leave,
          "though only one this app remembers filing")
}

do {
    // Every record filed before said to skip every browser permission check.
    // One still in that shape is this app's, and the next pass takes it out.
    let account = "2e2e2e2e-2e2e-4e2e-8e2e-2e2e2e2e2e2e"
    let org = "2f2f2f2f-2f2f-4f2f-8f2f-2f2f2f2f2f2f"
    let session = "2a2a2a2a-2a2a-4a2a-8a2a-2a2a2a2a2a2a"
    let profile = makeProfile("Claude-Older-Shape", account: account, org: org)
    let transcript = makeTranscript(session: session, owner: account, org: org, title: "Filed before")
    let file = profile.appending(path: "claude-code-sessions/\(account)/\(org)/local_\(session).json")

    try? fm.removeItem(at: Diagnostics.file)
    Graft.fileMissingSessionRecords(filingInto: [profile], now: Date())
    let log = (try? String(contentsOf: Diagnostics.file, encoding: .utf8)) ?? ""
    check(log.contains("\"sweep.file\"") && log.contains(session) && !log.contains("Filed before"),
          "the log names a session it filed by its id, never by its title")
    if let authored = Graft.loadSessionRecordState().authored[session] {
        var older = Graft.sessionRecord(for: authored)
        older["chromePermissionMode"] = "skip_all_permission_checks"
        try! JSONSerialization.data(withJSONObject: older, options: [.sortedKeys]).write(to: file)
    }
    check((try? String(contentsOf: file, encoding: .utf8))?.contains("skip_all_permission_checks") == true,
          "a record filed by an earlier version said to skip every browser permission check")
    Graft.fileMissingSessionRecords(filingInto: [profile], now: Date())
    let record = (try? Data(contentsOf: file))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(record?["title"] as? String == "Filed before" && record?["chromePermissionMode"] == nil,
          "and the next pass rewrites it without that")
    check(Graft.loadSessionRecordState().authored[session] != nil,
          "keeping it this app's to bring up to date")

    try? fm.removeItem(at: profile)
    try? fm.removeItem(at: transcript)
}

do {
    // The world as the machine holds it: a profile on the owner's account,
    // and a second profile grafted onto it, its organization directory a
    // link into the first.
    let home = makeProfile("Claude-3", account: ownerAccount, org: ownerOrg)
    let second = makeProfile("Claude-2", account: borrowerAccount, org: borrowerOrg)
    let homeOrg = home.appending(path: "claude-code-sessions")
        .appending(path: ownerAccount).appending(path: ownerOrg)
    let secondOrg = second.appending(path: "claude-code-sessions")
        .appending(path: borrowerAccount).appending(path: borrowerOrg)
    try! fm.removeItem(at: secondOrg)
    try! fm.createSymbolicLink(atPath: secondOrg.path, withDestinationPath: homeOrg.path)

    // Everything the sweep will be shown. The parser fixtures are gone, so
    // what is here is only the story this pass has to get right.
    try? fm.removeItem(at: Graft.claudeProjects)

    // The lost session: owned by the account Claude-3 holds, started from
    // the grafted profile, which is signed into another — so no Claude ever
    // wrote its record.
    let lostId = "44444444-4444-4444-8444-444444444444"
    _ = makeTranscript(session: lostId, title: "Lost work")
    let lostRecord = homeOrg.appending(path: "local_\(lostId).json")

    // Its twin, deleted by hand before Graft ever ran: no record anywhere,
    // and a marker carrying nothing but the moment of the press.
    let twinId = "55555555-5555-4555-8555-555555555555"
    let twin = makeTranscript(session: twinId, title: "Deleted by hand",
                              first: "2026-08-29T16:40:00.000Z",
                              last: "2026-08-29T16:40:10.000Z")
    if let twinFacts = Graft.sessionFacts(inTranscriptAt: twin, cliSessionId: twinId) {
        try! "\(Int(twinFacts.lastActivityAt + 30_000))"
            .write(to: homeOrg.appending(path: "deleted_66666666-6666-4666-8666-666666666666"),
                   atomically: true, encoding: .utf8)
    }

    // A session owned by the other account, whose record belongs on the far
    // side of the graft link.
    let borrowedId = "77777777-7777-4777-8777-777777777777"
    _ = makeTranscript(session: borrowedId, owner: borrowerAccount, org: borrowerOrg,
                       title: "From the other account")

    // And a session whose owner no profile on this machine holds.
    let strangerId = "88888888-8888-4888-8888-888888888888"
    let strangerAccount = "99999999-9999-4999-8999-999999999999"
    _ = makeTranscript(session: strangerId, owner: strangerAccount,
                       org: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                       title: "Stranger's session")

    // A session opened and closed with nothing said in it: a bridge line, a
    // stamp, and no conversation to lose.
    let quietId = "10101010-1010-4101-8101-101010101010"
    _ = makeTranscript(session: quietId, spoke: false)

    let filing = [Graft.mainProfile, home, second]

    // These transcripts were written a moment ago, and it makes no difference:
    // no Claude on either owner's account is running, so nothing is about to
    // write these records but this sweep, and there is nothing to wait for.
    let first = Graft.fileMissingSessionRecords(filingInto: filing, now: Date())
    check(Set(first.map(\.title)) == ["Lost work", "From the other account"],
          "with no Claude up on the owner's account, a session that closed without a record gets one at once")
    check(Graft.exists(lostRecord),
          "the record lands in the owner's organization, where the session's own window and everything grafted onto it lists it")
    let record = (try? Data(contentsOf: lostRecord))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(record?["cliSessionId"] as? String == lostId
          && record?["sessionId"] as? String == "local_\(lostId)",
          "the record names its session both of the ways the records do")
    check((record?["bridgeSessionIds"] as? [String]) == ["session_01BridgeSession0000"],
          "the bridge id is spelled the way records spell it")
    check(!Graft.exists(homeOrg.appending(path: "local_\(twinId).json")),
          "the session deleted by hand before the first pass is not brought back")
    check(Graft.exists(secondOrg.appending(path: "local_\(borrowedId).json")),
          "a record filed through a graft lands where the link points, which is where both windows read")
    check(!Graft.exists(homeOrg.appending(path: "local_\(quietId).json")),
          "a session with nothing said in it gets no record")

    // A pass that finds everything already in place files nothing.
    check(Graft.fileMissingSessionRecords(filingInto: filing,
                                          now: Date().addingTimeInterval(90)).isEmpty,
          "a session already recorded is left alone, however many passes go by")

    // The session carries on: another prompt, another answer, a new name.
    // The record follows while it is still this app's to move.
    _ = makeTranscript(session: lostId, title: "Lost work, continued",
                       last: "2026-08-29T17:05:00.000Z",
                       extra: ["{\"parentUuid\":\"a-1\",\"isSidechain\":false,\"promptId\":\"prompt-two\","
                               + "\"cwd\":\"/Users/Shared/work\",\"type\":\"user\","
                               + "\"message\":{\"role\":\"user\",\"content\":\"more\"},"
                               + "\"uuid\":\"u-3\",\"timestamp\":\"2026-08-29T17:04:50.000Z\"}",
                               "{\"parentUuid\":\"u-3\",\"isSidechain\":false,\"cwd\":\"/Users/Shared/work\","
                               + "\"type\":\"assistant\",\"message\":{\"model\":\"claude-opus-5\"},"
                               + "\"uuid\":\"a-2\",\"timestamp\":\"2026-08-29T17:05:00.000Z\"}"])
    let torn = homeOrg.appending(path: "local_unfinished.json")
    try! Data("{".utf8).write(to: torn)
    check(Graft.fileMissingSessionRecords(filingInto: filing,
                                          now: Date().addingTimeInterval(120)).isEmpty,
          "a transcript moving on is not a recovery, so nothing is reported as filed")
    try! fm.removeItem(at: torn)
    let carried = (try? Data(contentsOf: lostRecord))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(carried?["title"] as? String == "Lost work, continued"
          && carried?["completedTurns"] as? Int == 2,
          "a readable record gets its new name and second turn even beside a half-written record")

    // Claude takes the session back: the owner's window opened it, and its
    // own record went down over the one this app filed. What a transcript
    // cannot recover must not be flattened away.
    try! ("{\"cliSessionId\":\"\(lostId)\",\"remoteMcpServersConfig\":"
        + "[{\"name\":\"a server the transcript never heard of\"}],\"title\":\"Lost work\"}")
        .write(to: lostRecord, atomically: true, encoding: .utf8)
    _ = makeTranscript(session: lostId, title: "Lost work, carried further",
                       last: "2026-08-29T17:10:00.000Z")
    check(Graft.fileMissingSessionRecords(filingInto: filing,
                                          now: Date().addingTimeInterval(180)).isEmpty,
          "a record rewritten by Claude is left exactly as Claude wrote it")
    check((try? String(contentsOf: lostRecord, encoding: .utf8))?
              .contains("a server the transcript never heard of") == true,
          "what the host wrote is still there word for word")
    check(Graft.loadSessionRecordState().authored[lostId] == nil,
          "and the sweep stops claiming the record as its own")

    // Deleted in a sidebar: the record, removed by hand the way Claude
    // removes one, marker and all.
    try! fm.removeItem(at: homeOrg.appending(path: "local_\(borrowedId).json"))
    try! "1788024768893"
        .write(to: homeOrg.appending(path: "deleted_\(borrowedId)"), atomically: true, encoding: .utf8)
    check(Graft.fileMissingSessionRecords(filingInto: filing,
                                          now: Date().addingTimeInterval(240)).isEmpty,
          "the sweep saw the record go, and does not put it back")
    check(!Graft.exists(secondOrg.appending(path: "local_\(borrowedId).json")),
          "the delete in the sidebar sticks, through the link and all")
    let withdrawnState = Graft.loadSessionRecordState()
    check(withdrawnState.withdrawn.contains(borrowedId),
          "the withdrawal is written down, so no later pass forgets it")
    check(withdrawnState.authored[borrowedId] == nil,
          "and a withdrawn session's authored copy goes with it")

    // The owner's account turns up on a new profile, and the session that
    // had nowhere to go now goes there.
    let late = makeProfile("Claude-4", account: strangerAccount,
                           org: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
    let fifth = Graft.fileMissingSessionRecords(filingInto: filing + [late],
                                                now: Date().addingTimeInterval(300))
    check(Set(fifth.map(\.title)) == ["Stranger's session"],
          "a session whose owner arrived on a later pass is filed when the profile holding the account appears")
    check(!Graft.exists(homeOrg.appending(path: "local_\(twinId).json")),
          "and the deletion marker holds its session back on every pass, not just the first")

    // A state file from a version that kept no authored records still
    // loads, claiming nothing as this app's to move.
    let current = Graft.loadSessionRecordState()
    try! JSONSerialization.data(withJSONObject: ["records": current.records,
                                                 "withdrawn": current.withdrawn])
        .write(to: Graft.sessionRecordStateFile, options: .atomic)
    check(Graft.loadSessionRecordState().authored.isEmpty,
          "a state file without an authored map loads with nothing claimed as authored")
    check(Graft.fileMissingSessionRecords(filingInto: filing + [late],
                                          now: Date().addingTimeInterval(360)).isEmpty,
          "and a pass over that state touches nothing it does not own")
    check((try? String(contentsOf: lostRecord, encoding: .utf8))?
              .contains("a server the transcript never heard of") == true,
          "the host's record is still there, passes later")
}

do {
    // A store out of sight is not a store somebody emptied. Every directory
    // in the walk is read with a `try?`, so a profile that has been deleted,
    // or stashed behind a graft, or is waiting on a permission, comes back
    // holding nothing at all — and reading that as a sidebar cleared by hand
    // withdrew every session it held, forever. Graft stashes org folders
    // itself, so its own graft was the surest way to trigger it.
    try? fm.removeItem(at: Graft.claudeProjects)
    try? fm.removeItem(at: Graft.sessionRecordStateFile)

    let account = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    let org = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    let only = makeProfile("Claude-5", account: account, org: org)
    let onlyOrg = only.appending(path: "claude-code-sessions")
        .appending(path: account).appending(path: org)
    let id = "12121212-1212-4121-8121-121212121212"
    _ = makeTranscript(session: id, owner: account, org: org, title: "Only copy")

    let start = Date().addingTimeInterval(120)
    check(Graft.fileMissingSessionRecords(filingInto: [only], now: start).count == 1,
          "a session whose owner is here and whose record is not gets one")
    check(Graft.exists(onlyOrg.appending(path: "local_\(id).json")),
          "and it is on disk where the owner reads")

    // The profile goes out of sight the way a deleted one does: gone from
    // Application Support entirely, so the walk finds nothing of it.
    let aside = root.appending(path: "Claude-5.aside")
    try! fm.moveItem(at: only, to: aside)
    _ = Graft.fileMissingSessionRecords(filingInto: [], now: start.addingTimeInterval(60))
    check(Graft.loadSessionRecordState().withdrawn.isEmpty,
          "a pass that could not look anywhere withdraws nothing")
    try! fm.moveItem(at: aside, to: only)
    _ = Graft.fileMissingSessionRecords(filingInto: [only], now: start.addingTimeInterval(120))
    check(Graft.loadSessionRecordState().withdrawn.isEmpty,
          "and the session is still the sweep's to keep once the store is back")

    // Deleted by hand, with the store right there to be read: that is the
    // absence the rule is actually about — once the pass after agrees. Claude
    // re-files a session under a new record name as it runs, so there is a
    // moment when the old name has gone and the new one has not landed, and a
    // single pass cannot tell that from a delete.
    try! fm.removeItem(at: onlyOrg.appending(path: "local_\(id).json"))
    _ = Graft.fileMissingSessionRecords(filingInto: [only], now: start.addingTimeInterval(180))
    check(Graft.loadSessionRecordState().withdrawn.isEmpty,
          "one pass finding a record gone is a record being renamed, as often as not")
    check(Graft.loadSessionRecordState().vanished == [id],
          "so the pass notes it and leaves the next one something to agree with")
    _ = Graft.fileMissingSessionRecords(filingInto: [only], now: start.addingTimeInterval(240))
    check(Graft.loadSessionRecordState().withdrawn == [id],
          "a record still gone the pass after is one somebody deleted")

    // And a record that comes back under a new name is not a deletion at all.
    try? fm.removeItem(at: Graft.sessionRecordStateFile)
    _ = Graft.fileMissingSessionRecords(filingInto: [only], now: start.addingTimeInterval(300))
    let renamed = onlyOrg.appending(path: "local_\(id).json")
    let onDisk = try! Data(contentsOf: renamed)
    try! fm.removeItem(at: renamed)
    _ = Graft.fileMissingSessionRecords(filingInto: [only], now: start.addingTimeInterval(360))
    try! onDisk.write(to: onlyOrg.appending(path: "local_99999999-9999-4999-8999-999999999999.json"))
    _ = Graft.fileMissingSessionRecords(filingInto: [only], now: start.addingTimeInterval(420))
    check(Graft.loadSessionRecordState().withdrawn.isEmpty,
          "a session whose record turned up again under another name was never deleted")
}

do {
    // Graft names its records for the session, so the marker Claude leaves
    // when one is deleted names the session too. That is a deletion read
    // rather than inferred, and it needs no memory of earlier passes.
    try? fm.removeItem(at: Graft.claudeProjects)
    try? fm.removeItem(at: Graft.sessionRecordStateFile)

    let account = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    let org = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
    let home = makeProfile("Claude-6", account: account, org: org)
    let homeOrg = home.appending(path: "claude-code-sessions")
        .appending(path: account).appending(path: org)
    let id = "13131313-1313-4131-8131-131313131313"
    _ = makeTranscript(session: id, owner: account, org: org, title: "Named by its session")
    try! "1788024768893".write(to: homeOrg.appending(path: "deleted_\(id)"),
                              atomically: true, encoding: .utf8)

    let now = Date().addingTimeInterval(120)
    check(Graft.fileMissingSessionRecords(filingInto: [home], now: now).isEmpty,
          "a marker carrying the session's own name is a delete, first pass and all")
    check(!Graft.exists(homeOrg.appending(path: "local_\(id).json")),
          "so nothing is written for it")
    check(Graft.loadSessionRecordState().withdrawn == [id],
          "and it is written down, so the marker may be tidied away without the session coming back")

    // The marker outlives the withdrawal, and the next pass meets it again.
    try? fm.removeItem(at: Diagnostics.file)
    _ = Graft.fileMissingSessionRecords(filingInto: [home], now: now.addingTimeInterval(60))
    let events = ((try? String(contentsOf: Diagnostics.file, encoding: .utf8)) ?? "")
        .split(separator: "\n")
        .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
    check(!events.contains { $0["event"] as? String == "sweep.withdraw" },
          "a session withdrawn on an earlier pass is not withdrawn again because its marker is still there")
    let end = events.last { $0["event"] as? String == "sweep.end" }
    check(end?["withdrawn"] as? Int == 0 && end?["withdrawnInAll"] as? Int == 1,
          "and the end of the pass counts what it withdrew, with the running total named as one")
    try? fm.removeItem(at: Diagnostics.file)
}

do {
    try? fm.removeItem(at: Graft.claudeProjects)
    try? fm.removeItem(at: Graft.sessionRecordStateFile)
    let account = "a4a4a4a4-a4a4-4a4a-8a4a-a4a4a4a4a4a4"
    let org = "b4b4b4b4-b4b4-4b4b-8b4b-b4b4b4b4b4b4"
    let id = "c4c4c4c4-c4c4-4c4c-8c4c-c4c4c4c4c4c4"
    let home = makeProfile("Claude-Torn", account: account, org: org)
    let alias = makeProfile("Claude-Torn-Link", account: "OTHER", org: "LINK")
    defer { for profile in [home, alias] { try? fm.removeItem(at: profile) } }
    let folder = home.appending(path: "claude-code-sessions/\(account)/\(org)")
    linkTheOldWay(alias.appending(path: "claude-code-sessions/OTHER/LINK"), to: folder)
    let record = folder.appending(path: "local_original.json")
    let good = Data("{\"cliSessionId\":\"\(id)\",\"isArchived\":true}".utf8)
    let stamp = Date(timeIntervalSince1970: 1_600_000_000)
    try! Data(repeating: 123, count: good.count).write(to: record)
    try! fm.setAttributes([.modificationDate: stamp], ofItemAtPath: record.path)
    _ = makeTranscript(session: id, owner: account, org: org)

    check(Graft.fileMissingSessionRecords(filingInto: [home]).isEmpty,
          "a torn record seen through two profiles does not get a second, unarchived copy")
    let store = folder.resolvingSymlinksInPath().path
    Graft.saveSessionRecordState(Graft.SessionRecordState(records: [id: store]))
    for _ in 0..<2 { Graft.fileMissingSessionRecords(filingInto: [home]) }
    let state = Graft.loadSessionRecordState()
    check(state.withdrawn.isEmpty && state.vanished.isEmpty && state.records[id] == store,
          "two passes unable to read a record never count it as deleted")
    try! good.write(to: record)
    try! fm.setAttributes([.modificationDate: stamp], ofItemAtPath: record.path)
    check(Graft.sessionStoreContents().records[id] == store,
          "a failed read is retried even when the size and timestamp are unchanged")
}

do {
    // A store this pass could not read is not a store with nothing in it.
    // Everything sitting in one looks unfiled from outside, and a record
    // written fresh says the session is not archived — so a graft that
    // stashed a store had the sweep on the way past file its whole history
    // back, and every conversation archived by hand that day was in the
    // sidebar again by the afternoon.
    try? fm.removeItem(at: Graft.claudeProjects)
    try? fm.removeItem(at: Graft.sessionRecordStateFile)

    let account = "f1f1f1f1-f1f1-4f1f-8f1f-f1f1f1f1f1f1"
    let org = "f2f2f2f2-f2f2-4f2f-8f2f-f2f2f2f2f2f2"
    let home = makeProfile("Claude-7", account: account, org: org)
    let homeOrg = home.appending(path: "claude-code-sessions")
        .appending(path: account).appending(path: org)
    let id = "14141414-1414-4141-8141-141414141414"
    _ = makeTranscript(session: id, owner: account, org: org, title: "Archived by hand")

    let start = Date().addingTimeInterval(120)
    check(Graft.fileMissingSessionRecords(filingInto: [home], now: start).count == 1,
          "a session that closed without a record gets one")
    let record = homeOrg.appending(path: "local_\(id).json")

    // Archiving it is Claude writing the flag into the record this pass filed.
    var archived = (try! JSONSerialization.jsonObject(with: try! Data(contentsOf: record))) as! [String: Any]
    archived["isArchived"] = true
    try! JSONSerialization.data(withJSONObject: archived).write(to: record)

    // And then the store goes behind a graft, which is this app stashing the
    // organization folder under a hidden name of its own.
    let stash = homeOrg.deletingLastPathComponent()
        .appending(path: ".\(org)\(Graft.stashSuffix)")
    try! fm.moveItem(at: homeOrg, to: stash)

    check(Graft.fileMissingSessionRecords(filingInto: [home],
                                          now: start.addingTimeInterval(60)).isEmpty,
          "a pass that could not read the store files nothing back into it")
    check(!Graft.exists(homeOrg),
          "and does not build the organization folder back over the top of the stash")

    // Not `try!`: a pass that rebuilt the folder leaves the stash with
    // nowhere to go, and the checks below are a better account of what went
    // wrong than a trap on the way there.
    try? fm.moveItem(at: stash, to: homeOrg)
    check(Graft.fileMissingSessionRecords(filingInto: [home],
                                          now: start.addingTimeInterval(120)).isEmpty,
          "the store coming back into sight brings nothing with it either")
    let after = (try? Data(contentsOf: record))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(after?["isArchived"] as? Bool == true,
          "so a conversation archived by hand is still archived")
    check(((try? fm.contentsOfDirectory(atPath: homeOrg.path)) ?? []).count == 1,
          "and the profile has one record for it rather than two")

    check(!Graft.mayFileRecords(inOrganisation: homeOrg, storesRead: []),
          "an organization folder no walk got into is not one to write records into")
    check(Graft.mayFileRecords(inOrganisation: homeOrg,
                               storesRead: [homeOrg.resolvingSymlinksInPath().path]),
          "one the walk read is")
    let never = homeOrg.deletingLastPathComponent().appending(path: "f3f3f3f3-f3f3-4f3f-8f3f-f3f3f3f3f3f3")
    check(Graft.mayFileRecords(inOrganisation: never, storesRead: []),
          "and a folder that is simply not there yet is how a profile gets its first record")
}

do {
    // Every profile holding a chat store is read, because a record in one
    // means some Claude is already listing the session. Writing is a
    // different question with a different answer: a Claude profile this app
    // did not make belongs to whatever did make it, and filing into it puts
    // chats in somebody else's sidebar under names of this app's choosing.
    try? fm.removeItem(at: Graft.claudeProjects)
    try? fm.removeItem(at: Graft.sessionRecordStateFile)
    let list = Graft.applicationSupport
        .appending(path: "ClaudeGraft")
        .appending(path: "shortcuts.json")
    try? fm.removeItem(at: list)

    let account = "f4f4f4f4-f4f4-4f4f-8f4f-f4f4f4f4f4f4"
    let org = "f5f5f5f5-f5f5-4f5f-8f5f-f5f5f5f5f5f5"
    let stranger = makeProfile("Claude-Somebody-Else", account: account, org: org)
    let strangerOrg = stranger.appending(path: "claude-code-sessions")
        .appending(path: account).appending(path: org)
    let id = "15151515-1515-4151-8151-151515151515"
    _ = makeTranscript(session: id, owner: account, org: org, title: "Somebody else's")

    let start = Date().addingTimeInterval(120)
    check(Graft.fileMissingSessionRecords(filingInto: [Graft.mainProfile], now: start).isEmpty,
          "a session whose owner lives only on a profile this app never made is left where it is")
    check(((try? fm.contentsOfDirectory(atPath: strangerOrg.path)) ?? []).isEmpty,
          "and nothing of this app's is written into that profile")

    // A launcher knows its own profile, its source and nothing else, so the
    // list the window keeps is how a session owned by another of this app's
    // profiles is still filed by one.
    try! JSONSerialization
        .data(withJSONObject: [["id": UUID().uuidString,
                                "name": "Somebody Else",
                                "folder": "Claude-Somebody-Else"]])
        .write(to: list)
    check(Graft.fileMissingSessionRecords(filingInto: [Graft.mainProfile],
                                          now: start.addingTimeInterval(60)).count == 1,
          "the same profile is filed into once it is one of this app's own")
    check(Graft.recordFilingProfiles(named: []).contains { Graft.samePath($0, Graft.mainProfile) },
          "Claude's own profile is always one a record may be filed into")
    try? fm.removeItem(at: list)
    check(!Graft.recordFilingProfiles(named: []).contains { Graft.samePath($0, stranger) },
          "and a profile named in no list of this app's is not")
}

do {
    // A conversation carried on past a compaction gets a new command line
    // session, and the record names the ones it grew out of. Those older
    // transcripts sit on disk whole with no record naming them, which is
    // exactly what a session that closed without one looks like — so the
    // sweep filed them, and the sidebar showed the same conversation twice:
    // once as the person left it, once fresh and unarchived.
    try? fm.removeItem(at: Graft.claudeProjects)
    try? fm.removeItem(at: Graft.sessionRecordStateFile)

    let account = "f6f6f6f6-f6f6-4f6f-8f6f-f6f6f6f6f6f6"
    let org = "f7f7f7f7-f7f7-4f7f-8f7f-f7f7f7f7f7f7"
    let home = makeProfile("Claude-8", account: account, org: org)
    let homeOrg = home.appending(path: "claude-code-sessions")
        .appending(path: account).appending(path: org)

    let earlier = "16161616-1616-4161-8161-161616161616"
    let carriedOn = "17171717-1717-4171-8171-171717171717"
    _ = makeTranscript(session: earlier, owner: account, org: org, title: "Long conversation")
    _ = makeTranscript(session: carriedOn, owner: account, org: org, title: "Long conversation")

    // Claude's own record for the conversation as it stands now, naming the
    // session it carried on from — and archived, the way a person left it.
    let record: [String: Any] = ["sessionId": "local_18181818-1818-4181-8181-181818181818",
                                 "cliSessionId": carriedOn,
                                 "priorCliSessionIds": [earlier],
                                 "title": "Long conversation",
                                 "isArchived": true]
    try! JSONSerialization.data(withJSONObject: record)
        .write(to: homeOrg.appending(path: "local_18181818-1818-4181-8181-181818181818.json"))

    let now = Date().addingTimeInterval(120)
    check(Graft.fileMissingSessionRecords(filingInto: [home], now: now).isEmpty,
          "the transcript a conversation grew out of is not a session anybody lost")
    check(!Graft.exists(homeOrg.appending(path: "local_\(earlier).json")),
          "so the conversation is listed once, as its own record has it, and not again beside itself")

    let both = Graft.sessions(ofRecordAt: homeOrg.appending(path: "local_18181818-1818-4181-8181-181818181818.json"))
    check(both.cliSessionId == carriedOn && both.prior == [earlier],
          "a record says which session it holds now and which it has taken over")
}

do {
    // Editing a prompt or resuming a conversation starts a new session, and
    // the one left behind has no record naming it if the profile was grafted
    // at the time. Filing those put one conversation in a sidebar six times.
    try? fm.removeItem(at: Graft.claudeProjects)
    try? fm.removeItem(at: Graft.sessionRecordStateFile)

    let account = "e8e8e8e8-e8e8-4e8e-8e8e-e8e8e8e8e8e8"
    let org = "e9e9e9e9-e9e9-4e9e-8e9e-e9e9e9e9e9e9"
    let home = makeProfile("Claude-Copies", account: account, org: org)
    let homeOrg = home.appending(path: "claude-code-sessions")
        .appending(path: account).appending(path: org)

    func prompt(_ words: String, _ id: String, extra: String = "") -> String {
        "{\"parentUuid\":null,\"promptId\":\"\(id)\",\"cwd\":\"/Users/Shared/work\","
            + "\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"\(words)\"},"
            + "\(extra)\"uuid\":\"\(id)-u\",\"timestamp\":\"2026-08-29T17:05:00.000Z\"}"
    }

    // What counts as a prompt, read off one transcript.
    let reading = makeTranscript(session: "21212121-2121-4212-8212-212121212121", owner: account, org: org,
                                 said: "Review the PR", extra: [
        // A tool's output comes back as a user line, with a prompt id.
        "{\"promptId\":\"p-2\",\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":"
            + "[{\"tool_use_id\":\"t-1\",\"type\":\"tool_result\",\"content\":\"42 files\"}]},"
            + "\"timestamp\":\"2026-08-29T17:01:00.000Z\"}",
        // So does Claude's note about a command that ran.
        prompt("<local-command-stdout>ok</local-command-stdout>", "p-3", extra: "\"isMeta\":true,"),
        // And stopping a turn writes a line nobody typed.
        "{\"promptId\":\"p-5\",\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":"
            + "[{\"type\":\"text\",\"text\":\"[Request interrupted by user]\"}]},"
            + "\"timestamp\":\"2026-08-29T17:01:30.000Z\"}",
        // A prompt that came with an image carries its words in a text block.
        "{\"promptId\":\"p-4\",\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":"
            + "[{\"type\":\"image\",\"source\":{\"type\":\"base64\"}},{\"type\":\"text\",\"text\":\"What is this?\"}]},"
            + "\"timestamp\":\"2026-08-29T17:02:00.000Z\"}",
    ])
    let typed = Graft.promptsTyped(inTranscriptAt: reading)
    check(typed == [Graft.promptFingerprint("Review the PR"), Graft.promptFingerprint("What is this?")].compactMap { $0 },
          "the prompts a person typed are read, and a tool's output, Claude's own notes and a stopped turn are not")
    check(Graft.promptFingerprint("Review  the PR\n") == Graft.promptFingerprint("Review the PR"),
          "a prompt pasted again with different spacing is still the same prompt")
    try? fm.removeItem(at: reading)

    // The rule on its own, over facts made up for it.
    func facts(_ id: String, cwd: String = "/Users/Shared/work", owner: String = account,
               last: Double) -> Graft.SessionFacts {
        Graft.SessionFacts(cliSessionId: id, bridgeIds: ["cse_x"], ownerAccount: owner,
                           ownerOrganization: org, title: "Same title", cwd: cwd,
                           createdAt: 0, lastActivityAt: last, model: "m", effort: "e",
                           permissionMode: "auto", prompts: 1, branches: [])
    }
    func trace(_ asked: [String], opening: Int = 40, work: [String: Int] = [:]) -> Graft.ConversationTrace {
        Graft.ConversationTrace(prompts: asked, openingSize: opening, work: work)
    }
    let shared = ["h1": 4_000, "h2": 9_000]
    let copies = Graft.resumedCopies([
        (facts("kept", last: 5), trace(["a", "b", "c"], work: shared.merging(["k1": 6_000]) { $1 })),
        (facts("retried", last: 9), trace(["a", "b"], work: shared.merging(["r1": 80]) { $1 })),
        (facts("drafted", last: 9), trace(["a", "b"], work: shared.merging(["d1": 9_097]) { $1 })),
        (facts("implemented", last: 9), trace(["a"], work: ["i1": 40 + Graft.ConversationTrace.editWeight])),
        (facts("branch", last: 3), trace(["a", "d"])),
        (facts("twin-old", last: 1), trace(["x"])),
        (facts("twin-new", last: 2), trace(["x"])),
        (facts("hi-one", last: 1), trace(["hi"], opening: 2)),
        (facts("hi-two", last: 2), trace(["hi", "sync my profiles"], opening: 2)),
        (facts("elsewhere", cwd: "/Users/Shared/other", last: 1), trace(["a"])),
        (facts("someone-else", owner: "f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f0f0", last: 1), trace(["a"])),
        (facts("other-opening", last: 1), trace(["b"])),
    ])
    check(copies.contains("retried"),
          "a session whose every prompt a longer one also holds is a copy, however recently it was touched")
    check(!copies.contains("kept"), "and the conversation holding them all is not")
    check(!copies.contains("drafted"),
          "the same questions are not the same conversation when one of them holds an answer the other lacks")
    check(!copies.contains("implemented"), "and a session that edited a file is never a copy")
    check(!copies.contains("branch"), "a branch that asked anything of its own is not a copy")
    check(copies.contains("twin-old") && !copies.contains("twin-new"),
          "of two sessions that asked exactly the same, the one active last is the one kept")
    check(!copies.contains("hi-one"), "an opening that says nothing identifies no conversation")
    check(!copies.contains("elsewhere") && !copies.contains("someone-else"),
          "the same prompt in another folder or another account is another conversation")
    check(!copies.contains("other-opening"),
          "a retry starts where the original did, so a different opening is a different chat")

    // A fork copies the whole conversation and asks more, which from the
    // transcripts alone is exactly what a resumed copy looks like.
    let forkedAway = [
        (facts("original", last: 5), trace(["a", "b"], work: shared)),
        (facts("forked", last: 9), trace(["a", "b", "f"], work: shared.merging(["f1": 3_000]) { $1 })),
        (facts("retried-original", last: 1), trace(["a"], work: ["h1": 4_000])),
    ]
    check(Graft.resumedCopies(forkedAway).contains("original"),
          "judged by transcripts alone, an original whose fork asked more reads as a copy of it")
    let forkAware = Graft.resumedCopies(forkedAway, forks: ["forked": "original"])
    check(!forkAware.contains("original") && !forkAware.contains("forked"),
          "so neither half of a fork its record owns up to is ever a copy of the other")
    check(forkAware.contains("retried-original"),
          "while a retry of the original is still the copy it always was")
    let freshFork = [(facts("source", last: 5), trace(["a", "b"], work: shared)),
                     (facts("fresh-fork", last: 9), trace(["a", "b"], work: shared))]
    check(Graft.resumedCopies(freshFork, forks: ["fresh-fork": "source"]).isEmpty,
          "and a fork that has asked nothing of its own yet leaves its source standing")

    // And end to end, through a pass.
    let longer = "22222222-2222-4222-8222-222222222222"
    let retried = "23232323-2323-4232-8232-232323232323"
    let branched = "24242424-2424-4242-8242-242424242424"
    let answered = "25252525-2525-4252-8252-252525252525"
    let greeted = "26262626-2626-4262-8262-262626262626"
    _ = makeTranscript(session: longer, owner: account, org: org, title: "Multi-account sync",
                       last: "2026-08-29T18:00:00.000Z", said: "Two accounts, one history?",
                       extra: [prompt("Then test it", "p-9")])
    _ = makeTranscript(session: retried, owner: account, org: org, title: "Multi-account sync",
                       last: "2026-08-29T19:00:00.000Z", said: "Two accounts, one history?")
    _ = makeTranscript(session: branched, owner: account, org: org, title: "Multi-account sync",
                       said: "Two accounts, one history?",
                       extra: [prompt("Give me a command to delete them", "p-8")])
    // Asked only what the longer one asked, and answered it where the longer
    // one did not: the draft that exists nowhere else.
    let draft = String(repeating: "A finished comment, ready to paste. ", count: 30)
    _ = makeTranscript(session: answered, owner: account, org: org, title: "Multi-account sync",
                       said: "Two accounts, one history?", extra: [
        "{\"parentUuid\":\"u-1\",\"cwd\":\"/Users/Shared/work\",\"message\":{\"id\":\"m-9\","
            + "\"content\":[{\"type\":\"text\",\"text\":\"\(draft)\"}]},\"type\":\"assistant\","
            + "\"uuid\":\"a-draft\",\"timestamp\":\"2026-08-29T17:20:00.000Z\"}",
    ])
    // And a greeting, which the longer one also happens to contain.
    _ = makeTranscript(session: greeted, owner: account, org: org, said: "hi")
    _ = makeTranscript(session: "27272727-2727-4272-8272-272727272727", owner: account, org: org,
                       last: "2026-08-29T20:00:00.000Z", said: "hi",
                       extra: [prompt("Now sync my profiles please", "p-7")])
    let filed = Set(Graft.fileMissingSessionRecords(filingInto: [home], now: Date().addingTimeInterval(120))
        .map(\.cliSessionId))
    check(filed.isSuperset(of: [longer, branched]) && !filed.contains(retried),
          "a pass files the conversation and its real branch, and not the copy it left behind")
    check(filed.contains(answered),
          "and files a retry that holds an answer of its own, since that answer is nowhere else")
    check(filed.contains(greeted),
          "and files a chat that only said hi, which is no copy of anything")
    check(!Graft.exists(homeOrg.appending(path: "local_\(retried).json")),
          "so the sidebar lists that conversation once")
}

do {
    // Archiving is a record write, and every route a pass can take past an
    // archived record has to leave the flag where it found it. These are the
    // four shapes an archived record turns up in.
    try? fm.removeItem(at: Graft.claudeProjects)
    try? fm.removeItem(at: Graft.sessionRecordStateFile)

    let account = "f8f8f8f8-f8f8-4f8f-8f8f-f8f8f8f8f8f8"
    let org = "f9f9f9f9-f9f9-4f9f-8f9f-f9f9f9f9f9f9"
    let home = makeProfile("Claude-9", account: account, org: org)
    let homeOrg = home.appending(path: "claude-code-sessions")
        .appending(path: account).appending(path: org)
    var clock = Date().addingTimeInterval(120)
    func pass() -> [Graft.SessionFacts] {
        clock = clock.addingTimeInterval(120)
        return Graft.fileMissingSessionRecords(filingInto: [home], now: clock)
    }
    /// Claude archiving a record in place: the flag flipped, everything else
    /// left as it was.
    func archive(_ file: URL) {
        guard var record = (try? Data(contentsOf: file))
            .flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        else { return check(false, "there was a record at \(file.lastPathComponent) to archive") }
        record["isArchived"] = true
        try! JSONSerialization.data(withJSONObject: record).write(to: file, options: .atomic)
    }
    func archived(_ file: URL) -> Bool {
        (try? Data(contentsOf: file))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .flatMap { $0["isArchived"] as? Bool } ?? false
    }

    // One: a record this app filed, archived by hand, with nothing else
    // happening. The pass after has no reason to touch it and does not.
    let quiet = "19191919-1919-4191-8191-191919191919"
    _ = makeTranscript(session: quiet, owner: account, org: org, title: "Archived and left alone")
    check(pass().count == 1, "a session that closed without a record gets one")
    let quietRecord = homeOrg.appending(path: "local_\(quiet).json")
    archive(quietRecord)
    check(pass().isEmpty && archived(quietRecord),
          "a record archived by hand is still archived after a pass that files nothing")

    // Two: the same, but the transcript moves on afterwards — which is the
    // one thing that sends a pass back to a record it wrote. The flag says
    // Claude has been here since, so the record stops being this app's.
    let moving = "1a1a1a1a-1a1a-41a1-81a1-1a1a1a1a1a1a"
    _ = makeTranscript(session: moving, owner: account, org: org, title: "Still being written")
    _ = pass()
    let movingRecord = homeOrg.appending(path: "local_\(moving).json")
    check(Graft.loadSessionRecordState().authored[moving] != nil,
          "a record this app filed is one it knows it wrote")
    archive(movingRecord)
    _ = makeTranscript(session: moving, owner: account, org: org, title: "Still being written",
                       last: "2026-08-29T19:30:00.000Z")
    check(pass().isEmpty && archived(movingRecord),
          "and a transcript moving on past an archived record does not unarchive it")
    check(Graft.loadSessionRecordState().authored[moving] == nil,
          "the pass gives up its claim instead, the record having been rewritten by another hand")

    // Three: Claude takes the session over and re-files it under a name of
    // its own, archived. The name this app used is gone, and nothing brings
    // it back — the session is recorded, under the id the record carries.
    let renamed = "1b1b1b1b-1b1b-41b1-81b1-1b1b1b1b1b1b"
    _ = makeTranscript(session: renamed, owner: account, org: org, title: "Taken over")
    _ = pass()
    let mine = homeOrg.appending(path: "local_\(renamed).json")
    var host = (try! JSONSerialization.jsonObject(with: try! Data(contentsOf: mine))) as! [String: Any]
    host["sessionId"] = "local_1c1c1c1c-1c1c-41c1-81c1-1c1c1c1c1c1c"
    host["isArchived"] = true
    let theirs = homeOrg.appending(path: "local_1c1c1c1c-1c1c-41c1-81c1-1c1c1c1c1c1c.json")
    try! fm.removeItem(at: mine)
    try! JSONSerialization.data(withJSONObject: host).write(to: theirs)
    _ = makeTranscript(session: renamed, owner: account, org: org, title: "Taken over",
                       last: "2026-08-29T20:00:00.000Z")
    check(pass().isEmpty, "a session re-filed under Claude's own name is not a session missing a record")
    check(!Graft.exists(mine) && archived(theirs),
          "so the name this app used stays gone, and the archived record keeps its flag")

    // Four: an archived record caught mid-write, which parses as nothing at
    // all. One pass cannot tell that from a delete and does not guess.
    let half = "1d1d1d1d-1d1d-41d1-81d1-1d1d1d1d1d1d"
    _ = makeTranscript(session: half, owner: account, org: org, title: "Caught mid-write")
    _ = pass()
    let halfRecord = homeOrg.appending(path: "local_\(half).json")
    archive(halfRecord)
    let whole = try! Data(contentsOf: halfRecord)
    try! Data("{\"cliSess".utf8).write(to: halfRecord, options: .atomic)
    check(pass().isEmpty, "a record that will not parse is not a record to be written again")
    try! whole.write(to: halfRecord, options: .atomic)
    check(pass().isEmpty && archived(halfRecord),
          "and once it reads again it is the archived record it always was")
}

section("Mirrored chat folders")

do {
    // A record on one side and not the other is either one just written or one
    // just deleted, and on disk those are the same thing. What tells them
    // apart is whether the last pass saw it on both — so the baseline is the
    // whole rule, and getting it backwards either loses a new chat or brings a
    // deleted one back.
    check(Graft.digest(Data("a chat record".utf8)) == Graft.digest(Data("a chat record".utf8)),
          "the same bytes digest the same way twice")
    check(Graft.digest(Data("a chat record".utf8)) != Graft.digest(Data("a chat recorD".utf8)),
          "and one byte apart digests differently")

    check(Graft.mirrorDecision(one: "x", other: "x", baseline: "x") == .nothing,
          "two folders holding the same record have nothing to do")
    check(Graft.mirrorDecision(one: nil, other: nil, baseline: "x") == .nothing,
          "and a record gone from both is gone")

    check(Graft.mirrorDecision(one: "x", other: nil, baseline: nil) == .copyToOther,
          "a record the last pass never saw is a new one, and it crosses over")
    check(Graft.mirrorDecision(one: nil, other: "x", baseline: nil) == .copyToOne,
          "whichever side wrote it")

    check(Graft.mirrorDecision(one: "x", other: nil, baseline: "x") == .removeFromOne,
          "a record both sides held, now gone from one, was deleted rather than never written")
    check(Graft.mirrorDecision(one: nil, other: "x", baseline: "x") == .removeFromOther,
          "and the deletion carries across rather than the record coming back")

    check(Graft.mirrorDecision(one: "y", other: "x", baseline: "x") == .copyToOther,
          "the side that moved away from what both held is the side that changed")
    check(Graft.mirrorDecision(one: "x", other: "y", baseline: "x") == .copyToOne,
          "read either way round")

    check(Graft.mirrorDecision(one: "y", other: "z", baseline: "x") == .conflict,
          "two sides that both moved is not a question this can answer")
    check(Graft.mirrorDecision(one: "y", other: "z", baseline: nil) == .conflict,
          "nor is one with nothing remembered behind it")
    check(Graft.mirrorDecision(one: "y", other: nil, baseline: "x") == .conflict,
          "and a record edited on one side while the other deleted it is the same question")

    // The state file loads from a version that never wrote it, claiming
    // nothing, the way the session record state does.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    check(Graft.loadMirrorState() == Graft.MirrorState(),
          "with no state file yet, a pass starts remembering nothing")
    var state = Graft.MirrorState()
    state.pairs["a\u{0000}b"] = ["local_1.json": "beef"]
    Graft.saveMirrorState(state)
    check(Graft.loadMirrorState() == state,
          "and what one pass wrote down is what the next one reads back")
    try! Data("{}".utf8).write(to: Graft.mirrorStateFile)
    check(Graft.loadMirrorState() == Graft.MirrorState(),
          "a state file from before any of this existed loads as a pass with nothing remembered")
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    let home = makeProfile("Claude-Unreadable", account: "OLD", org: "ONE", chats: ["owned"])
    let source = makeProfile("Claude-Unreadable-Src", account: "NEW", org: "TWO", chats: ["shared"])
    let mine = home.appending(path: "claude-code-sessions/OLD/ONE")
    let theirs = source.appending(path: "claude-code-sessions/NEW/TWO")
    let stash = Graft.stashURL(for: mine)
    let file = Graft.mirrorStateFile
    let broken = Data("{broken".utf8)
    defer { for url in [home, source, file] { try? fm.removeItem(at: url) } }
    try! broken.write(to: file)
    Graft.graft(from: source, into: home)
    check(Graft.mirrorChatFolders(mine, theirs) == 0 && !Graft.exists(stash)
          && records(in: mine) == ["local_owned.json"] && records(in: theirs) == ["local_shared.json"],
          "an unreadable mirror file never starts a new merge or puts a profile's own chats away")
    check((try? Graft.deleteProfile(home)) == nil && Graft.exists(home),
          "a profile stays in place when its pairs cannot be read")
    check((try? Data(contentsOf: file)) == broken, "a failed mirror pass leaves the damaged file intact")

    try! Data("{}".utf8).write(to: file)
    Graft.graft(from: source, into: home)
    let saved = try! Data(contentsOf: file)
    try! Data(#"{"pairs":null}"#.utf8).write(to: file)
    Graft.ungraft(home)
    check(Graft.exists(stash) && records(in: mine) == ["local_owned.json", "local_shared.json"],
          "an unreadable pair list leaves a shared history and its stash together")
    try! saved.write(to: file)
    Graft.ungraft(home)
    check(!Graft.exists(stash) && records(in: mine) == ["local_owned.json"],
          "the next pass can hand back borrowed chats once the pair list reads again")
}

do {
    let account = "f7f7f7f7-f7f7-4f7f-8f7f-f7f7f7f7f7f7"
    let org = "e7e7e7e7-e7e7-4e7e-8e7e-e7e7e7e7e7e7"
    let id = "d7d7d7d7-d7d7-4d7d-8d7d-d7d7d7d7d7d7"
    let home = makeProfile("Claude-Unreadable-Sessions", account: account, org: org)
    let transcript = makeTranscript(session: id, owner: account, org: org)
    let file = Graft.sessionRecordStateFile
    let saved = try? Data(contentsOf: file)
    let broken = Data(#"{"withdrawn":null}"#.utf8)
    Graft.claudeConfigFileOverride = root.appending(path: "missing-login.json")
    defer {
        Graft.claudeConfigFileOverride = nil
        for url in [home, transcript, file] { try? fm.removeItem(at: url) }
        try? saved?.write(to: file)
    }
    try! broken.write(to: file)
    check(Graft.fileMissingSessionRecords(filingInto: [home]).isEmpty && chatsVisible(to: home).isEmpty,
          "a sweep cannot bring back a withdrawn chat when the session file will not read")
    check((try? Data(contentsOf: file)) == broken, "the damaged session file is kept intact")
    check(Graft.stateReportText(checkingRunning: false).contains("session-records.json could not be read"),
          "the report names the file that stopped recovery")
    try! Data("{}".utf8).write(to: file)
    check(Graft.fileMissingSessionRecords(filingInto: [home]).contains { $0.cliSessionId == id },
          "a readable session file lets recovery resume on the next pass")
}

do {
    // A bundle written by a version that still had the choice carries a
    // `mirrorChats` key. Decoding ignores what it does not know, so nothing
    // has to be rewritten for one to migrate — it just stops being asked.
    let old = try! JSONDecoder().decode(GraftConfig.self,
        from: Data("{\"profileDir\":\"/tmp/p\",\"sourceDir\":\"/tmp/s\",\"mirrorChats\":false}".utf8))
    check(old.profileDir == "/tmp/p" && old.sourceDir == "/tmp/s",
          "a shortcut written while linking was still an option reads back without complaint")

    try? fm.removeItem(at: Graft.mirrorStateFile)
    let source = makeProfile("Claude-Src", account: "SRCACC", org: "SRCORG", chats: ["one", "two"])
    let borrower = makeProfile("Claude-Mirror", account: "OWNACC", org: "OWNORG")
    let srcOrg = source.appending(path: "claude-code-sessions")
        .appending(path: "SRCACC").appending(path: "SRCORG")
    let ownOrg = borrower.appending(path: "claude-code-sessions")
        .appending(path: "OWNACC").appending(path: "OWNORG")

    // What a released version left on disk: the profile's own chats in the
    // stash and a link where they used to be. Built by hand because nothing
    // in this app makes one any more, which is the point of the test.
    let ownStash = ownOrg.deletingLastPathComponent().appending(path: ".OWNORG.graft-own")
    try! fm.createDirectory(at: ownStash, withIntermediateDirectories: true)
    try! "{}".write(to: ownStash.appending(path: "local_mine.json"),
                    atomically: true, encoding: .utf8)
    try! fm.removeItem(at: ownOrg)
    try! fm.createSymbolicLink(at: ownOrg, withDestinationURL: srcOrg)
    check(Graft.isSymlink(ownOrg), "the profile starts out with a link where its chats go")

    Graft.apply(GraftConfig(profileDir: borrower.path, sourceDir: source.path))
    check(!Graft.isSymlink(ownOrg) && Graft.isDirectory(ownOrg),
          "converting takes the link away and leaves a folder the profile can write into")
    check(Graft.exists(ownOrg.appending(path: "local_one.json"))
          && Graft.exists(ownOrg.appending(path: "local_two.json")),
          "and the first pass fills it with the chats it was borrowing")
    check(Graft.exists(srcOrg.appending(path: "local_one.json")),
          "the source keeps its own, since a copy was made rather than a move")

    // The whole point: the borrowing profile writes, and the change crosses.
    try! Data("{\"isArchived\":true}".utf8)
        .write(to: ownOrg.appending(path: "local_one.json"))
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check((try? String(contentsOf: srcOrg.appending(path: "local_one.json"), encoding: .utf8))
            == "{\"isArchived\":true}",
          "a record the borrowing profile rewrote reaches the source")

    // And the other way, which is how it sees anything new.
    try! Data("{\"title\":\"three\"}".utf8)
        .write(to: srcOrg.appending(path: "local_three.json"))
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(Graft.exists(ownOrg.appending(path: "local_three.json")),
          "a chat started on the source turns up in the profile borrowing from it")

    // A delete is not an absence to be filled back in.
    try! fm.removeItem(at: ownOrg.appending(path: "local_two.json"))
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(!Graft.exists(srcOrg.appending(path: "local_two.json")),
          "a chat deleted on one side is deleted on the other, not copied back")
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(!Graft.exists(ownOrg.appending(path: "local_two.json")),
          "and it stays deleted through the pass after")

    // Both sides moved. The record that says it moved later is the one kept.
    try! Data("{\"lastActivityAt\":100}".utf8).write(to: ownOrg.appending(path: "local_one.json"))
    try! Data("{\"lastActivityAt\":200}".utf8).write(to: srcOrg.appending(path: "local_one.json"))
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check((try? String(contentsOf: ownOrg.appending(path: "local_one.json"), encoding: .utf8))
            == "{\"lastActivityAt\":200}",
          "with both sides rewritten, the record that moved more recently wins")

    // Everything else in the folder is the profile's own business.
    try! Data("{}".utf8).write(to: ownOrg.appending(path: "scheduled-tasks.json"))
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(!Graft.exists(srcOrg.appending(path: "scheduled-tasks.json")),
          "a file that is not a record or a marker is left where its profile put it")

    // A folder that cannot be listed is not an empty one, and here reading it
    // as empty would delete every record on the other side.
    let unreadable = borrower.appending(path: "not-a-folder")
    try! Data("{}".utf8).write(to: unreadable)
    let before = ((try? fm.contentsOfDirectory(atPath: srcOrg.path)) ?? []).count
    check(Graft.mirrorChatFolders(unreadable, srcOrg) == 0,
          "a pass that could not read one side does nothing at all")
    check(((try? fm.contentsOfDirectory(atPath: srcOrg.path)) ?? []).count == before,
          "so the side it could read is left exactly as it was")

    let record = ownOrg.appending(path: "local_three.json")
    let peer = srcOrg.appending(path: "local_three.json")
    let original = try! Data(contentsOf: peer)
    try! fm.removeItem(at: record)
    try! fm.createSymbolicLink(at: record, withDestinationURL: ownOrg.appending(path: "missing"))
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check((try? Data(contentsOf: peer)) == original && Graft.isSymlink(record),
          "a record that was listed but could not be read leaves its peer intact")
    try! fm.removeItem(at: record)
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(!Graft.exists(peer), "once that name disappears its deletion still carries across")

    try! fm.removeItem(at: ownOrg)
    try! fm.createSymbolicLink(at: ownOrg, withDestinationURL: srcOrg)
    Graft.ungraft(borrower)
    check(Graft.exists(srcOrg.appending(path: "local_one.json")),
          "ending a mirror whose folder now links to the lender leaves the lender's chats in place")
}

do {
    // Archive a chat in the profile that borrowed it, then open the profile it
    // was borrowed from. The second one is not running `apply` — it has no
    // source of its own — so unless a pass goes looking for every pair this
    // app knows about, the change sits there and the sidebar being built never
    // sees it. That is the whole workflow the mirror exists for.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let host = makeProfile("Claude-Host", account: "HOSTACC", org: "HOSTORG", chats: ["shared"])
    let guest = makeProfile("Claude-Guest", account: "GUESTACC", org: "GUESTORG")
    let hostOrg = host.appending(path: "claude-code-sessions")
        .appending(path: "HOSTACC").appending(path: "HOSTORG")
    let guestOrg = guest.appending(path: "claude-code-sessions")
        .appending(path: "GUESTACC").appending(path: "GUESTORG")

    Graft.apply(GraftConfig(profileDir: guest.path, sourceDir: host.path))
    check(Graft.exists(guestOrg.appending(path: "local_shared.json")),
          "the borrowing profile starts with a copy of the chat")

    // The borrowing profile archives it, the way a Claude with a real folder
    // now can.
    try! Data("{\"isArchived\":true}".utf8)
        .write(to: guestOrg.appending(path: "local_shared.json"))

    // And the source is opened. Nothing hands it the pair; it works it out
    // from what earlier passes wrote down.
    check(Graft.mirrorKnownPairs() > 0,
          "opening the source puts every pair this app knows about back in step")
    check((try? String(contentsOf: hostOrg.appending(path: "local_shared.json"), encoding: .utf8))
            == "{\"isArchived\":true}",
          "so the archive made in the borrowing profile is there when the source builds its sidebar")
    check(Graft.mirrorKnownPairs() == 0,
          "and a pass with nothing left to carry moves nothing")
}

func writeChatRecord(_ record: [String: Any], _ folder: URL, _ name: String) {
    try! JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
        .write(to: folder.appending(path: name))
}

func chatRecord(_ folder: URL, _ name: String) -> [String: Any] {
    (try? Data(contentsOf: folder.appending(path: name)))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
}

func editChatRecord(_ folder: URL, _ name: String, _ change: (inout [String: Any]) -> Void) {
    var record = chatRecord(folder, name)
    change(&record)
    writeChatRecord(record, folder, name)
}

do {
    // Claude writes a chat's whole record back every time it shows the chat,
    // and archiving leaves lastActivityAt where it was. So two sides that both
    // moved since the last pass are far more often an archive on one and a
    // glance on the other than two edits of the same thing — and keeping one
    // whole record, the borrower's on a tie, put the old isArchived straight
    // back over the archive on both sides.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let source = makeProfile("Claude-Fields-Src", account: "FSRC", org: "FSRCORG")
    let borrower = makeProfile("Claude-Fields", account: "FOWN", org: "FOWNORG")
    let srcOrg = source.appending(path: "claude-code-sessions/FSRC/FSRCORG")
    let ownOrg = borrower.appending(path: "claude-code-sessions/FOWN/FOWNORG")
    let name = "local_fields.json"
    let shared: [String: Any] = ["isArchived": false, "lastActivityAt": 1000,
                                 "lastFocusedAt": 1000, "title": "A chat"]
    writeChatRecord(shared, ownOrg, name)
    writeChatRecord(shared, srcOrg, name)
    Graft.mirrorChatFolders(ownOrg, srcOrg)

    editChatRecord(srcOrg, name) { $0["isArchived"] = true }
    editChatRecord(ownOrg, name) { $0["lastFocusedAt"] = 2000 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(srcOrg, name)["isArchived"] as? Bool == true
            && chatRecord(ownOrg, name)["isArchived"] as? Bool == true,
          "a chat archived on one side stays archived when the other side has only shown it since")
    check(chatRecord(srcOrg, name)["lastFocusedAt"] as? Int == 2000,
          "and what the other side did is kept too, rather than one whole record standing in for both")
    check(Graft.mirrorChatFolders(ownOrg, srcOrg) == 0,
          "after which a pass has nothing left to carry")

    editChatRecord(ownOrg, name) { $0["lastAssistantCliSessionId"] = "later" }
    editChatRecord(srcOrg, name) { $0["isArchived"] = false; $0["autoArchiveExempt"] = true }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(ownOrg, name)["isArchived"] as? Bool == false
            && chatRecord(ownOrg, name)["autoArchiveExempt"] as? Bool == true
            && chatRecord(srcOrg, name)["lastAssistantCliSessionId"] as? String == "later",
          "an unarchive survives the same way, which no rule about archived records winning could keep")

    editChatRecord(srcOrg, name) { $0["keptDirtyWorktree"] = true }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    editChatRecord(srcOrg, name) { $0["keptDirtyWorktree"] = nil }
    editChatRecord(ownOrg, name) { $0["lastFocusedAt"] = 3000 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(ownOrg, name)["keptDirtyWorktree"] == nil
            && chatRecord(srcOrg, name)["lastFocusedAt"] as? Int == 3000,
          "a field one side took out is gone from both")

    editChatRecord(ownOrg, name) { $0["lastFocusedAt"] = 4000 }
    editChatRecord(srcOrg, name) { $0["lastFocusedAt"] = 5000 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(ownOrg, name)["lastFocusedAt"] as? Int == 5000
            && chatRecord(srcOrg, name)["lastFocusedAt"] as? Int == 5000,
          "a time both sides changed takes the later of the two")

    editChatRecord(ownOrg, name) { $0["title"] = "the borrower's" }
    editChatRecord(srcOrg, name) { $0["title"] = "the source's" }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(srcOrg, name)["title"] as? String == "the borrower's",
          "anything else both sides changed is settled as the whole record used to be: on a tie, the borrower's")
    editChatRecord(ownOrg, name) { $0["title"] = "the borrower's again" }
    editChatRecord(srcOrg, name) { $0["title"] = "the source's again"; $0["lastActivityAt"] = 9000 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(ownOrg, name)["title"] as? String == "the source's again",
          "and otherwise the side whose record says it moved last")

    // A Claude still showing a chat as archived after a pass wrote the
    // unarchive underneath it, unarchiving it there, writes the same false the
    // pass did; what moved is resumedAt, which Claude sets when it unarchives.
    editChatRecord(srcOrg, name) { $0["isArchived"] = false; $0["resumedAt"] = 200 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    editChatRecord(ownOrg, name) { $0["isArchived"] = false; $0["resumedAt"] = 300 }
    editChatRecord(srcOrg, name) { $0["isArchived"] = true }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(srcOrg, name)["isArchived"] as? Bool == false,
          "an unarchive counts on the side that made it even when the flag comes back as it already was")
    editChatRecord(ownOrg, name) { $0["isArchived"] = true }
    editChatRecord(srcOrg, name) { $0["isArchived"] = false; $0["resumedAt"] = 400 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(ownOrg, name)["isArchived"] as? Bool == false
            && chatRecord(srcOrg, name)["isArchived"] as? Bool == false,
          "and it outlasts an archive made against it on the other side, whichever side each was made on")

    // Claude only moves lastActivityAt forward, so a side that comes back with
    // an earlier one is a running Claude writing back a copy from before the
    // other side's last turn reached it.
    editChatRecord(srcOrg, name) { $0["isArchived"] = true; $0["lastActivityAt"] = 20000 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    editChatRecord(ownOrg, name) { $0["isArchived"] = false; $0["lastActivityAt"] = 9000; $0["lastFocusedAt"] = 30000 }
    editChatRecord(srcOrg, name) { $0["lastFocusedAt"] = 25000 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(ownOrg, name)["isArchived"] as? Bool == true
            && chatRecord(srcOrg, name)["isArchived"] as? Bool == true,
          "a record that comes back with older activity than both sides agreed on is settled whole, and the later one keeps its archive")

    // Claude skips a record it cannot read, so an empty file carried over a
    // whole one takes the chat out of both sidebars.
    try! Data().write(to: ownOrg.appending(path: name))
    editChatRecord(srcOrg, name) { $0["isArchived"] = true }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chatRecord(srcOrg, name)["isArchived"] as? Bool == true
            && chatRecord(ownOrg, name)["isArchived"] as? Bool == true,
          "an empty record never replaces a readable one, and its side gets the readable copy back")
    try! Data().write(to: ownOrg.appending(path: name))
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(!chatRecord(srcOrg, name).isEmpty && !chatRecord(ownOrg, name).isEmpty,
          "even when the empty file is the only thing that changed since the last pass")

    // What an upgrade finds: a pair and its baseline, and no fields yet.
    let key = Graft.pairKey(ownOrg, srcOrg)
    try? fm.removeItem(at: Graft.mirrorFieldsFolder)
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(Graft.loadRecordBaselines(for: key)[name]?.fields?["isArchived"] != nil,
          "a pair mirrored before fields were kept has them written down on its next pass")
    var state = Graft.loadMirrorState()
    state.pairs.removeValue(forKey: key)
    Graft.saveMirrorState(state)
    check(Graft.loadRecordBaselines(for: key).isEmpty,
          "and a pair that stops being mirrored takes its fields with it")
}

do {
    // Pairs that share a source pass a change along one pair at a time, in
    // the order of their keys: a chat archived in the borrower that comes last
    // reached the source on the first round and the borrower before it only on
    // the next, so a launcher that stopped after one round opened its Claude a
    // change behind.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let source = makeProfile("Claude-Hub", account: "HUB", org: "HUBORG")
    let first = makeProfile("Claude-Hub-A", account: "HUBA", org: "HUBAORG")
    let second = makeProfile("Claude-Hub-B", account: "HUBB", org: "HUBBORG")
    let hub = source.appending(path: "claude-code-sessions/HUB/HUBORG")
    let a = first.appending(path: "claude-code-sessions/HUBA/HUBAORG")
    let b = second.appending(path: "claude-code-sessions/HUBB/HUBBORG")
    let name = "local_hub.json"
    let shared: [String: Any] = ["isArchived": false, "lastActivityAt": 1000, "lastFocusedAt": 1000]
    for folder in [hub, a, b] { writeChatRecord(shared, folder, name) }
    Graft.mirrorChatFolders(a, hub)
    Graft.mirrorChatFolders(b, hub)

    editChatRecord(b, name) { $0["isArchived"] = true }
    editChatRecord(a, name) { $0["lastFocusedAt"] = 2000 }
    Graft.mirrorKnownPairs()
    check([hub, a, b].allSatisfy { chatRecord($0, name)["isArchived"] as? Bool == true },
          "a chat archived in the borrower whose pair comes last is archived everywhere after one pass")
    check([hub, a, b].allSatisfy { chatRecord($0, name)["lastFocusedAt"] as? Int == 2000 },
          "and the other borrower's glance at it reaches all three as well")
    check(Graft.mirrorKnownPairs() == 0, "with nothing left over for the pass after")
}

do {
    // Everything an earlier version can leave behind, converted.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let src = makeProfile("Claude-Legacy-Src", account: "LSRC", org: "LORG", chats: ["kept"])
    let old = makeProfile("Claude-Legacy", account: "LOWN", org: "LOWNORG", chats: ["mine"])
    let srcOrg = src.appending(path: "claude-code-sessions").appending(path: "LSRC").appending(path: "LORG")
    let ownOrg = old.appending(path: "claude-code-sessions").appending(path: "LOWN").appending(path: "LOWNORG")
    let stash = ownOrg.deletingLastPathComponent()
        .appending(path: ".LOWNORG\(Graft.stashSuffix)")

    // Grafted the old way, which stashes what the profile had.
    linkTheOldWay(ownOrg, to: srcOrg)
    check(Graft.isSymlink(ownOrg) && Graft.exists(stash),
          "a released version leaves a link with the profile's own chats stashed beside it")

    Graft.apply(GraftConfig(profileDir: old.path, sourceDir: src.path))
    check(!Graft.isSymlink(ownOrg) && Graft.exists(stash),
          "converting takes the link and leaves the stash exactly where it was")
    check(Graft.exists(ownOrg.appending(path: "local_kept.json")),
          "and the profile has its own copy of what it was borrowing")

    // The upgrade's whole promise. A released version put the profile's own
    // chats in the stash and left a link standing in for them, so the sidebar
    // showed the source's history instead of its own. Converting has to fetch
    // them back out and merge the two, or upgrading reads as a history that
    // never came back.
    check(chatsVisible(to: old) == ["local_kept.json", "local_mine.json"],
          "the chats the link stood in for are fetched back out of the stash and merged in")
    check(Graft.exists(srcOrg.appending(path: "local_mine.json")),
          "and reach the profile it borrows from, which the link never let them do")
    check(Graft.exists(stash.appending(path: "local_mine.json")),
          "while the stash goes on naming them, so going back is still exact")

    // Sent back to its own chats, it stops being mirrored — the pair lives in
    // a file every launcher reads, so left there it would go on being squared
    // up by whichever profile opened next.
    check(!Graft.loadMirrorState().pairs.isEmpty, "while grafted, the pair is remembered")
    Graft.apply(GraftConfig(profileDir: old.path, sourceDir: nil))
    check(Graft.loadMirrorState().pairs.isEmpty,
          "going back to its own chats is the end of the mirroring, not a pair left running")
    try! Data("{\"isArchived\":true}".utf8).write(to: srcOrg.appending(path: "local_kept.json"))
    Graft.mirrorKnownPairs()
    check((try? String(contentsOf: srcOrg.appending(path: "local_kept.json"), encoding: .utf8))
            == "{\"isArchived\":true}",
          "and nothing reaches across the two afterwards")

    // A profile somebody deleted must not be built back up by a pass whose
    // only job is keeping two sidebars in step.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let doomed = makeProfile("Claude-Doomed", account: "DACC", org: "DORG")
    let doomedOrg = doomed.appending(path: "claude-code-sessions")
        .appending(path: "DACC").appending(path: "DORG")
    Graft.mirrorChatFolders(doomedOrg, srcOrg)
    check(!Graft.loadMirrorState().pairs.isEmpty, "a pair mirrors while both profiles are there")
    try! fm.removeItem(at: doomed)
    check(Graft.mirrorChatFolders(doomedOrg, srcOrg) == 0,
          "a pass over a profile that has been deleted carries nothing")
    check(!Graft.exists(doomed),
          "and does not put the deleted profile back to have somewhere to write")
}

section("Going back to its own chats")
do {
    // A mirrored folder is a real one full of copies, so unlike a link it
    // cannot simply be dropped. What the profile owned before the graft, what
    // it did during it, and what it was only ever borrowing all have to end up
    // somewhere, and each of the three somewhere different.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Lender", account: "LEND", org: "LENDORG", chats: ["theirs"])
    let keeper = makeProfile("Claude-Keeper", account: "KEEP", org: "KEEPORG", chats: ["ours"])
    let lentOrg = lender.appending(path: "claude-code-sessions")
        .appending(path: "LEND").appending(path: "LENDORG")
    let keptOrg = keeper.appending(path: "claude-code-sessions")
        .appending(path: "KEEP").appending(path: "KEEPORG")

    Graft.apply(GraftConfig(profileDir: keeper.path, sourceDir: lender.path))
    check(chatsVisible(to: keeper) == ["local_ours.json", "local_theirs.json"],
          "sharing a history shows both sets of chats rather than only the borrowed one")
    check(chatsVisible(to: lender) == ["local_ours.json", "local_theirs.json"],
          "and the profile lent from is left holding both of them as well")

    // The stash still has to hold what the profile brought, even though the
    // same records are now in the shared set: it is the only thing that says
    // which of the merged records were this profile's, and going back has to
    // be exact rather than a guess at which record belonged to whom.
    let stash = keptOrg.deletingLastPathComponent().appending(path: ".KEEPORG\(Graft.stashSuffix)")
    check(Graft.exists(stash.appending(path: "local_ours.json")),
          "what the profile brought to the merge is written down as well as shared")

    // Now it behaves like a profile: a chat started, one archived, and one of
    // its own archived too — which the stash holds an older copy of.
    try? Data("{\"title\":\"during\"}".utf8).write(to: keptOrg.appending(path: "local_during.json"))
    try? Data("{\"isArchived\":true}".utf8).write(to: keptOrg.appending(path: "local_theirs.json"))
    try? Data("{\"isArchived\":true}".utf8).write(to: keptOrg.appending(path: "local_ours.json"))

    Graft.apply(GraftConfig(profileDir: keeper.path, sourceDir: nil))
    check(chatsVisible(to: keeper) == ["local_ours.json"],
          "going back to its own chats gives back exactly what it started with")
    check((try? String(contentsOf: keptOrg.appending(path: "local_ours.json"), encoding: .utf8))
            == "{\"isArchived\":true}",
          "and gives it back as it was left, rather than as the stash remembers it")
    check(!Graft.exists(stash),
          "with nothing left in it, the stash goes rather than arming the next graft")
    check(Graft.exists(lentOrg.appending(path: "local_during.json")),
          "a chat started while mirroring is handed over before the copies are taken out")
    check((try? String(contentsOf: lentOrg.appending(path: "local_theirs.json"), encoding: .utf8))
            == "{\"isArchived\":true}",
          "and so is an archive it made, which is the whole reason for copying")
    check(Graft.loadMirrorState().pairs.isEmpty,
          "the pair is dropped, so nothing squares the two up afterwards")
    check(Graft.exists(lentOrg.appending(path: "local_ours.json")),
          "what was merged in stays with the profile it was merged into, which is the price of sharing")

    // Twice over is a thing a launcher does on every run.
    Graft.apply(GraftConfig(profileDir: keeper.path, sourceDir: nil))
    check(chatsVisible(to: keeper) == ["local_ours.json"],
          "and a second pass over an ungrafted profile changes nothing")
}

do {
    // Opening the profile that lends. `apply` calls `ungraft` on anything with
    // no source of its own, so this runs every time that shortcut is pressed —
    // and undoing a graft used to mean every pair with a half under the
    // profile, which is every pair somebody else borrows from it. The lender
    // read its own folder as the borrowed one; a lender keeps no stash, so
    // nothing was held back; and a merge leaves both sides holding the same
    // bytes, so the test for what to take out matched all of it. One press,
    // the whole shared history gone from the sidebar being built.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Lends", account: "LENDS", org: "LENDSORG", chats: ["theirs"])
    let borrower = makeProfile("Claude-Borrows", account: "BORROWS", org: "BORROWSORG", chats: ["ours"])
    let both = ["local_ours.json", "local_theirs.json"]

    Graft.apply(GraftConfig(profileDir: borrower.path, sourceDir: lender.path))
    check(chatsVisible(to: lender) == both,
          "sharing a history leaves both sets of chats in the profile lent from")

    Graft.apply(GraftConfig(profileDir: lender.path, sourceDir: nil))
    check(chatsVisible(to: lender) == both,
          "and opening that profile leaves them there rather than stripping the merge back out")
    check(chatsVisible(to: borrower) == both,
          "with the profile that borrowed them untouched as well")
    check(!Graft.loadMirrorState().pairs.isEmpty,
          "the pair belongs to the profile doing the borrowing, so the lender does not forget it")

    // Which is what the borrower's next launch turns on. A pair that has been
    // forgotten reads as a first pass, and a first pass stashes.
    let stash = borrower.appending(path: "claude-code-sessions")
        .appending(path: "BORROWS").appending(path: ".BORROWSORG\(Graft.stashSuffix)")
    Graft.apply(GraftConfig(profileDir: borrower.path, sourceDir: lender.path))
    check(!Graft.exists(stash.appending(path: "local_theirs.json")),
          "so the launch after is not a first pass and the stash goes on naming what was brought")
    check(chatsVisible(to: borrower) == both, "and both histories are still where they were")

    // The lender going back to its own chats is not a thing it can do: it never
    // borrowed. Going back is the borrower's, and it still works.
    Graft.apply(GraftConfig(profileDir: borrower.path, sourceDir: nil))
    check(chatsVisible(to: borrower) == ["local_ours.json"],
          "the profile that did borrow still gets back exactly what it brought")
}

do {
    // A pair dropped while the merge it set up is still sitting in the folder —
    // a source deleted, an organization moved, an older Graft ungrafting the
    // lender. The launch after looks like a first pass, and a first pass
    // stashes: `stash` folds a stash it finds back into the live folder before
    // moving the lot aside, so the borrowed records would go in beside the
    // profile's own and nothing would be left saying which were whose. That is
    // a stash growing from 155 to 159 a launch at a time, and the count is all
    // anybody would have seen.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let src = makeProfile("Claude-Refold-Src", account: "RFSRC", org: "RFORG", chats: ["theirs"])
    let own = makeProfile("Claude-Refold", account: "RFOWN", org: "RFOWNORG", chats: ["ours"])
    let config = GraftConfig(profileDir: own.path, sourceDir: src.path)
    let stash = own.appending(path: "claude-code-sessions")
        .appending(path: "RFOWN").appending(path: ".RFOWNORG\(Graft.stashSuffix)")

    Graft.apply(config)
    check(Graft.exists(stash.appending(path: "local_ours.json"))
          && !Graft.exists(stash.appending(path: "local_theirs.json")),
          "a first pass writes down what the profile brought to the merge and nothing else")

    try? fm.removeItem(at: Graft.mirrorStateFile)
    Graft.apply(config)
    check(!Graft.exists(stash.appending(path: "local_theirs.json")),
          "and a second first pass does not fold the borrowed chats in beside them")
    check(Graft.exists(stash.appending(path: "local_ours.json")),
          "while what the profile did bring is still named there")
    check(chatsVisible(to: own) == ["local_ours.json", "local_theirs.json"],
          "with both histories back in the folder the person actually reads")

    // Which is the whole reason the stash is kept: hand the borrowed ones over,
    // keep the ones it came with.
    Graft.apply(GraftConfig(profileDir: own.path, sourceDir: nil))
    check(chatsVisible(to: own) == ["local_ours.json"],
          "so going back is still exact rather than a guess at which record belonged to whom")
}

/// The records in one organization folder, by name.
func records(in folder: URL) -> [String] {
    ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? [])
        .filter { $0.hasPrefix("local_") }
        .sorted()
}

/// Make one organization the one a profile is working in, the way a new chat
/// there does: the newest folder under the account, in both stores.
func workIn(_ org: String, of profile: URL, account: String) {
    for store in Graft.chatStores {
        let accountDir = profile.appending(path: store).appending(path: account)
        for name in (try? fm.contentsOfDirectory(atPath: accountDir.path)) ?? [] where !name.hasPrefix(".") {
            try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(name == org ? 0 : -600)],
                                  ofItemAtPath: accountDir.appending(path: name).path)
        }
    }
}

do {
    // The lender's account belongs to two organizations, and the person starts
    // working in the other one. The borrower's folder stays where it is while
    // what it borrows from moves, and reading that as a first pass stashed the
    // first organization's chats as the borrower's own and copied them into
    // the second — and back again the other way, until both held the union.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Two-Orgs", account: "TWOORGS", org: "ORG-ONE",
                             chats: ["one-a", "one-b"])
    _ = makeProfile("Claude-Two-Orgs", account: "TWOORGS", org: "ORG-TWO", chats: ["two-a"])
    let borrower = makeProfile("Claude-Two-Orgs-B", account: "TOBORROW", org: "TOBORG", chats: ["b-own"])
    let config = GraftConfig(profileDir: borrower.path, sourceDir: lender.path)
    let account = lender.appending(path: "claude-code-sessions/TWOORGS")
    let one = account.appending(path: "ORG-ONE"), two = account.appending(path: "ORG-TWO")
    let mine = borrower.appending(path: "claude-code-sessions/TOBORROW/TOBORG")
    let stash = mine.deletingLastPathComponent().appending(path: ".TOBORG\(Graft.stashSuffix)")

    workIn("ORG-ONE", of: lender, account: "TWOORGS")
    Graft.apply(config)
    check(records(in: mine) == ["local_b-own.json", "local_one-a.json", "local_one-b.json"],
          "a borrower starts out with the organization its lender is working in")

    try! "{}".write(to: two.appending(path: "local_two-b.json"), atomically: true, encoding: .utf8)
    workIn("ORG-TWO", of: lender, account: "TWOORGS")
    Graft.apply(config)
    check(records(in: two) == ["local_b-own.json", "local_two-a.json", "local_two-b.json"],
          "the organization the lender moved to holds only its own chats and the borrower's")
    check(records(in: mine) == ["local_b-own.json", "local_two-a.json", "local_two-b.json"],
          "and the borrower follows it there, leaving the first organization's chats behind")
    check(records(in: stash) == ["local_b-own.json"],
          "while its stash goes on naming what it brought and none of what it borrowed")

    try! "{}".write(to: one.appending(path: "local_one-c.json"), atomically: true, encoding: .utf8)
    workIn("ORG-ONE", of: lender, account: "TWOORGS")
    Graft.apply(config)
    check(records(in: one) == ["local_b-own.json", "local_one-a.json", "local_one-b.json", "local_one-c.json"],
          "going back to the first organization brings none of the second's chats with it")
    check(records(in: two) == ["local_b-own.json", "local_two-a.json", "local_two-b.json"],
          "and leaves the second as it was")
    check(records(in: stash) == ["local_b-own.json"], "with the stash still naming only the borrower's own")

    Graft.apply(GraftConfig(profileDir: borrower.path, sourceDir: nil))
    check(chatsVisible(to: borrower) == ["local_b-own.json"],
          "so going back to its own chats keeps none of the lender's, whichever organization they came from")
}

do {
    // The lender's profile signs into a second account, which starts a folder
    // of its own. The first account's chats were copied into it, beside its own
    // and the borrower's.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Signs-In", account: "FIRSTACC", org: "FIRSTORG", chats: ["first"])
    let borrower = makeProfile("Claude-Signs-In-B", account: "SIBORROW", org: "SIBORG", chats: ["b-own"])
    let config = GraftConfig(profileDir: borrower.path, sourceDir: lender.path)
    let first = lender.appending(path: "claude-code-sessions/FIRSTACC/FIRSTORG")
    let second = lender.appending(path: "claude-code-sessions/SECONDACC/SECONDORG")
    let mine = borrower.appending(path: "claude-code-sessions/SIBORROW/SIBORG")
    let stash = mine.deletingLastPathComponent().appending(path: ".SIBORG\(Graft.stashSuffix)")

    Graft.apply(config)
    try! "{}".write(to: mine.appending(path: "local_during.json"), atomically: true, encoding: .utf8)

    _ = makeProfile("Claude-Signs-In", account: "SECONDACC", org: "SECONDORG", chats: ["second"])
    Graft.apply(config)
    check(records(in: second) == ["local_b-own.json", "local_second.json"],
          "a lender signed into a second account holds only that account's chats and the borrower's")
    check(records(in: mine) == ["local_b-own.json", "local_second.json"],
          "and the borrower now reads that account's chats instead of the first one's")
    check(records(in: stash) == ["local_b-own.json"],
          "without its stash taking the first account's chats for its own")
    check(records(in: first) == ["local_b-own.json", "local_during.json", "local_first.json"],
          "a chat started while it borrowed the first account is handed back to it, the way going back would")
}

do {
    // The same, starting from two profiles on one account: the pair moves from
    // the branch that stashes the whole store to the one that stashes an
    // organization, and a second stash appeared beside the first, holding the
    // lender's chats.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Turns", account: "TURNACC", org: "TURNORG", chats: ["first"])
    let borrower = makeProfile("Claude-Turns-B", account: "TURNACC", org: "TURNORG", chats: ["b-own"])
    let config = GraftConfig(profileDir: borrower.path, sourceDir: lender.path)
    let second = lender.appending(path: "claude-code-sessions/TURN2ACC/TURN2ORG")
    let mine = borrower.appending(path: "claude-code-sessions/TURNACC/TURNORG")
    let storeStash = borrower.appending(path: ".claude-code-sessions\(Graft.stashSuffix)/TURNACC/TURNORG")

    Graft.apply(config)
    check(records(in: storeStash) == ["local_b-own.json"],
          "two profiles on one account put the borrower's store away whole")

    _ = makeProfile("Claude-Turns", account: "TURN2ACC", org: "TURN2ORG", chats: ["second"])
    Graft.apply(config)
    check(records(in: second) == ["local_b-own.json", "local_second.json"],
          "a lender moving to another account takes none of the first account's chats with it")
    check(records(in: mine) == ["local_b-own.json", "local_second.json"],
          "and the borrower reads the new account's chats and its own")
    check(!Graft.exists(Graft.stashURL(for: mine)),
          "with no second stash put down beside the store's")
    check(records(in: storeStash) == ["local_b-own.json"],
          "and the store's stash still naming only what the borrower brought")

    Graft.apply(GraftConfig(profileDir: borrower.path, sourceDir: nil))
    check(chatsVisible(to: borrower) == ["local_b-own.json"],
          "so going back still gives it exactly its own chats")
}

do {
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Joins", account: "FIRST", org: "OLD", chats: ["first"])
    let borrower = makeProfile("Claude-Joins-B", account: "NEXT", org: "HOME", chats: ["own"])
    Graft.graft(from: lender, into: borrower)
    let mine = borrower.appending(path: "claude-code-sessions/NEXT/HOME")
    try! Data("{}".utf8).write(to: mine.appending(path: "local_during.json"))

    _ = makeProfile("Claude-Joins", account: "NEXT", org: "HOME", chats: ["second"])
    _ = makeProfile("Claude-Joins", account: "NEXT", org: "EXTRA", chats: ["shared"])
    _ = makeProfile("Claude-Joins-B", account: "NEXT", org: "EXTRA", chats: ["private"])
    Graft.graft(from: lender, into: borrower)
    check(records(in: lender.appending(path: "claude-code-sessions/FIRST/OLD"))
          == ["local_during.json", "local_first.json", "local_own.json"],
          "when a lender joins the borrower's account, a chat started earlier stays with the old account")
    check(records(in: lender.appending(path: "claude-code-sessions/NEXT/HOME"))
          == ["local_own.json", "local_second.json"],
          "the old account's history never crosses into the new one")
    check(records(in: mine) == ["local_own.json", "local_second.json"],
          "the borrower now sees the new account's chats and its own")
    Graft.ungraft(borrower)
    check(chatsVisible(to: borrower) == ["local_own.json", "local_private.json"],
          "going back keeps the borrower's own chats from both the existing and newly shared organizations")
}

do {
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Joins-Late", account: "FIRST", org: "OLD", chats: ["first"])
    let borrower = makeProfile("Claude-Joins-Late-B", account: "NEXT", org: "HOME", chats: ["own"])
    defer { for file in [lender, borrower, Graft.mirrorStateFile] { try? fm.removeItem(at: file) } }
    let mine = borrower.appending(path: "claude-code-sessions/NEXT/HOME")
    let first = lender.appending(path: "claude-code-sessions/FIRST/OLD")
    let second = lender.appending(path: "claude-code-sessions/NEXT/HOME")
    Graft.graft(from: lender, into: borrower)
    try! Data("{}".utf8).write(to: mine.appending(path: "local_during.json"))
    _ = makeProfile("Claude-Joins-Late", account: "NEXT", org: "EXTRA", chats: ["shared"])
    Graft.graft(from: lender, into: borrower)
    Graft.mirrorKnownPairs()
    check(records(in: first) == ["local_during.json", "local_first.json", "local_own.json"]
          && records(in: mine) == ["local_own.json"],
          "the previous lender gets its chats back even when the new account has only another organization")

    try! Data("{}".utf8).write(to: mine.appending(path: "local_private.json"))
    _ = makeProfile("Claude-Joins-Late", account: "NEXT", org: "HOME", chats: ["second"])
    Graft.graft(from: lender, into: borrower)
    Graft.mirrorKnownPairs()
    check(records(in: second) == ["local_own.json", "local_private.json", "local_second.json"]
          && records(in: mine) == records(in: second),
          "an organization that appears later receives only what the borrower brought")
    Graft.ungraft(borrower)
    check(chatsVisible(to: borrower) == ["local_own.json", "local_private.json"] && !Graft.exists(Graft.stashURL(for: mine)),
          "going back keeps chats the borrower wrote while the organization was unpaired")
}

do {
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Interrupted", account: "FIRST", org: "OLD", chats: ["first"])
    let borrower = makeProfile("Claude-Interrupted-B", account: "NEXT", org: "HOME", chats: ["own", "deleted"])
    defer { for file in [lender, borrower, Graft.mirrorStateFile] { try? fm.removeItem(at: file) } }
    let mine = borrower.appending(path: "claude-code-sessions/NEXT/HOME")
    let first = lender.appending(path: "claude-code-sessions/FIRST/OLD")
    let second = lender.appending(path: "claude-code-sessions/NEXT/HOME")
    Graft.graft(from: lender, into: borrower)
    try! fm.removeItem(at: mine.appending(path: "local_deleted.json"))
    Graft.mirrorKnownPairs()

    // The process stopped after taking one borrowed copy out, before completing the handover.
    let key = Graft.pairKey(mine, first)
    var interrupted = Graft.loadMirrorState()
    interrupted.pairs[key] = nil
    interrupted.retiring = [key]
    check(Graft.saveMirrorState(interrupted), "the interrupted handover is recorded on disk")
    try! fm.removeItem(at: mine.appending(path: "local_first.json"))
    Graft.mirrorKnownPairs()
    check(records(in: first) == ["local_first.json", "local_own.json"] && records(in: mine) == records(in: first),
          "a sync after interrupted cleanup recovers the copy without deleting the lender's chat")

    _ = makeProfile("Claude-Interrupted", account: "NEXT", org: "EXTRA", chats: ["shared"])
    Graft.graft(from: lender, into: borrower)
    _ = makeProfile("Claude-Interrupted", account: "NEXT", org: "HOME", chats: ["second"])
    Graft.graft(from: lender, into: borrower)
    Graft.mirrorKnownPairs()
    check(records(in: second) == ["local_own.json", "local_second.json"] && records(in: mine) == records(in: second),
          "returning to a previously shared organization does not seed a deleted conversation from its stash")
}

if geteuid() != 0 {
    func withRestrictedAccess(_ target: URL, mode: Int, _ work: () -> Void) {
        let original = try! fm.attributesOfItem(atPath: target.path)[.posixPermissions]!
        try! fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
        defer { try! fm.setAttributes([.posixPermissions: original], ofItemAtPath: target.path) }
        work()
    }
    for account in ["NEXT", "OTHER"] {
        try? fm.removeItem(at: Graft.mirrorStateFile)
        let lender = makeProfile("Claude-Delayed", account: "FIRST", org: "OLD", chats: ["first"])
        let borrower = makeProfile("Claude-Delayed-B", account: "NEXT", org: "HOME", chats: ["own"])
        defer { for file in [lender, borrower, Graft.mirrorStateFile] { try? fm.removeItem(at: file) } }
        let mine = borrower.appending(path: "claude-code-sessions/NEXT/HOME")
        let first = lender.appending(path: "claude-code-sessions/FIRST/OLD")
        let second = lender.appending(path: "claude-code-sessions/\(account)/HOME")
        let shared = ["local_first.json", "local_own.json"]
        let switched = ["local_own.json", "local_second.json"]
        let oldKey = Graft.pairKey(mine, first)
        let stateFolder = Graft.mirrorStateFile.deletingLastPathComponent()
        withRestrictedAccess(stateFolder, mode: 0o500) { Graft.graft(from: lender, into: borrower) }
        check(Graft.loadMirrorState().pairs[oldKey] == nil
              && records(in: mine) == ["local_own.json"] && records(in: first) == ["local_first.json"],
              "a failed registration leaves no untracked copies to carry into \(account)")
        Graft.graft(from: lender, into: borrower)
        _ = makeProfile("Claude-Delayed", account: account, org: "HOME", chats: ["second"])
        let newKey = Graft.pairKey(mine, second)
        for (target, mode) in [(stateFolder, 0o500), (first.appending(path: "local_first.json"), 0o000),
                               (mine, 0o500)] {
            withRestrictedAccess(target, mode: mode) { Graft.graft(from: lender, into: borrower) }
            Graft.mirrorKnownPairs()
            let pairs = Graft.loadMirrorState().pairs
            check(pairs[oldKey] != nil && pairs[newKey] == nil && records(in: mine) == shared
                  && records(in: first) == shared && records(in: second) == ["local_second.json"],
                  "a blocked \(target.lastPathComponent) leaves the old pairing safe through the next sync before switching to \(account)")
        }
        Graft.graft(from: lender, into: borrower)
        Graft.mirrorKnownPairs()
        check(records(in: first) == shared && records(in: mine) == switched && records(in: second) == switched,
              "the switch to \(account) succeeds once all records and the pairing file are available")
        withRestrictedAccess(stateFolder, mode: 0o500) { Graft.ungraft(borrower) }
        Graft.mirrorKnownPairs()
        check(records(in: second) == switched && records(in: mine) == switched
              && Graft.loadMirrorState().pairs[newKey] != nil,
              "a failed save while leaving \(account) cannot turn a borrowed copy into a deletion")
        Graft.ungraft(borrower)
        check(records(in: mine) == ["local_own.json"] && records(in: second) == switched,
              "returning to the borrower's own chats can be retried after leaving \(account) was blocked")
    }
}

do {
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Lost-Org", account: "FIRST", org: "OLD", chats: ["first"])
    let borrower = makeProfile("Claude-Lost-Org-B", account: "NEXT", org: "HOME", chats: ["own"])
    defer { for file in [lender, borrower, Graft.mirrorStateFile] { try? fm.removeItem(at: file) } }
    let first = lender.appending(path: "claude-code-sessions/FIRST/OLD")
    let second = lender.appending(path: "claude-code-sessions/NEXT/HOME")
    Graft.graft(from: lender, into: borrower)
    try! fm.removeItem(at: first)
    _ = makeProfile("Claude-Lost-Org", account: "NEXT", org: "HOME", chats: ["second"])
    Graft.graft(from: lender, into: borrower)
    Graft.mirrorKnownPairs()
    check(!Graft.exists(first) && records(in: second) == ["local_second.json"],
          "a missing lender's last copy is neither exported to a new account nor used to rebuild the old folder")
    Graft.ungraft(borrower)
    check(chatsVisible(to: borrower) == ["local_first.json", "local_own.json"],
          "going back keeps the only remaining copy of the missing lender's chat")
}

do {
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Pair-Source", account: "TEAM", org: "HOME", chats: ["first"])
    let borrower = makeProfile("Claude-Pair-Borrower", account: "TEAM", org: "HOME", chats: ["own"])
    let stranger = makeProfile("Claude-Pair-Other", account: "TEAM", org: "HOME", chats: ["private"])
    let empty = root.appending(path: "empty-account")
    try! fm.createDirectory(at: empty, withIntermediateDirectories: true)
    defer {
        for file in [lender, borrower, stranger, empty, Graft.mirrorStateFile] { try? fm.removeItem(at: file) }
    }
    let store = "claude-code-sessions"
    let mine = borrower.appending(path: "\(store)/TEAM/HOME")
    let theirs = lender.appending(path: "\(store)/TEAM/HOME")
    let other = stranger.appending(path: "\(store)/TEAM/HOME")
    Graft.graft(from: lender, into: borrower)
    let key = Graft.pairKey(mine, theirs)
    let keys = Set(Graft.loadMirrorState().pairs.keys)
    let shared = ["local_first.json", "local_own.json"]
    check(keys.contains(key) && records(in: mine) == shared, "the borrowing folder starts with a real pair")
    for (folder, target) in [(mine, other),
                             (theirs.deletingLastPathComponent(), other.deletingLastPathComponent()),
                             (borrower.appending(path: store), stranger.appending(path: store)),
                             (mine.deletingLastPathComponent(), empty)] {
        let held = root.appending(path: "original-pair-folder")
        try! fm.moveItem(at: folder, to: held)
        try! fm.createSymbolicLink(at: folder, withDestinationURL: target)
        Graft.mirrorKnownPairs()
        Graft.graft(from: lender, into: borrower)
        check(Graft.pairFolders(key) == nil && Graft.isSymlink(folder)
                && Set(Graft.loadMirrorState().pairs.keys) == keys && records(in: other) == ["local_private.json"]
                && !Graft.exists(empty.appending(path: "HOME")),
              "a link at \(folder.lastPathComponent) cannot redirect a sweep or a repeat graft")
        try! fm.removeItem(at: folder)
        try! fm.moveItem(at: held, to: folder)
        check(records(in: mine) == shared && records(in: theirs) == shared,
              "neither half imported the other profile's records")
    }
    try! Data("{}".utf8).write(to: theirs.appending(path: "local_after.json"))
    Graft.mirrorKnownPairs()
    check(records(in: mine).contains("local_after.json"), "the original pair resumes once its paths are restored")
}

for (wholeStore, account) in [(true, "TEAM"), (false, "TEAM"), (false, "OTHER")] {
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let source = makeProfile("Claude-Chain", account: "TEAM", org: "HOME", chats: ["shared"])
    let lender = makeProfile("Claude-Chain-One", account: "TEAM", org: "HOME", chats: ["one"])
    let borrower = makeProfile("Claude-Chain-Two", account: account, org: "HOME", chats: ["two"])
    defer { for file in [source, lender, borrower, Graft.mirrorStateFile] { try? fm.removeItem(at: file) } }
    Graft.graft(from: source, into: lender)
    let original = source.appending(path: "claude-code-sessions/TEAM/HOME")
    let theirs = lender.appending(path: "claude-code-sessions/TEAM/HOME")
    let mine = borrower.appending(path: "claude-code-sessions/\(account)/HOME")
    let key = Graft.pairKey(theirs, original)
    let link = wholeStore ? borrower.appending(path: "claude-code-sessions") : mine
    linkTheOldWay(link, to: wholeStore ? lender.appending(path: "claude-code-sessions") : theirs)

    Graft.graft(from: lender, into: borrower)
    check(!Graft.isSymlink(link) && records(in: mine) == ["local_one.json", "local_shared.json", "local_two.json"],
          "converting a legacy \(link.lastPathComponent) link on \(account) includes the borrower's stashed chats")
    Graft.ungraft(borrower)
    Graft.mirrorKnownPairs()
    check(Graft.loadMirrorState().pairs[key] != nil && records(in: theirs).contains("local_shared.json")
          && records(in: mine) == ["local_two.json"],
          "converting and undoing the \(account) link leaves the lender's own pairing intact")
}

do {
    // The pass that must never happen: `apply` runs on every launch, so a
    // second one that put the borrowed chats away as though they were the
    // profile's own would empty the sidebar and fetch it all again, for ever.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let src = makeProfile("Claude-Twice-Src", account: "TSRC", org: "TORG", chats: ["one"])
    let twice = makeProfile("Claude-Twice", account: "TOWN", org: "TOWNORG", chats: ["own"])
    let config = GraftConfig(profileDir: twice.path, sourceDir: src.path)
    let ownOrg = twice.appending(path: "claude-code-sessions")
        .appending(path: "TOWN").appending(path: "TOWNORG")
    let stash = ownOrg.deletingLastPathComponent().appending(path: ".TOWNORG\(Graft.stashSuffix)")

    Graft.apply(config)
    Graft.apply(config)
    Graft.apply(config)
    check(chatsVisible(to: twice) == ["local_one.json", "local_own.json"],
          "launching a mirrored shortcut again leaves the merged set where it is")
    check(Graft.exists(stash.appending(path: "local_own.json")),
          "the record of what the profile brought stays put rather than being folded back in")
    check(!Graft.exists(stash.appending(path: "local_one.json")),
          "nothing borrowed is stashed away by the pass after the first")

    // The other half of that rule, and the one the stash arms: seeding the
    // profile's own chats into the shared set runs on the first pass alone.
    // Running it on every launch would fetch back every merged chat the person
    // had since deleted, which is the same endless loop pointed the other way.
    try? fm.removeItem(at: ownOrg.appending(path: "local_own.json"))
    try? fm.removeItem(at: src.appending(path: "claude-code-sessions")
        .appending(path: "TSRC").appending(path: "TORG")
        .appending(path: "local_own.json"))
    Graft.apply(config)
    check(chatsVisible(to: twice) == ["local_one.json"],
          "a merged chat deleted afterwards is not fetched back out of the stash")
}

do {
    // A source somebody deleted, or a folder that could not be read. Nothing
    // was handed over, so nothing may be taken away.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let gone = makeProfile("Claude-Gone", account: "GONE", org: "GONEORG", chats: ["borrowed"])
    let orphan = makeProfile("Claude-Orphan", account: "ORPH", org: "ORPHORG")
    Graft.apply(GraftConfig(profileDir: orphan.path, sourceDir: gone.path))
    check(chatsVisible(to: orphan) == ["local_borrowed.json"], "the profile has its copy")

    try? fm.removeItem(at: gone)
    Graft.apply(GraftConfig(profileDir: orphan.path, sourceDir: nil))
    check(chatsVisible(to: orphan) == ["local_borrowed.json"],
          "with the source gone there is nowhere to hand the copies back, so they stay")
    check(Graft.loadMirrorState().pairs.isEmpty,
          "the pair still goes, since there is nothing left to keep in step")
}

do {
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let lender = makeProfile("Claude-Gone-Org", account: "GONE", org: "ORG", chats: ["borrowed"])
    let borrower = makeProfile("Claude-Gone-Org-B", account: "MINE", org: "ORG")
    Graft.graft(from: lender, into: borrower)
    let folder = lender.appending(path: "claude-code-sessions/GONE/ORG")
    try! fm.removeItem(at: folder)
    Graft.ungraft(borrower)
    check(!Graft.exists(folder) && chatsVisible(to: borrower) == ["local_borrowed.json"],
          "a handover keeps the remaining copy when just the lender's organization folder is gone")
}

do {
    let lender = makeProfile("Claude-Backup-Src", account: "SOURCE", org: "ORG", chats: ["shared"])
    let borrower = makeProfile("Claude-Backup", account: "OWN", org: "ORG", chats: ["mine"])
    let folder = borrower.appending(path: "claude-code-sessions/OWN/ORG")
    let linked = folder.deletingLastPathComponent().appending(path: ".LINK.graft-own")
    defer { for profile in [borrower, lender] { try? fm.removeItem(at: profile) } }
    Graft.graft(from: lender, into: borrower)
    try! fm.removeItem(at: folder)
    try! fm.createSymbolicLink(at: linked, withDestinationURL: lender)
    Graft.ungraft(borrower)
    check(records(in: folder) == ["local_mine.json"] && !Graft.exists(Graft.stashURL(for: folder)),
          "going back restores a stashed organization even if its live folder disappeared")
    check(Graft.isSymlink(linked), "a link with a stash name is never restored as an organization")
}

do {
    // Going back to its own chats is the only way off, so it has to carry
    // everything: a record the profile wrote while it was borrowing belongs to
    // the profile it borrowed from, and a copy taken away before that handover
    // is a chat in nobody's sidebar.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let host = makeProfile("Claude-Back-Src", account: "BSRC", org: "BORG", chats: ["shared"])
    let guest = makeProfile("Claude-Back", account: "BOWN", org: "BOWNORG", chats: ["private"])
    let guestOrg = guest.appending(path: "claude-code-sessions")
        .appending(path: "BOWN").appending(path: "BOWNORG")
    let hostOrg = host.appending(path: "claude-code-sessions")
        .appending(path: "BSRC").appending(path: "BORG")

    Graft.apply(GraftConfig(profileDir: guest.path, sourceDir: host.path))
    try? Data("{\"title\":\"late\"}".utf8).write(to: guestOrg.appending(path: "local_late.json"))

    Graft.apply(GraftConfig(profileDir: guest.path, sourceDir: nil))
    check(Graft.exists(hostOrg.appending(path: "local_late.json")),
          "going back hands over what the profile wrote while it was borrowing")
    check(Graft.loadMirrorState().pairs.isEmpty, "with the pair dropped on the way past")
    check(!Graft.isSymlink(guestOrg) && Graft.isDirectory(guestOrg),
          "and nothing anywhere puts a link back, since there is no link left to put")
    check(chatsVisible(to: guest) == ["local_private.json"],
          "so its own chats are what it comes back to")
}

do {
    // Both profiles on one account. A link takes the whole store rather than
    // one organization inside it, so that is what a mirror has to stand in
    // for — and the folder it writes into is one nothing had made yet, which
    // is a same-account graft that mirrored not a single file.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let first = makeProfile("Claude-Same-A", account: "SAME", org: "SAMEORG", chats: ["shared"])
    let second = makeProfile("Claude-Same-B", account: "SAME", org: "SAMEORG", chats: ["alone"])
    let secondOrg = second.appending(path: "claude-code-sessions")
        .appending(path: "SAME").appending(path: "SAMEORG")
    let firstOrg = first.appending(path: "claude-code-sessions")
        .appending(path: "SAME").appending(path: "SAMEORG")

    Graft.apply(GraftConfig(profileDir: second.path, sourceDir: first.path))
    check(chatsVisible(to: second) == ["local_alone.json", "local_shared.json"],
          "two profiles on one account merge the whole store, organization by organization")
    check(chatsVisible(to: first) == ["local_alone.json", "local_shared.json"],
          "and what the borrowing profile had is written down and shared rather than only put away")

    try? Data("{\"isArchived\":true}".utf8).write(to: secondOrg.appending(path: "local_shared.json"))
    Graft.mirrorKnownPairs()
    check((try? String(contentsOf: firstOrg.appending(path: "local_shared.json"), encoding: .utf8))
            == "{\"isArchived\":true}",
          "an archive made on one side reaches the other")

    Graft.apply(GraftConfig(profileDir: second.path, sourceDir: nil))
    check(chatsVisible(to: second) == ["local_alone.json"],
          "and going back to its own chats brings a whole store out of the stash")
}

do {
    // The other side holding the name is not the other side holding the chat.
    // A source that cannot be written to — read-only, or simply full — takes
    // none of the last pass, and a copy dropped because a stale version of it
    // happened to sit over there is a chat lost for a reason nobody could see.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let readonly = makeProfile("Claude-RO-Src", account: "ROSRC", org: "ROORG", chats: ["one", "two"])
    let writer = makeProfile("Claude-RO", account: "ROOWN", org: "ROOWNORG")
    let theirs = readonly.appending(path: "claude-code-sessions")
        .appending(path: "ROSRC").appending(path: "ROORG")
    let mine = writer.appending(path: "claude-code-sessions")
        .appending(path: "ROOWN").appending(path: "ROOWNORG")
    Graft.apply(GraftConfig(profileDir: writer.path, sourceDir: readonly.path))

    // Archived here, and the handover cannot land.
    try? Data("{\"isArchived\":true}".utf8).write(to: mine.appending(path: "local_one.json"))
    for store in Graft.chatStores {
        let dir = readonly.appending(path: store).appending(path: "ROSRC").appending(path: "ROORG")
        try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    }
    Graft.apply(GraftConfig(profileDir: writer.path, sourceDir: nil))
    check((try? String(contentsOf: mine.appending(path: "local_one.json"), encoding: .utf8))
            == "{\"isArchived\":true}",
          "a record the other side could not be given stays where the profile wrote it")
    check((try? String(contentsOf: theirs.appending(path: "local_one.json"), encoding: .utf8)) == "{}",
          "and the stale copy over there is left as it was rather than counted as a handover")
    check(!Graft.exists(mine.appending(path: "local_two.json")),
          "while a record the other side really does hold, byte for byte, is taken out")
    for store in Graft.chatStores {
        let dir = readonly.appending(path: store).appending(path: "ROSRC").appending(path: "ROORG")
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    }
}

do {
    // Two shortcuts on one account, grafted by a released version, which links
    // the whole store rather than one organization inside it. Converting has
    // to stand in for that link and going back has to undo it, and the store
    // is a level above everything the ungraft walk was looking at.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let elder = makeProfile("Claude-One-A", account: "ONE", org: "ONEORG", chats: ["shared"])
    let junior = makeProfile("Claude-One-B", account: "ONE", org: "ONEORG", chats: ["alone"])
    let store = junior.appending(path: "claude-code-sessions")
    let stash = junior.appending(path: ".claude-code-sessions\(Graft.stashSuffix)")

    linkTheOldWay(store, to: elder.appending(path: "claude-code-sessions"))
    check(Graft.isSymlink(store) && Graft.exists(stash),
          "a released version on one account links the whole store and stashes the whole store")

    Graft.apply(GraftConfig(profileDir: junior.path, sourceDir: elder.path))
    check(!Graft.isSymlink(store) && chatsVisible(to: junior) == ["local_alone.json", "local_shared.json"],
          "converting takes that link too, and merges the stashed store back in with the source's")
    check(Graft.exists(stash), "with the profile's own store still put away beside it")

    Graft.apply(GraftConfig(profileDir: junior.path, sourceDir: nil))
    check(chatsVisible(to: junior) == ["local_alone.json"],
          "and going back gives it the store it had before any of this")
}

do {
    // The source deleted out from under a profile that was copying from it.
    // The copies are all that is left of those chats, so they stay: whatever
    // else going back to its own chats means, it does not mean being the
    // second thing to delete them.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let doomed = makeProfile("Claude-Vanish-Src", account: "VANSRC", org: "VANORG", chats: ["theirs"])
    let survivor = makeProfile("Claude-Vanish", account: "VANOWN", org: "VANOWNORG", chats: ["ours"])
    Graft.apply(GraftConfig(profileDir: survivor.path, sourceDir: doomed.path))
    try! Graft.deleteProfile(doomed)
    check(Graft.loadMirrorState().pairs.isEmpty,
          "deleting the source ends the pair from its own side")

    Graft.apply(GraftConfig(profileDir: survivor.path, sourceDir: nil))
    check(chatsVisible(to: survivor).sorted() == ["local_ours.json", "local_theirs.json"],
          "and the profile keeps both what it owned and what it copied, having nowhere to hand it back")
}

do {
    // Deleting the shortcut but keeping the profile. Nothing runs its launcher
    // again, so nothing is left to undo the mirroring for it, and a pair that
    // outlives its shortcut goes on being squared up by whichever profile
    // opens next — for ever, and without anything on screen saying so.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let src = makeProfile("Claude-Bye-Src", account: "BYSRC", org: "BYORG", chats: ["one"])
    _ = makeProfile("Claude-Bye", account: "BYOWN", org: "BYOWNORG")
    let shortcut = Shortcut(name: "Bye", folder: "Claude-Bye", source: .own)
    let bundle = try! Installer.install(shortcut, sourceDir: src)
    check(!Graft.loadMirrorState().pairs.isEmpty, "an installed mirrored shortcut leaves a pair")

    let store = ShortcutStore()
    store.shortcuts = [shortcut]
    let file = Graft.mirrorStateFile
    let before = try! Data(contentsOf: file)
    let list = try! Data(contentsOf: Graft.shortcutsFile)
    let key = Graft.pairKey(shortcut.profileDir.appending(path: "claude-code-sessions/BYOWN/BYOWNORG"),
                            src.appending(path: "claude-code-sessions/BYSRC/BYORG"))
    Graft.saveRecordBaselines(["local_one.json": .init(digest: "kept", fields: nil)], for: key)
    let baseline = Graft.mirrorFieldsFile(for: key)
    let interrupted = ShortcutStore { _ in
        check(Graft.loadMirrorState().pairs.isEmpty, "the pairs are retired before any profile files are removed")
        throw Graft.ProfileError.running
    }
    check(interrupted.delete(shortcut.id, deletingProfile: true) != nil
            && (try? Data(contentsOf: file)) == before && (try? Data(contentsOf: Graft.shortcutsFile)) == list
            && Graft.exists(baseline) && Graft.exists(bundle),
          "a failed profile removal restores the exact pair and shortcut files without losing their baselines")

    let held = root.appending(path: "protected-pairs.json")
    try! fm.moveItem(at: file, to: held)
    try! fm.createSymbolicLink(at: file, withDestinationURL: held)
    for deleting in [false, true] {
        check(store.delete(shortcut.id, deletingProfile: deleting) != nil
                && store.shortcuts == [shortcut] && (try? Data(contentsOf: Graft.shortcutsFile)) == list
                && Graft.isSymlink(file) && (try? Data(contentsOf: held)) == before && Graft.exists(baseline)
                && Graft.isDirectory(shortcut.profileDir) && Graft.exists(bundle),
              "a pair file that can be read but not replaced stops removal with deletingProfile=\(deleting)")
    }
    try! fm.removeItem(at: file)
    try! fm.moveItem(at: held, to: file)
    check(store.delete(shortcut.id) == nil && Graft.loadMirrorState().pairs.isEmpty && !Graft.exists(baseline)
            && !Graft.exists(bundle),
          "a retry stops the two folders being squared up and removes the shortcut and its baseline")
    check(chatsVisible(to: support.appending(path: "Claude-Bye")) == ["local_one.json"],
          "and the chats it had are left exactly where they are, since the folder was kept")
}

do {
    section("Keeping a bundle in step with the list")

    // What a shortcut does is written down twice, and the bundle is the copy
    // that runs: the Dock, Finder and Spotlight start the binary inside it and
    // ask Graft nothing. On this machine the two disagreed — the list said a
    // profile was back on its own chats while the bundle still named a source
    // — so opening it from the Dock grafted it again and put every one of the
    // profile's own chats in the stash a first mirror pass fills.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let src = makeProfile("Claude-Saved-Src", account: "VSRC", org: "VORG", chats: ["one"])
    let profile = makeProfile("Claude-Saved", account: "VOWN", org: "VOWNORG")
    let shortcut = Shortcut(name: "Saved", folder: "Claude-Saved", source: .own)
    let bundle = try! Installer.install(shortcut, sourceDir: src)
    let configFile = bundle.appending(path: "Contents/Resources/graft.json")

    let written = try! JSONDecoder().decode(GraftConfig.self,
                                            from: Data(contentsOf: configFile))
    check(written.sourceDir == src.path, "an installed shortcut names its source in its bundle")
    check(chatsVisible(to: profile) == ["local_one.json"],
          "and the profile it describes has a copy of the source's chats")

    // The disagreement, made by hand the way a direct edit to the list makes
    // it: the bundle still borrowing, the list saying it stopped.
    check(!Installer.refreshConfig(for: shortcut, sourceDir: src),
          "a bundle that already agrees with the list is left alone")
    check(Installer.refreshConfig(for: shortcut, sourceDir: nil),
          "one that disagrees is brought back into line")

    let after = try! JSONDecoder().decode(GraftConfig.self,
                                          from: Data(contentsOf: configFile))
    check(after.sourceDir == nil,
          "so a shortcut put back on its own chats stops borrowing from the Dock too")
    check(after.profileDir == shortcut.profileDir.path,
          "and the profile it opens is untouched")

    // A folder typed into the window and never applied is not the list
    // describing the bundle wrongly but a profile change nobody made, and
    // applied at the next start it opened a new, signed-out profile.
    let configBefore = try! Data(contentsOf: configFile)
    for (typed, what) in [("Claude-Saved-Typed", "a folder typed but never applied"),
                          ("", "an empty folder, which is Application Support itself"),
                          ("Claude", "Claude's own folder"),
                          ("../Elsewhere", "a path out of Application Support")] {
        var edited = shortcut
        edited.folder = typed
        check(!Installer.refreshConfig(for: edited, sourceDir: nil)
                && (try! Data(contentsOf: configFile)) == configBefore,
              "the next start does not move a shortcut onto \(what)")
    }
    check(!Installer.refreshConfig(for: shortcut, sourceDir: profile)
            && (try! Data(contentsOf: configFile)) == configBefore,
          "nor onto borrowing from its own profile")

    // A bundle can fall out of step at any version, and it was the current one
    // that did, so this cannot be gated on the version the way the launcher is.
    try! Data("not json".utf8).write(to: configFile)
    check(Installer.refreshConfig(for: shortcut, sourceDir: nil),
          "a graft.json that will not parse is rewritten rather than trusted")
    Installer.uninstall(shortcut)
}

do {
    // Deleting the profile is the other way out of a pair: nothing is left to
    // settle, and a pair naming a folder that is gone would go on being tried
    // by every launcher that ran.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let src = makeProfile("Claude-Doom-Src", account: "DSRC", org: "DSORG", chats: ["one"])
    let doomed = makeProfile("Claude-Doom", account: "DOWN", org: "DOWNORG")
    Graft.apply(GraftConfig(profileDir: doomed.path, sourceDir: src.path))
    check(!Graft.loadMirrorState().pairs.isEmpty, "the pair is remembered while the profile is there")
    try! Graft.deleteProfile(doomed)
    check(Graft.loadMirrorState().pairs.isEmpty, "deleting the profile takes its pairs with it")
}

// MARK: - A folder this app emptied

section("A folder this app emptied")

do {
    // The loss this section exists for. A mirror's first pass moves the
    // profile's own chats to the hidden sibling and leaves a real, readable,
    // empty folder in their place, and nothing downstream could tell that apart
    // from a person clearing their sidebar. Two things acted on it at once: the
    // pass that keeps two folders in step deleted every record from the profile
    // the chats had been borrowed from, and the sweep withdrew the lot for good.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let one = support.appending(path: "Emptied-One")
    let other = support.appending(path: "Emptied-Other")
    for dir in [one, other] {
        try? fm.removeItem(at: dir)
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    for name in ["local_a.json", "local_b.json", "local_c.json"] {
        try! "chat \(name)".write(to: other.appending(path: name), atomically: true, encoding: .utf8)
    }

    Graft.mirrorChatFolders(one, other)
    check(Graft.exists(one.appending(path: "local_b.json")),
          "a first pass gives the empty side the records the other holds")
    check(Graft.loadMirrorState().pairs[Graft.pairKey(one, other)]?.count == 3,
          "and writes down what the two of them agreed on")

    // The stash, as `openForMirror` performs it: everything out at once, a real
    // empty folder left standing in its place.
    for name in ["local_a.json", "local_b.json", "local_c.json"] {
        try! fm.removeItem(at: one.appending(path: name))
    }
    Graft.mirrorChatFolders(one, other)
    check(Graft.exists(other.appending(path: "local_a.json"))
          && Graft.exists(other.appending(path: "local_b.json"))
          && Graft.exists(other.appending(path: "local_c.json")),
          "a side emptied all at once is a folder that was moved, not a sidebar someone cleared")
    check(Graft.exists(one.appending(path: "local_a.json")),
          "so the emptied side is filled again rather than the full one emptied")

    // And the guard must not swallow the deletions the pass was written for.
    // Taken with `try?`, since a broken guard leaves nothing here to remove and
    // the checks below are how that should be reported, not a trap that takes
    // the rest of the suite down with it.
    try? fm.removeItem(at: one.appending(path: "local_b.json"))
    Graft.mirrorChatFolders(one, other)
    check(!Graft.exists(other.appending(path: "local_b.json")),
          "one chat deleted out of three still carries across")
    check(Graft.exists(other.appending(path: "local_a.json"))
          && Graft.exists(other.appending(path: "local_c.json")),
          "and takes none of the others with it")

    for dir in [one, other] { try? fm.removeItem(at: dir) }
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    // Where a profile's chats live is `<account>/<org>`, and signing in again
    // can move both. The pair an earlier pass wrote down then names a folder
    // nobody writes to, which is a folder that looks emptied, which is the
    // deletion above arriving by another road.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let store = support.appending(path: "Claude-Moved/claude-code-sessions")
    let was = store.appending(path: "OLD-ACCOUNT/OLD-ORG")
    let now = store.appending(path: "NEW-ACCOUNT/NEW-ORG")
    let theirs = support.appending(path: "Claude-Moved-Src/claude-code-sessions/S/S-ORG")
    for dir in [was, now, theirs] {
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    var state = Graft.MirrorState()
    state.pairs[Graft.pairKey(was, theirs)] = ["local_1.json": "beef"]
    state.pairs[Graft.pairKey(now, theirs)] = ["local_2.json": "cafe"]
    Graft.saveMirrorState(state)

    Graft.forgetStalePairs(under: store, keeping: [(mine: now, theirs: theirs)])
    let left = Graft.loadMirrorState().pairs
    check(left[Graft.pairKey(now, theirs)] != nil,
          "the pair for the folder the profile actually writes to is left alone")
    check(left[Graft.pairKey(was, theirs)] == nil,
          "and the one naming where its chats used to live is dropped before it can be squared up")

    try? fm.removeItem(at: support.appending(path: "Claude-Moved"))
    try? fm.removeItem(at: support.appending(path: "Claude-Moved-Src"))
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    // The other half of the same emptying, and the half that made it permanent.
    // The store is real, readable, and holds nothing, so a sweep read every
    // record remembered there as a chat deleted by hand. `mayFileRecords` has
    // asked about the stash on the way in all along; withdrawing is forever, so
    // it has to be asked on the way out too.
    let profile = support.appending(path: "Claude-Emptied")
    let store = profile.appending(path: "claude-code-sessions/EEEE/ORG-E")
    try? fm.removeItem(at: profile)
    try! fm.createDirectory(at: store, withIntermediateDirectories: true)
    try! fm.createDirectory(at: store.deletingLastPathComponent().appending(path: ".ORG-E.graft-own"),
                            withIntermediateDirectories: true)

    // A pass has already found it missing once, so the next one withdraws it.
    Graft.saveSessionRecordState(Graft.SessionRecordState(records: ["e-1": store.path],
                                                          vanished: ["e-1"]))
    Graft.fileMissingSessionRecords(filingInto: [profile], now: Date())
    check(!Graft.loadSessionRecordState().withdrawn.contains("e-1"),
          "a store with a stash beside it is one this app emptied, so nothing in it is withdrawn")
    check(Graft.loadSessionRecordState().records["e-1"] == store.path,
          "and where the record was is still remembered, for when the stash comes back")

    // With the stash gone the folder is the profile's own again, and an empty
    // one really is a sidebar someone cleared.
    try! fm.removeItem(at: store.deletingLastPathComponent().appending(path: ".ORG-E.graft-own"))
    Graft.saveSessionRecordState(Graft.SessionRecordState(records: ["e-1": store.path],
                                                          vanished: ["e-1"]))
    Graft.fileMissingSessionRecords(filingInto: [profile], now: Date())
    check(Graft.loadSessionRecordState().withdrawn.contains("e-1"),
          "with no stash beside it, a record twice missing from a store that was read is one somebody deleted")

    try? fm.removeItem(at: profile)
}

do {
    // Every mirrored folder has a stash beside it, and the sweep may file into
    // one: it is there and it was read. The stash is about records that cannot
    // be seen, though, and a record standing in the folder can.
    let account = "3e3e3e3e-3e3e-4e3e-8e3e-3e3e3e3e3e3e"
    let org = "3f3f3f3f-3f3f-4f3f-8f3f-3f3f3f3f3f3f"
    let session = "3a3a3a3a-3a3a-4a3a-8a3a-3a3a3a3a3a3a"
    let profile = makeProfile("Claude-Mirrored-Own", account: account, org: org)
    let folder = profile.appending(path: "claude-code-sessions/\(account)/\(org)")
    try! fm.createDirectory(at: Graft.stashURL(for: folder), withIntermediateDirectories: true)
    let file = folder.appending(path: "local_\(session).json")

    _ = makeTranscript(session: session, owner: account, org: org, title: "Filed beside a stash")
    Graft.fileMissingSessionRecords(filingInto: [profile], now: Date())
    check(Graft.exists(file), "a session is filed into a mirrored folder, which is there and was read")

    let transcript = makeTranscript(session: session, owner: account, org: org, title: "Renamed since",
                                    last: "2026-08-29T17:05:00.000Z")
    Graft.fileMissingSessionRecords(filingInto: [profile], now: Date())
    let record = (try? Data(contentsOf: file))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(record?["title"] as? String == "Renamed since",
          "and the record standing there is kept current, since a stash beside it does not hide it")

    try? fm.removeItem(at: profile)
    try? fm.removeItem(at: transcript)
}

// MARK: - A store put away whole

section("A store put away whole")

do {
    // There are two shapes of stash and only one of them leaves a sibling. A
    // cross-account graft puts the organization folder away and the sibling
    // sits beside it; two profiles on one account put the whole store away, and
    // then there is no folder left for a sibling to stand next to. Everything
    // that asked only about the sibling waved the second shape through.
    let profile = support.appending(path: "Claude-Whole-Store")
    let org = profile.appending(path: "claude-code-sessions/WWWW/ORG-W")
    try? fm.removeItem(at: profile)
    try! fm.createDirectory(at: org, withIntermediateDirectories: true)

    check(!Graft.isStashedAway(org),
          "a folder with nothing put away above it is not a folder this app stashed")

    let sibling = org.deletingLastPathComponent().appending(path: ".ORG-W.graft-own")
    try! fm.createDirectory(at: sibling, withIntermediateDirectories: true)
    check(Graft.isStashedAway(org),
          "a stash beside the organization folder is the shape a cross-account graft leaves")
    try! fm.removeItem(at: sibling)

    // Exactly what `openForMirror` does to a store on a same-account first pass.
    try! fm.moveItem(at: profile.appending(path: "claude-code-sessions"),
                     to: profile.appending(path: ".claude-code-sessions.graft-own"))
    try! fm.createDirectory(at: profile.appending(path: "claude-code-sessions"),
                            withIntermediateDirectories: true)
    check(Graft.isStashedAway(org),
          "and a store put away whole is the shape a same-account graft leaves, two levels up")
    check(!Graft.mayFileRecords(inOrganisation: org, storesRead: []),
          "so nothing is filed into the folder standing in its place")

    try? fm.removeItem(at: profile)
}

do {
    // The same thing again, as a whole pass rather than one rule: the store put
    // away, a transcript on disk with nobody's record naming it, and a sweep
    // that used to answer that by rebuilding the folder and filing the lot into
    // it — every chat a second time, none of them archived, the real store
    // orphaned in the stash beside it.
    let account = "1e1e1e1e-1e1e-4e1e-8e1e-1e1e1e1e1e1e"
    let org = "1f1f1f1f-1f1f-4f1f-8f1f-1f1f1f1f1f1f"
    let session = "1a1a1a1a-1a1a-4a1a-8a1a-1a1a1a1a1a1a"
    let profile = makeProfile("Claude-Refiled", account: account, org: org, chats: ["mine"])
    makeTranscript(session: session, owner: account, org: org, title: "Borrowed")

    let store = profile.appending(path: "claude-code-sessions")
    try! fm.moveItem(at: store, to: profile.appending(path: ".claude-code-sessions.graft-own"))
    try! fm.createDirectory(at: store, withIntermediateDirectories: true)

    Graft.fileMissingSessionRecords(filingInto: [profile], now: Date())
    check(!Graft.exists(store.appending(path: account).appending(path: org)),
          "a sweep does not build an organization folder back up inside a store this app emptied")
    check(Graft.exists(profile.appending(path: ".claude-code-sessions.graft-own")
                        .appending(path: account).appending(path: org)
                        .appending(path: "local_mine.json")),
          "and the profile's real history stays where the graft put it")

    try? fm.removeItem(at: profile)
    try? fm.removeItem(at: Graft.claudeProjects.appending(path: "-Users-test-work")
                        .appending(path: "\(session).jsonl"))
}

// MARK: - A source with nothing under the account

section("A source with nothing to share")

do {
    // The store went to the stash before the source was consulted, so a source
    // that turned out to hold nothing under this account left the borrowing
    // profile's whole history hidden behind an empty folder — and wrote down no
    // pair, so every launch after did it again.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let account = "2a2a2a2a-2a2a-4a2a-8a2a-2a2a2a2a2a2a"
    let source = makeProfile("Claude-Empty-Source", account: account, org: "ORG-S", chats: ["theirs"])
    let borrower = makeProfile("Claude-Empty-Borrower", account: account, org: "ORG-B", chats: ["own-1", "own-2"])

    // One store the source can share and one it cannot: the account directory
    // under `local-agent-mode-sessions` is spelled some other way entirely.
    let agent = source.appending(path: "local-agent-mode-sessions")
    try! fm.removeItem(at: agent.appending(path: account))
    try! fm.createDirectory(at: agent.appending(path: "somebody-else/ORG-X"),
                            withIntermediateDirectories: true)

    Graft.graft(from: source, into: borrower)
    Graft.graft(from: source, into: borrower)

    let mine = borrower.appending(path: "local-agent-mode-sessions")
        .appending(path: account).appending(path: "ORG-B")
    check(Graft.exists(mine.appending(path: "local_own-1.json"))
          && Graft.exists(mine.appending(path: "local_own-2.json")),
          "a source holding nothing under this account leaves the profile's own chats where they are")
    check(!Graft.exists(borrower.appending(path: ".local-agent-mode-sessions.graft-own")),
          "and nothing of the profile's goes to the stash on the strength of a share that cannot happen")
    check(Graft.exists(borrower.appending(path: "claude-code-sessions")
                        .appending(path: account).appending(path: "ORG-S")
                        .appending(path: "local_theirs.json")),
          "while the store the source can share is shared as usual")

    try? fm.removeItem(at: source)
    try? fm.removeItem(at: borrower)
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    // `<accountUuid>/<orgUuid>` is the shape, except where it is not: a profile
    // in local mode was measured naming both halves by their first eight
    // characters, in one store and not the other, for the same account.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let account = "ed417e0f-5edd-45dd-9a81-a9925b2c57dc"
    let source = support.appending(path: "Claude-Short-Source")
    let borrower = support.appending(path: "Claude-Short-Borrower")
    for (profile, chat) in [(source, "theirs"), (borrower, "own")] {
        try? fm.removeItem(at: profile)
        let dir = profile.appending(path: "local-agent-mode-sessions/ed417e0f/00000000")
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try! "{}".write(to: dir.appending(path: "local_\(chat).json"), atomically: true, encoding: .utf8)
        try! JSONSerialization.data(withJSONObject: ["lastKnownAccountUuid": account])
            .write(to: profile.appending(path: "config.json"))
    }

    check(Graft.counterpartDirectory(in: source.appending(path: "local-agent-mode-sessions"),
                                     for: account) == "ed417e0f",
          "a store spelling an account short is still that account's store")
    check(Graft.counterpartDirectory(in: source.appending(path: "local-agent-mode-sessions"),
                                     for: "ffffffff-5edd-45dd-9a81-a9925b2c57dc") == nil,
          "and an account no directory there begins with is not in it at all")

    Graft.graft(from: source, into: borrower)
    let mine = borrower.appending(path: "local-agent-mode-sessions/ed417e0f/00000000")
    check(Graft.exists(mine.appending(path: "local_own.json")),
          "a graft between two such profiles keeps what the borrower already had")
    check(Graft.exists(mine.appending(path: "local_theirs.json")),
          "and merges the source's chats into the folder the borrower actually reads")

    try? fm.removeItem(at: source)
    try? fm.removeItem(at: borrower)
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    // Claude writes `<org>.profile-origin.json` beside the organization folders
    // as an organization is created, so for a moment it is the newest thing in
    // the account directory — and it was handed back as one.
    let account = support.appending(path: "Claude-Origin/claude-code-sessions/OOOO")
    try? fm.removeItem(at: support.appending(path: "Claude-Origin"))
    try! fm.createDirectory(at: account.appending(path: "ORG-O"), withIntermediateDirectories: true)
    try! "{\"mode\":\"local\"}".write(to: account.appending(path: "ORG-O.profile-origin.json"),
                                      atomically: true, encoding: .utf8)
    check(Graft.newestChild(of: account) == "ORG-O",
          "the newest child of an account directory is a directory, whatever else was written later")
    try? fm.removeItem(at: support.appending(path: "Claude-Origin"))
}

do {
    // It sat behind the same-account branch's early exit, so two profiles on
    // one account never shared it while two on different accounts did.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let account = "3a3a3a3a-3a3a-4a3a-8a3a-3a3a3a3a3a3a"
    let source = makeProfile("Claude-Skills-Source", account: account, org: "ORG-K", chats: ["k"])
    let borrower = makeProfile("Claude-Skills-Borrower", account: account, org: "ORG-K")
    try! fm.createDirectory(at: source.appending(path: "claude-code-sessions/skills-plugin/ORG-K"),
                            withIntermediateDirectories: true)

    Graft.graft(from: source, into: borrower)
    check(Graft.isSymlink(borrower.appending(path: "claude-code-sessions/skills-plugin")),
          "two profiles on one account share the plugin folder, as two on different accounts always did")
    check(Graft.exists(borrower.appending(path: "claude-code-sessions")
                        .appending(path: account).appending(path: "ORG-K")
                        .appending(path: "local_k.json")),
          "and the link is made after the store is opened, so it does not go to the stash with everything else")

    try? fm.removeItem(at: source)
    try? fm.removeItem(at: borrower)
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

// MARK: - Chats left behind by an account switch

section("Chats left in another profile")

do {
    func writeChat(_ id: String, titled title: String, at dir: URL,
                   age: TimeInterval = 0, lastActive: Date? = nil) {
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "local_\(id).json")
        var record: [String: Any] = ["cliSessionId": id, "title": title]
        if let lastActive {
            record["lastActivityAt"] = lastActive.timeIntervalSince1970 * 1000
        }
        try! JSONSerialization.data(withJSONObject: record).write(to: file)
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)],
                              ofItemAtPath: file.path)
    }

    func workFolder(of profile: URL, store: String = "claude-code-sessions") -> URL {
        profile.appending(path: store).appending(path: "work").appending(path: "ORG-W")
    }

    // The shape switching accounts inside one Claude leaves behind: a single
    // profile holding both histories, keyed by account, with the one it is not
    // signed into sitting there untouched.
    let main = makeProfile("Claude", account: "personal", org: "ORG-P", chats: ["p1"])
    writeChat("w1", titled: "First look at the codebase", at: workFolder(of: main), age: 300)
    writeChat("w2", titled: "Invoice parser", at: workFolder(of: main), age: 120)
    writeChat("w3", titled: "Rewriting the deploy script", at: workFolder(of: main))
    writeChat("w4", titled: "A local agent chat",
              at: workFolder(of: main, store: "local-agent-mode-sessions"), age: 60)
    try! "1700000000".write(to: workFolder(of: main).appending(path: "deleted_gone"),
                            atomically: true, encoding: .utf8)

    let second = makeProfile("Claude-Work", account: "work")
    let found = Graft.chatsElsewhere(for: second, among: Graft.sessionStoreProfiles())

    check(found?.profile.lastPathComponent == "Claude",
          "a profile signed in with nothing of its own finds the chats another profile holds for its account")
    check(found?.account == "work", "and it is asked about the account this profile is signed into")
    check(found?.count == 4, "both chat stores are counted, not only the sessions one")
    check(found?.merging == false,
          "a profile with nothing of its own is told this is a history arriving, not two being merged")
    check(found?.chats.first?.title == "Rewriting the deploy script",
          "the newest chat is named first, since a count alone does not say which history this is")
    check(found?.chats.contains { $0.title == "A local agent chat" } == true,
          "and the titles reach across both stores")
    check(found?.chats.first?.lastActive != nil,
          "each one carries when it was last active, which is the other half of recognising it")

    check(Graft.chatsElsewhere(for: main, among: Graft.sessionStoreProfiles()) == nil,
          "a profile holding every chat the others have is offered nothing")

    let signedOut = makeProfile("Claude-New", account: nil)
    check(Graft.chatsElsewhere(for: signedOut, among: Graft.sessionStoreProfiles()) == nil,
          "a profile that has never been signed in is offered nothing")

    try! "{ truncated".write(to: signedOut.appending(path: "config.json"),
                             atomically: true, encoding: .utf8)
    check(Graft.chatsElsewhere(for: signedOut, among: Graft.sessionStoreProfiles()) == nil,
          "a config caught mid-rename is not read as an account with chats waiting for it")

    let busy = makeProfile("Claude-Busy", account: "work", org: "ORG-W", chats: ["own"])
    check(Graft.chatsElsewhere(for: busy, among: Graft.sessionStoreProfiles())?.count == 4,
          "a profile with a history of its own is offered the chats it has not got as well")
    check(Graft.chatsElsewhere(for: busy, among: Graft.sessionStoreProfiles())?.merging == true,
          "and is told the two sets are merged rather than one standing in for the other")
    writeChat("w1", titled: "First look at the codebase", at: workFolder(of: busy))
    check(Graft.chatsElsewhere(for: busy, among: Graft.sessionStoreProfiles())?.count == 3,
          "the count is only what is missing, so it is the number that will actually arrive")
    try? fm.removeItem(at: busy)

    // Ordered by the moment inside the record, not by the file it sits in.
    let stamped = makeProfile("Claude-Stamped", account: "stamps")
    let stampedSource = main.appending(path: "claude-code-sessions")
        .appending(path: "stamps").appending(path: "ORG-S")
    writeChat("late", titled: "Touched last, active first", at: stampedSource,
              age: 9000, lastActive: Date())
    writeChat("early", titled: "Touched first, active last", at: stampedSource,
              lastActive: Date().addingTimeInterval(-9000))
    check(Graft.chatsElsewhere(for: stamped, among: Graft.sessionStoreProfiles())?
            .chats.first?.title == "Touched last, active first",
          "a record says when it was last active, and that outranks when its file was written")
    try? fm.removeItem(at: stamped)

    let grafted = makeProfile("Claude-Grafted", account: "work")
    linkTheOldWay(grafted.appending(path: "claude-code-sessions"), to: workFolder(of: main))
    check(Graft.chatsElsewhere(for: grafted, among: Graft.sessionStoreProfiles()) == nil,
          "a grafted profile's emptiness is this app's own doing, so it is offered nothing")
    try? fm.removeItem(at: grafted)

    // The copy itself.
    let copied = Graft.adoptChats(from: main, into: second, account: "work")
    check(copied.copied == 4,
          "the count answers in chats, so it is the same number the offer put on screen")
    check(chatsVisible(to: second) == ["local_w1.json", "local_w2.json", "local_w3.json"],
          "the chats arrive in the profile that was signed into that account")
    check(Graft.exists(workFolder(of: second, store: "local-agent-mode-sessions")
                        .appending(path: "local_w4.json")),
          "and the other store is filled as well as the sessions one")
    check(Graft.exists(workFolder(of: second).appending(path: "deleted_gone")),
          "a chat deleted over there stays deleted here, rather than coming back as new")
    check(chatsVisible(to: main).contains("local_w3.json"),
          "the originals stay where they are, so the other profile is unchanged by this")
    check(Graft.exists(workFolder(of: main).appending(path: "local_w3.json")),
          "and a profile this app did not make has nothing taken out of it")

    check(Graft.chatsElsewhere(for: second, among: Graft.sessionStoreProfiles()) == nil,
          "once they are here the offer stops being made")

    try! JSONSerialization.data(withJSONObject: ["cliSessionId": "w3", "isArchived": true])
        .write(to: workFolder(of: second).appending(path: "local_w3.json"))
    check(Graft.adoptChats(from: main, into: second, account: "work").copied == 0,
          "a second run copies nothing, having nothing new to bring")
    let kept = (try? Data(contentsOf: workFolder(of: second).appending(path: "local_w3.json")))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(kept?["isArchived"] as? Bool == true,
          "so a chat archived here since is not written back over with the copy it came from")

    check(Graft.adoptChats(from: main, into: main, account: "work").copied == 0,
          "a profile is never asked to copy its own chats onto themselves")
    try? fm.removeItem(at: second)
    try? fm.removeItem(at: signedOut)

    // Nothing moves while any Claude is up, this profile's or anybody's.
    let waiting = makeProfile("Claude-Waiting", account: "work")
    Graft.runningClaudesOverride = { [Graft.mainProfile] }
    let refused = Graft.adoptChats(from: main, into: waiting, account: "work")
    check(refused.running.map(\.lastPathComponent) == ["Claude"],
          "a copy asked for while a Claude is open says which one to quit")
    check(refused.copied == 0 && chatsVisible(to: waiting).isEmpty,
          "and copies nothing, rather than landing records under an instance that may write over them")
    Graft.runningClaudesOverride = { [] }
    check(Graft.adoptChats(from: main, into: waiting, account: "work").copied == 4,
          "the same press on a quiet machine brings them across")
    try? fm.removeItem(at: waiting)

    // A folder that is not the profile's to fill.
    let stashed = makeProfile("Claude-Stashed", account: "work")
    try! fm.createDirectory(at: Graft.stashURL(for: stashed.appending(path: "claude-code-sessions")
                                                .appending(path: "work")),
                            withIntermediateDirectories: true)
    let landed = Graft.adoptChats(from: main, into: stashed, account: "work").copied
    check(chatsVisible(to: stashed).isEmpty,
          "a folder this app has stashed away is left alone rather than filled behind the graft holding it")
    check(landed == 1 && Graft.exists(workFolder(of: stashed, store: "local-agent-mode-sessions")
                                        .appending(path: "local_w4.json")),
          "and the refusal is per store, so the one that is still the profile's own is filled")
    try? fm.removeItem(at: stashed)

    // The shortened spelling a profile in local mode uses.
    let short = makeProfile("Claude-Short", account: "workaccount-1234")
    let shortWork = short.appending(path: "claude-code-sessions").appending(path: "workacco")
    try! fm.createDirectory(at: shortWork.appending(path: "ORG-W"), withIntermediateDirectories: true)
    writeChat("s1", titled: "Long-named account",
              at: main.appending(path: "claude-code-sessions")
                  .appending(path: "workaccount-1234").appending(path: "ORG-W"))
    check(Graft.adoptChats(from: main, into: short, account: "workaccount-1234").copied == 1,
          "a store spelling the account short is filled where it really keeps it")
    check(Graft.exists(shortWork.appending(path: "ORG-W").appending(path: "local_s1.json")),
          "rather than beside it under the name the account was asked for")
    try? fm.removeItem(at: short)

    try? fm.removeItem(at: main)
}

// MARK: - Reading an absence

section("Reading an absence")

do {
    // A folder that is not there, with nothing stashed above it, is a folder
    // nobody writes to: the profile was deleted, or signing in again moved
    // <account>/<org>. Remembering it left the session out of sight on every
    // pass from then on — the transcript whole on disk and the chat in nobody's
    // sidebar, with no finding naming it either.
    let account = "4a4a4a4a-4a4a-4a4a-8a4a-4a4a4a4a4a4a"
    let org = "4b4b4b4b-4b4b-4b4b-8b4b-4b4b4b4b4b4b"
    let session = "4c4c4c4c-4c4c-4c4c-8c4c-4c4c4c4c4c4c"
    let was = makeProfile("Claude-Was-Here", account: account, org: org)
    makeTranscript(session: session, owner: account, org: org, title: "Moved on")

    Graft.fileMissingSessionRecords(filingInto: [was], now: Date())
    let filed = was.appending(path: "claude-code-sessions").appending(path: account)
        .appending(path: org).appending(path: "local_\(session).json")
    check(Graft.exists(filed), "a first pass files the record where the account lives")
    check(Graft.loadSessionRecordState().records[session] != nil,
          "and remembers which folder it put it in")

    // The profile goes, and the account turns up on another one.
    try? fm.removeItem(at: was)
    let now = makeProfile("Claude-Is-Here", account: account, org: org)
    Graft.fileMissingSessionRecords(filingInto: [now], now: Date())
    check(Graft.exists(now.appending(path: "claude-code-sessions").appending(path: account)
                        .appending(path: org).appending(path: "local_\(session).json")),
          "a record remembered at a folder that has gone is forgotten, so the session is filed where the account is now")
    check(!Graft.loadSessionRecordState().withdrawn.contains(session),
          "and forgetting where it was is not the same as deciding somebody deleted it")

    try? fm.removeItem(at: now)
    try? fm.removeItem(at: Graft.claudeProjects.appending(path: "-Users-test-work")
                        .appending(path: "\(session).jsonl"))
}

do {
    // A fork copies the whole conversation, so once every record is gone at
    // once — the profile deleted, a sign-in moving its folder — the original
    // reads as a copy its fork carried on, and a pass filing both again from
    // their transcripts would have brought back the fork alone.
    let account = "4d4d4d4d-4d4d-4d4d-8d4d-4d4d4d4d4d4d"
    let org = "4e4e4e4e-4e4e-4e4e-8e4e-4e4e4e4e4e4e"
    let original = "4f4f4f4f-4f4f-4f4f-8f4f-4f4f4f4f4f4f"
    let fork = "50505050-5050-4050-8050-505050505050"
    let opening = "Plan the move to the new Mac"
    makeTranscript(session: original, owner: account, org: org, title: "Mac move", said: opening)
    makeTranscript(session: fork, owner: account, org: org, title: "Mac move (fork)",
                   last: "2026-08-29T18:00:10.000Z", said: opening, extra: [
        "{\"parentUuid\":\"a-1\",\"promptId\":\"p-side\",\"cwd\":\"/Users/Shared/work\","
            + "\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"And the routines on it?\"},"
            + "\"uuid\":\"u-side\",\"timestamp\":\"2026-08-29T18:00:00.000Z\"}",
    ])
    let was = makeProfile("Claude-Forked-Here", account: account, org: org)
    let wasOrg = was.appending(path: "claude-code-sessions").appending(path: account).appending(path: org)
    func record(_ name: String, holding session: String, forkedFrom source: String? = nil) {
        var fields: [String: Any] = ["sessionId": name, "cliSessionId": session]
        fields["forkedFromSessionId"] = source
        try! JSONSerialization.data(withJSONObject: fields).write(to: wasOrg.appending(path: "\(name).json"))
    }
    record("local_desktop-original", holding: original)
    record("local_desktop-fork", holding: fork, forkedFrom: "local_desktop-original")

    let untouched = Graft.fileMissingSessionRecords(filingInto: [was], now: Date().addingTimeInterval(120))
    check(untouched.isEmpty, "a fork and the conversation it came from, both on record, are left alone")
    check(Graft.loadSessionRecordState().forks[fork] == original,
          "and a pass remembers which one the fork came from while both records stand")

    try? fm.removeItem(at: was)
    let now = makeProfile("Claude-Forked-Now", account: account, org: org)
    let refiled = Set(Graft.fileMissingSessionRecords(filingInto: [now], now: Date().addingTimeInterval(120))
        .map(\.cliSessionId))
    check(refiled == [original, fork],
          "so with every record gone at once, the conversation a fork came from is filed again beside the fork")

    try? fm.removeItem(at: now)
    for session in [original, fork] {
        try? fm.removeItem(at: Graft.claudeProjects.appending(path: "-Users-test-work")
                            .appending(path: "\(session).jsonl"))
    }
}

do {
    // The timing guess is for markers this app cannot read by name — a record
    // Claude wrote, under an id no transcript carries. It used to see every
    // marker on the machine, and they accumulate, so one deletion went on
    // suppressing whatever else had gone quiet in the minute before it.
    let account = "5a5a5a5a-5a5a-4a5a-8a5a-5a5a5a5a5a5a"
    let org = "5b5b5b5b-5b5b-4b5b-8b5b-5b5b5b5b5b5b"
    let deleted = "5c5c5c5c-5c5c-4c5c-8c5c-5c5c5c5c5c5c"
    let neighbour = "5d5d5d5d-5d5d-4d5d-8d5d-5d5d5d5d5d5d"
    let profile = makeProfile("Claude-Marker", account: account, org: org)
    makeTranscript(session: deleted, owner: account, org: org, title: "The one deleted",
                   first: "2026-08-29T18:00:00.000Z", last: "2026-08-29T18:00:10.000Z")
    makeTranscript(session: neighbour, owner: account, org: org, title: "The one beside it",
                   first: "2026-08-29T17:59:40.000Z", last: "2026-08-29T17:59:50.000Z")

    // A marker naming the session outright, written twenty seconds after the
    // other one went quiet — which is well inside the window the guess uses.
    let store = profile.appending(path: "claude-code-sessions")
        .appending(path: account).appending(path: org)
    let when = Graft.sessionFacts(inTranscriptAt: Graft.claudeProjects
                                    .appending(path: "-Users-test-work")
                                    .appending(path: "\(deleted).jsonl"),
                                  cliSessionId: deleted)!.lastActivityAt
    try! "\(when)".write(to: store.appending(path: "deleted_\(deleted)"),
                         atomically: true, encoding: .utf8)

    Graft.fileMissingSessionRecords(filingInto: [profile], now: Date())
    check(!Graft.exists(store.appending(path: "local_\(deleted).json")),
          "a marker naming a session is read by name, and that session is not filed again")
    check(Graft.exists(store.appending(path: "local_\(neighbour).json")),
          "and it takes nothing else that happened to go quiet beside it")
    check(Graft.loadSessionRecordState().records[deleted] == nil,
          "a session withdrawn by a marker stops being remembered at the folder its record has gone from")

    try? fm.removeItem(at: profile)
    for session in [deleted, neighbour] {
        try? fm.removeItem(at: Graft.claudeProjects.appending(path: "-Users-test-work")
                            .appending(path: "\(session).jsonl"))
    }
}

do {
    // A plugin folder sits beside the account directories without being one. A
    // walk that took it for an account reported its organization folders as
    // chat stores of their own.
    let profile = makeProfile("Claude-Plugin-Walk", account: "6a6a6a6a", org: "6b6b6b6b")
    try! fm.createDirectory(at: profile.appending(path: "claude-code-sessions/skills-plugin/6b6b6b6b"),
                            withIntermediateDirectories: true)
    let read = Graft.sessionStoreContents().stores.filter { $0.hasPrefix(profile.path + "/") }
    check(read.count == 1, "a walk of the chat stores counts the account directories and not the plugin folder")
    try? fm.removeItem(at: profile)
}

// MARK: - What the mirror writes down

section("What the mirror writes down")

do {
    // A launcher and Graft's sweep are separate processes writing the same
    // two state files. Another process is stood in for by a second open of
    // the lock file: flock belongs to the open file, so this process's own
    // passes wait on it exactly as they would on a launcher's.
    let one = support.appending(path: "Locked/one")
    let other = support.appending(path: "Locked/other")
    for dir in [one, other] {
        try? fm.removeItem(at: dir)
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try! "a".write(to: one.appending(path: "local_lock-a.json"), atomically: true, encoding: .utf8)
    try? fm.createDirectory(at: Graft.stateLockFile.deletingLastPathComponent(),
                            withIntermediateDirectories: true)

    func outsideHolder() -> Int32 {
        let fd = open(Graft.stateLockFile.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return -1 }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return -1 }
        return fd
    }
    func letGo(_ fd: Int32) { _ = flock(fd, LOCK_UN); close(fd) }

    var heldElsewhere: Int32 = 0
    Graft.withStateLock { heldElsewhere = outsideHolder() }
    check(heldElsewhere < 0, "while a pass runs, no other process can take the state lock")
    let afterwards = outsideHolder()
    check(afterwards >= 0, "and it is let go when the pass ends")

    let started = Date()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { letGo(afterwards) }
    Graft.mirrorChatFolders(one, other)
    check(Date().timeIntervalSince(started) >= 0.3,
          "a pass waits for one another process is in the middle of")
    check(fm.fileExists(atPath: other.appending(path: "local_lock-a.json").path),
          "and then does its work")

    let nested = Date()
    var finished = false
    Graft.withStateLock { Graft.withStateLock { Graft.mirrorChatFolders(one, other); finished = true } }
    check(finished && Date().timeIntervalSince(nested) < 2,
          "a pass holding the lock may call one that takes it again without waiting on itself")

    let inLaunch = Date()
    _ = SidebarSync.withLaunchLock { Graft.mirrorChatFolders(one, other) }
    check(Date().timeIntervalSince(inLaunch) < 2, "the launch lock and the state lock do not wait on each other")

    var shortcut = Shortcut(name: "Lock refusal", source: .own)
    let bundle = try! Installer.install(shortcut, sourceDir: nil)
    shortcut.installedName = shortcut.name
    let store = ShortcutStore()
    store.shortcuts.append(shortcut)
    let stuck = outsideHolder()
    check(stuck >= 0, "another pass owns the state lock for the refusal checks")
    let patience = Graft.stateLockPatience
    Graft.stateLockPatience = 0.05
    try! "b".write(to: one.appending(path: "local_lock-b.json"), atomically: true, encoding: .utf8)
    Graft.mirrorChatFolders(one, other)
    check(!Graft.exists(other.appending(path: "local_lock-b.json")),
          "a mirror that cannot take the lock leaves both sides where they are")
    check(Graft.squareUp(filingInto: [shortcut.profileDir]) == nil,
          "a busy sweep reports that it was skipped")
    check(Graft.adoptChats(from: one, into: other, account: "account").stateBusy,
          "a requested copy reports that the shared data is busy")
    let fresh = Shortcut(name: "Busy install", source: .own)
    do {
        _ = try Installer.install(fresh, sourceDir: nil)
        check(false, "a busy install asks the person to retry")
    } catch Graft.StateLockError.unavailable {
        check(Installer.installedBundle(for: fresh) == nil && !Graft.exists(fresh.profileDir),
              "a busy install leaves the new shortcut and profile uncreated")
    } catch { check(false, "a busy install reported an unrelated error") }
    check(store.delete(shortcut.id, deletingProfile: true) != nil &&
            store.shortcut(shortcut.id) != nil && Graft.exists(bundle) && Graft.exists(shortcut.profileDir),
          "a busy deletion keeps the shortcut, its bundle and its profile together for a retry")
    letGo(stuck)
    Graft.mirrorChatFolders(one, other)
    check(Graft.exists(other.appending(path: "local_lock-b.json")),
          "the next mirror carries the pending record over after the lock is free")
    check(store.delete(shortcut.id, deletingProfile: true) == nil && !Graft.exists(bundle) && !Graft.exists(shortcut.profileDir),
          "the same deletion succeeds after the other pass finishes")

    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        Graft.withStateLock {
            entered.signal()
            _ = release.wait(timeout: .now() + 3)
        }
        ended.signal()
    }
    check(entered.wait(timeout: .now() + 2) == .success, "a background pass holds the lock in this process")
    check(Graft.withStateLock { true } == nil, "a caller on another thread can also time out without touching state")
    release.signal()
    _ = ended.wait(timeout: .now() + 3)
    Graft.stateLockPatience = patience

    let core = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/Shared/GraftCore.swift"), encoding: .utf8)) ?? ""
    let compact = core.filter { !$0.isWhitespace }
    check(compact.contains("withStateLock{guardstillCurrent()else{returnfalse}apply(config)squareUp(filingInto:filing,checkingRunning:false)returntrue}"
                           + "guardprepared!=falseelse{return}launch(profile:profile,synchronizeSidebar:prepared!=nil,stillCurrent:stillCurrent)"),
          "a launcher rechecks its shortcut under the state lock and releases it before taking the launch lock")
    check(compact.contains("SidebarSync.withLaunchLock{guardstillCurrent()else{returnfalse}")
            && compact.contains("ClaudeUpdateGate.withLaunchPermission{stillCurrent()&&runTool("),
          "the shortcut is checked again after the launch lock and before opening Claude")
    for dir in [one, other] { try? fm.removeItem(at: dir) }
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    // The baseline is what makes an absence mean something, so it may only say
    // what the filesystem actually did. A removal was written down whether or
    // not it happened, and a removal that failed left a name on one side with
    // no baseline — which reads as a new chat, and put the deleted
    // conversation straight back where it had been deleted from.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let one = support.appending(path: "Refused/one")
    let other = support.appending(path: "Refused/other")
    for dir in [one, other] {
        try? fm.removeItem(at: dir)
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    for name in ["local_a.json", "local_b.json"] {
        try! "chat \(name)".write(to: one.appending(path: name), atomically: true, encoding: .utf8)
    }
    Graft.mirrorChatFolders(one, other)

    try! fm.removeItem(at: other.appending(path: "local_a.json"))
    try! fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: one.path)
    Graft.mirrorChatFolders(one, other)
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: one.path)

    check(Graft.loadMirrorState().pairs[Graft.pairKey(one, other)]?["local_a.json"] != nil,
          "a removal the filesystem refused is not written down as one")

    Graft.mirrorChatFolders(one, other)
    check(!Graft.exists(one.appending(path: "local_a.json")),
          "so the next pass carries the deletion across rather than undoing it")
    check(!Graft.exists(other.appending(path: "local_a.json")),
          "and the chat stays deleted on the side it was deleted from")

    for dir in [one, other] { try? fm.removeItem(at: dir) }
    try? fm.removeItem(at: support.appending(path: "Refused"))
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    // A name neither side holds any more is never visited by a pass, so its
    // entry sat in the baseline for good — growing the file, and standing ready
    // to read the name coming back on one side alone as a deletion.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let one = support.appending(path: "Gone/one")
    let other = support.appending(path: "Gone/other")
    for dir in [one, other] {
        try? fm.removeItem(at: dir)
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    for name in ["local_a.json", "local_b.json", "local_c.json"] {
        try! "chat \(name)".write(to: one.appending(path: name), atomically: true, encoding: .utf8)
    }
    Graft.mirrorChatFolders(one, other)

    for dir in [one, other] { try! fm.removeItem(at: dir.appending(path: "local_a.json")) }
    Graft.mirrorChatFolders(one, other)
    let baseline = Graft.loadMirrorState().pairs[Graft.pairKey(one, other)] ?? [:]
    check(baseline.keys.sorted() == ["local_b.json", "local_c.json"],
          "a name gone from both sides is dropped from the baseline rather than kept for ever")

    // And what that entry used to do if the name ever came back.
    try! "chat local_a.json".write(to: one.appending(path: "local_a.json"),
                                   atomically: true, encoding: .utf8)
    Graft.mirrorChatFolders(one, other)
    check(Graft.exists(other.appending(path: "local_a.json")),
          "so a chat filed under that name again is a new chat, not a deletion to carry across")

    for dir in [one, other] { try? fm.removeItem(at: dir) }
    try? fm.removeItem(at: support.appending(path: "Gone"))
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    // Two profiles on one account mirror every organization the account has, so
    // no single folder is the pair worth keeping.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let store = support.appending(path: "Claude-Many/claude-code-sessions")
    let first = store.appending(path: "ACC-M/ORG-1")
    let second = store.appending(path: "ACC-M/ORG-2")
    let stale = store.appending(path: "ACC-M/ORG-OLD")
    let theirs = support.appending(path: "Claude-Many-Src/claude-code-sessions/S/S-ORG")
    for dir in [first, second, stale, theirs] {
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    var state = Graft.MirrorState()
    for folder in [first, second, stale] {
        state.pairs[Graft.pairKey(folder, theirs)] = ["local_1.json": "beef"]
    }
    Graft.saveMirrorState(state)

    Graft.forgetStalePairs(under: store,
                           keeping: [(mine: first, theirs: theirs), (mine: second, theirs: theirs)])
    let left = Graft.loadMirrorState().pairs
    check(left[Graft.pairKey(first, theirs)] != nil && left[Graft.pairKey(second, theirs)] != nil,
          "every organization still being mirrored keeps its pair")
    check(left[Graft.pairKey(stale, theirs)] == nil,
          "and only the one naming a folder nobody writes to is dropped")

    try? fm.removeItem(at: support.appending(path: "Claude-Many"))
    try? fm.removeItem(at: support.appending(path: "Claude-Many-Src"))
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    // A store lends as well as borrows. The pairs it lends are somebody else's
    // mirror, kept current by that profile's own launch, and dropping one here
    // reads as a first pass over there.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let store = support.appending(path: "Claude-Lent/claude-code-sessions")
    let mine = store.appending(path: "ACC-L/ORG-L")
    let theirs = support.appending(path: "Claude-Lent-Src/claude-code-sessions/S/S-ORG")
    let moved = support.appending(path: "Claude-Lent-Src/claude-code-sessions/S/S-ORG-NEW")
    let guest = support.appending(path: "Claude-Lent-Guest/claude-code-sessions/G/G-ORG")
    for dir in [mine, theirs, moved, guest] {
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    var state = Graft.MirrorState()
    state.pairs[Graft.pairKey(mine, theirs)] = ["local_1.json": "beef"]
    state.pairs[Graft.pairKey(guest, mine)] = ["local_2.json": "cafe"]
    Graft.saveMirrorState(state)

    check(Graft.pairHalves(Graft.pairKey(mine, theirs))?.borrower
            == mine.resolvingSymlinksInPath().path,
          "a pair is written with the borrowing folder first, which is the only record of which is which")
    check(Graft.mirrorPairs(borrowedBy: mine)?.count == 1,
          "so a folder is found by the half it borrows through")
    check(Graft.mirrorPairs(borrowedBy: theirs)?.isEmpty == true,
          "and the folder lent from borrows through nothing, however many pairs name it")
    check(Graft.mirrorPairs(under: theirs).count == 1,
          "though it is still under one, for the cases where both roles are equally finished")

    Graft.forgetStalePairs(under: store, keeping: [(mine: mine, theirs: theirs)])
    check(Graft.loadMirrorState().pairs[Graft.pairKey(mine, theirs)] != nil,
          "the pair this store borrows through is kept, being the one this pass is mirroring")

    // A source that moved leaves a pair as stale as a destination that moved,
    // and only the destination half was ever looked at.
    Graft.forgetStalePairs(under: store, keeping: [(mine: mine, theirs: moved)])
    check(Graft.loadMirrorState().pairs[Graft.pairKey(mine, theirs)] == nil,
          "so a pair naming the organization the source has stopped writing to is dropped as well")

    // And this profile signing in again moves the folder it lends from, which
    // says nothing about the guest borrowing through it: that pair is the
    // guest's mirror, its own launch is what squares it up, and dropping it
    // here is a first pass over there — the folder stashed, the merge fetched
    // back, the record of what the guest owns folded in with it.
    let elsewhere = store.appending(path: "ACC-L/ORG-NEW")
    try! fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    Graft.forgetStalePairs(under: store, keeping: [(mine: elsewhere, theirs: moved)])
    check(Graft.loadMirrorState().pairs[Graft.pairKey(guest, mine)] != nil,
          "a pair this store only lends to is left to the profile that borrows through it")

    for name in ["Claude-Lent", "Claude-Lent-Src", "Claude-Lent-Guest"] {
        try? fm.removeItem(at: support.appending(path: name))
    }
    try? fm.removeItem(at: Graft.mirrorStateFile)
}

do {
    // Folding a stash back in is for a pair this can reason about. Two files
    // are one, and the live copy supersedes the stashed one; a directory
    // against a file is not, either way round, and guessing at it threw the
    // stashed one away.
    let profile = support.appending(path: "Claude-Odd-Stash")
    try? fm.removeItem(at: profile)
    try! fm.createDirectory(at: profile.appending(path: "claude_desktop_config.json"),
                            withIntermediateDirectories: true)
    let stash = profile.appending(path: ".claude_desktop_config.json.graft-own")
    try! "the profile's own".write(to: stash, atomically: true, encoding: .utf8)

    let source = support.appending(path: "Claude-Odd-Source")
    try? fm.removeItem(at: source)
    try! fm.createDirectory(at: source, withIntermediateDirectories: true)
    try! "the source's".write(to: source.appending(path: "claude_desktop_config.json"),
                              atomically: true, encoding: .utf8)
    Graft.relink(target: source.appending(path: "claude_desktop_config.json"),
                 at: profile.appending(path: "claude_desktop_config.json"))

    check((try? String(contentsOf: stash, encoding: .utf8)) == "the profile's own",
          "a stashed file against a live directory is left alone rather than guessed at")

    try? fm.removeItem(at: profile)
    try? fm.removeItem(at: source)
}


// MARK: - What the state report says

do {
    section("Reading the state of the stores")

    let login = support.appending(path: "claude.json")
    Graft.claudeConfigFileOverride = login
    defer { Graft.claudeConfigFileOverride = nil }

    // The command line keeps one login for the whole machine, and it is the
    // reason a chat typed into one profile turns up in another's sidebar.
    // Every report leads with it because every report is read by somebody who
    // has just watched that happen and concluded the profiles are syncing.
    let owner = "AAAAAAAA-0000-0000-0000-000000000001"
    let borrower = "BBBBBBBB-0000-0000-0000-000000000002"
    let org = "CCCCCCCC-0000-0000-0000-000000000003"
    try! JSONSerialization.data(withJSONObject: [
        "oauthAccount": ["accountUuid": owner, "organizationUuid": org],
    ]).write(to: login)

    check(Graft.commandLineLogin()?.account == owner,
          "the account every session on this machine is stamped with is read off the command line")

    let held = makeProfile("Report-Owner", account: owner, org: org, chats: ["r-1"])
    let other = makeProfile("Report-Borrower", account: borrower, org: org, chats: ["r-2"])

    let text = Graft.stateReportText(checkingRunning: false)
    check(text.contains("held by Report-Owner"),
          "and the report says which profile is holding it")
    check(text.contains("Report-Borrower is signed into BBBBBBBB"),
          "a profile signed into something else is named")
    check(text.contains("not two profiles syncing"),
          "and the report says outright that one shared login is not two profiles syncing")

    // The half-finished ungraft: a stash still holding what the profile owns
    // beside a folder holding almost nothing. Nothing was destroyed and
    // nothing looks wrong from inside the app, but the sidebar is short.
    let store = other.appending(path: "claude-code-sessions")
        .appending(path: borrower).appending(path: org)
    let stash = store.deletingLastPathComponent().appending(path: ".\(org).graft-own")
    try! fm.createDirectory(at: stash, withIntermediateDirectories: true)
    for chat in ["r-3", "r-4", "r-5"] {
        try! "{}".write(to: stash.appending(path: "local_\(chat).json"),
                        atomically: true, encoding: .utf8)
    }

    let short = Graft.stateReportText(checkingRunning: false)
    check(short.contains("3 stashed beside it"),
          "a stash beside a folder is counted rather than passed over")
    check(short.contains("the sidebar is short by 3"),
          "and a stash holding more than the folder reads as a graft undone without handing them back")

    // A device is a profile, so chats made under a previous one are shown as
    // coming from somewhere else however plainly they belong to the account.
    try! Data("QUFBQS1CQkJC".utf8).write(to: other.appending(path: "ant-did"))
    check(Graft.deviceIdentifier(of: other) == "AAAA-BBBB",
          "the device a profile registered as is read back from its own file")
    check(Graft.deviceIdentifier(of: held) == nil,
          "and a profile that has never registered one has none rather than a guess")

    try? fm.removeItem(at: held)
    try? fm.removeItem(at: other)
    try? fm.removeItem(at: login)
}

// MARK: - The log itself

do {
    section("Writing down what a pass did")

    try? fm.removeItem(at: Diagnostics.file)
    Diagnostics.who = "suite"
    Diagnostics.note("first", ["folder": support, "count": 2])
    Diagnostics.note("second", ["ok": true])

    let lines = ((try? String(contentsOf: Diagnostics.file, encoding: .utf8)) ?? "")
        .split(separator: "\n")
    check(lines.count == 2, "one line per event, so a log half-written by a killed pass still reads")

    let first = (try? JSONSerialization.jsonObject(with: Data(lines[0].utf8))) as? [String: Any]
    check(first?["event"] as? String == "first", "each line names its event")
    check(first?["who"] as? String == "suite",
          "and which process wrote it, since a launcher and the app run the same passes")
    check(first?["folder"] as? String == support.path,
          "a URL is written as its path rather than costing the whole line")

    // A field JSONSerialization refuses would otherwise take the event with
    // it, and the events worth having are the ones written mid-incident.
    Diagnostics.note("third", ["when": Date(), "what": URL(fileURLWithPath: "/tmp/x")])
    let all = ((try? String(contentsOf: Diagnostics.file, encoding: .utf8)) ?? "")
        .split(separator: "\n")
    check(all.count == 3, "an event carrying something unserialisable is still written")

    try? fm.removeItem(at: Diagnostics.file)
    Diagnostics.who = ProcessInfo.processInfo.processName
}

section("Pinned chats and sidebar order")
do {
    typealias Side = SidebarSync.Snapshot
    let old = Side(pins: ["local_a", "local_b"], order: ["local_a", "local_b"], sort: "recency")
    let unpinned = Side(pins: ["local_b"], order: ["local_b"], sort: "recency")
    let reordered = Side(pins: old.pins, order: old.order.reversed(), sort: "alpha", orderTime: 20)
    let first = SidebarSync.merge(unpinned, old, baseline: nil)
    check(Set(first.pins) == Set(old.pins), "the first sidebar sync keeps pins brought by either profile")
    check(SidebarSync.merge(unpinned, old, baseline: old).pins == ["local_b"],
          "unpinning in the borrower is carried to the source")
    check(SidebarSync.merge(old, unpinned, baseline: old).pins == ["local_b"],
          "unpinning in the source is carried to the borrower")
    let none = Side(pins: [], order: [], sort: "recency")
    check(SidebarSync.merge(none, old, baseline: old).pins.isEmpty,
          "unpinning the last chats does not restore them from the other profile")
    check(SidebarSync.merge(old, reordered, baseline: old).order == reordered.order,
          "a reordered pinned section follows the source")
    check(SidebarSync.merge(reordered, old, baseline: old).order == reordered.order,
          "a reordered pinned section follows the borrower")
    check(SidebarSync.merge(reordered, old, baseline: old).sort == "alpha",
          "changing the Code sort mode propagates back to the source")
    let other = Side(pins: ["local_a", "local_c"], order: ["local_c", "local_a"], sort: "created", orderTime: 30)
    let both = SidebarSync.merge(reordered, other, baseline: old)
    check(both.pins == ["local_a", "local_c"], "a concurrent new pin survives an unpin in the other profile")
    check(both.order == ["local_c", "local_a"], "concurrent reorders use the more recently saved order")
    check(both.sort == "created", "conflicting sort changes consistently prefer the chat source")
    check(SidebarSync.merge(both, both, baseline: both).sameChoices(as: both),
          "another sync does not change an agreed sidebar")
    check(old.restricted(to: ["local_b"]).order == ["local_b"],
          "a pair only considers chats shared by both profiles")
    check(SidebarSync.replaceShared(["remote", "local_a", "project", "local_b"],
          shared: ["local_a", "local_b"], wanted: ["local_b", "local_a"]) == ["remote", "local_b", "project", "local_a"],
          "reordering shared pins preserves the positions of unrelated sidebar entries")

    // The helper is a clone of all of Electron, made again for every Claude
    // update, and nothing ever took an old one away.
    do {
        let cache = root.appending(path: "sidebar-runtime-\(UUID().uuidString).noindex")
        let current = "0123456789abcdef0123", older = "fedcba9876543210fedc"
        let now = Date()
        for name in [current, older, ".build-fresh.noindex", ".build-stale.noindex", ".damaged-x.noindex", "Notes"] {
            try! fm.createDirectory(at: cache.appending(path: "\(name)/Sidebar.app"), withIntermediateDirectories: true)
        }
        try! fm.setAttributes([.creationDate: now.addingTimeInterval(-7200)],
                              ofItemAtPath: cache.appending(path: ".build-stale.noindex").path)
        SidebarSync.pruneHelperCache(cache, keeping: current, now: now)
        let left = Set((try? fm.contentsOfDirectory(atPath: cache.path)) ?? [])
        check(left.contains(current), "the helper this Claude needs is kept")
        check(!left.contains(older), "a helper built for an earlier Claude is removed")
        check(!left.contains(".build-stale.noindex"), "a staging folder abandoned over an hour ago is removed")
        check(left.contains(".build-fresh.noindex"), "a staging folder that may still be in use is left alone")
        check(!left.contains(".damaged-x.noindex"), "a damaged copy set aside is removed")
        check(left.contains("Notes"), "and nothing the cache did not make is touched")
        check((try? cache.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true,
              "the helper cache is left out of backups")

        let plist = cache.appending(path: "Notes/Info.plist")
        try! Data("a Claude".utf8).write(to: plist)
        let wanted = String(SidebarSync.helperHash(Data("a Claude".utf8)).prefix(20))
        try! fm.createDirectory(at: cache.appending(path: "\(wanted)/Sidebar.app"), withIntermediateDirectories: true)
        try! fm.createDirectory(at: cache.appending(path: older), withIntermediateDirectories: true)
        SidebarSync.clearOldHelpers(in: cache, builtFrom: plist)
        let cleared = Set((try? fm.contentsOfDirectory(atPath: cache.path)) ?? [])
        check(cleared.contains(wanted) && !cleared.contains(older) && !cleared.contains(current),
              "helpers for earlier Claudes go when a Claude is opened, with no helper having to be built first")
        try! fm.createDirectory(at: cache.appending(path: "\(current)/Sidebar.app"), withIntermediateDirectories: true)

        let destination = cache.appending(path: "\(current)/Sidebar.app")
        try! Data("half written".utf8).write(to: destination.appending(path: "leftover"))
        let fresh = cache.appending(path: ".build-new.noindex/Sidebar.app")
        try! fm.createDirectory(at: fresh, withIntermediateDirectories: true)
        try! Data("fresh".utf8).write(to: fresh.appending(path: "marker"))
        let installed: Bool
        do { try SidebarSync.installHelper(fresh, at: destination, cache: cache); installed = true } catch { installed = false }
        check(installed && Graft.exists(destination.appending(path: "marker"))
                && !Graft.exists(destination.appending(path: "leftover")),
              "a damaged cached helper is replaced by the fresh one rather than refusing the sync")
        SidebarSync.pruneHelperCache(cache, keeping: current, now: now)
        check(!((try? fm.contentsOfDirectory(atPath: cache.path)) ?? []).contains { $0.hasPrefix(".damaged-") },
              "and the copy it replaced is gone after the next prune")

        let backups = cache.appending(path: "backups")
        try! fm.createDirectory(at: backups, withIntermediateDirectories: true)
        for index in 0..<25 {
            let file = backups.appending(path: "backup-\(index).json")
            try! Data("{}".utf8).write(to: file)
            try! fm.setAttributes([.modificationDate: now.addingTimeInterval(Double(index - 25) * 60)], ofItemAtPath: file.path)
        }
        SidebarSync.pruneBackups(backups)
        let kept = Set((try? fm.contentsOfDirectory(atPath: backups.path)) ?? [])
        check(kept.count == SidebarSync.keptBackups && kept.contains("backup-24.json") && !kept.contains("backup-4.json"),
              "only the newest sidebar backups are kept")
        try? fm.removeItem(at: cache)
    }

    // A failed pass puts the settings file back as it was read, not as the
    // object it parsed to, and a pass that succeeds keeps its layout and mode.
    let helperScript = SidebarStorage.script
    check(helperScript.contains("atomicWrite(item.prefsPath, item.prefsText, item.prefsMode)")
            && !helperScript.contains("atomicJSON(item.prefsPath, item.prefs)"),
          "a desktop settings file rolled back is written back byte for byte")
    check(helperScript.contains("atomicWrite(item.prefsPath, preferencesText(item.prefsText, item.nextPrefs), item.prefsMode)"),
          "and one written forward keeps its indent and permissions")

    let previousSupport = Graft.applicationSupportOverride
    let isolated = root.appending(path: "sidebar-support")
    Graft.applicationSupportOverride = isolated
    defer { Graft.applicationSupportOverride = previousSupport; SidebarSync.storageOverride = nil; Graft.runningClaudesOverride = { [] } }
    let one = isolated.appending(path: "One"), two = isolated.appending(path: "Two")
    let a = one.appending(path: "claude-code-sessions/account-one/org-one")
    let b = two.appending(path: "claude-code-sessions/account-two/org-two")
    for (profile, folder, account) in [(one,a,"account-one"),(two,b,"account-two")] {
        try! fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try! JSONSerialization.data(withJSONObject: ["lastKnownAccountUuid":account]).write(to: profile.appending(path: "config.json"))
        for id in ["local_a", "local_b"] {
            try! JSONSerialization.data(withJSONObject: ["sessionId":id,"title":"Keep this title","isArchived":false])
                .write(to: folder.appending(path: id + ".json"))
        }
    }
    let key = Graft.pairKey(a,b)
    Graft.saveMirrorState(Graft.MirrorState(pairs: [key: [:]]))
    var disk = [one.path: none, two.path: old]
    disk[one.path]!.scope = "account-one/org-one"
    disk[two.path]!.scope = "account-two/org-two"
    var reads = 0, writes = 0
    var refuse = false
    SidebarSync.storageOverride = { profiles, changes, shared in
        if let changes {
            writes += 1
            if refuse { throw SidebarSync.Failure("test-write-failure") }
            for profile in profiles { disk[profile.path] = changes[profile.path] }
        } else { reads += 1 }
        return disk
    }
    Graft.runningClaudesOverride = { [two] }
    SidebarSync.synchronize(beforeOpening: one)
    check(reads == 0 && writes == 0, "an open linked profile prevents even opening its sidebar database")
    Graft.runningClaudesOverride = { [] }
    SidebarSync.synchronize(beforeOpening: one)
    check(writes == 1 && disk[one.path]!.sameChoices(as: old), "opening a closed shared profile synchronizes both sidebars")
    let record = try! JSONSerialization.jsonObject(with: Data(contentsOf: a.appending(path: "local_a.json"))) as! [String:Any]
    check(record["isStarred"] as? Bool == true && record["title"] as? String == "Keep this title"
          && record["isArchived"] as? Bool == false, "pin metadata changes without altering a chat's title or archive state")
    SidebarSync.synchronize(beforeOpening: two)
    check(writes == 1, "an unchanged sidebar does not rewrite either database")
    disk[one.path]!.pins = []; disk[one.path]!.order = []
    refuse = true
    let baseline = try! Data(contentsOf: isolated.appending(path: "ClaudeGraft/sidebar-sync.json"))
    SidebarSync.synchronize(beforeOpening: two)
    check((try! Data(contentsOf: isolated.appending(path: "ClaudeGraft/sidebar-sync.json"))) == baseline,
          "a failed storage write cannot advance the sidebar baseline")
    refuse = false
    SidebarSync.synchronize(beforeOpening: two)
    check(disk[two.path]!.pins.isEmpty, "the next opening retries an unpin after a failed write")
    disk[one.path]!.scope = "different-account/other-org"
    let before = writes
    SidebarSync.synchronize(beforeOpening: one)
    check(writes == before, "switching accounts cannot apply pins from the previous account's pair")
    Graft.saveMirrorState(Graft.MirrorState())
    let dropped = try! JSONSerialization.jsonObject(with: Data(contentsOf: isolated.appending(path: "ClaudeGraft/sidebar-sync.json"))) as! [String:Any]
    check((dropped["pairs"] as? [String:Any])?.isEmpty == true,
          "returning to independent histories forgets the old sidebar agreement")
    let beforeReads = reads
    SidebarSync.synchronize(beforeOpening: one)
    check(reads == beforeReads, "independent profiles never open the sidebar helper")
}

section("Weekly switch points and lender activity")

do {
    let login = Allowance(account: "Login", organization: "Personal")
    let single = Allowance.names(["main": login, "old": Allowance(account: "login")], forStorage: true)
    let split = Allowance.names(["main": login, "copy": Allowance(account: "LOGIN", organization: "personal"),
                                 "work": Allowance(account: "login", organization: "team")], forStorage: true)
    let key = single["main"]!
    check(single["old"] == key && split["copy"] == key && split["work"] != key,
          "a weekly target follows the allowance across aliases and adding another organization")
    let old = Data(#"{"lenders":{},"assignments":{}}"#.utf8)
    var sharing = try! JSONDecoder().decode(UsageSharing.self, from: old)
    check(sharing.weeklyTarget(for: key) == nil, "old settings keep the normal weekly limit")
    sharing.setWeeklyTarget(90, for: key)
    sharing.setWeeklyTarget(49, for: key)
    let saved = try! JSONEncoder().encode(sharing)
    sharing = try! JSONDecoder().decode(UsageSharing.self, from: saved)
    check(sharing.weeklyTarget(for: key) == 90 && sharing.weeklyTarget(for: split["work"]!) == nil,
          "a valid switch point survives a restart and a bad edit without affecting another allowance")
    sharing.setWeeklyTarget(99, for: key)
    check(sharing.weeklyTargets == nil, "99 removes the last override")

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let reading = PoolLimits(fiveHourPercent: 76, fiveHourReset: now + 60,
                             weekPercent: 90, weekReset: now + 600, observed: now)
    let own = PoolPolicy.Account(id: "own", limits: reading, usable: true, weeklyTarget: 90)
    var work = PoolPolicy.Account(id: "work", limits: reading, usable: true)
    func ranked(_ lender: PoolPolicy.Account, at date: Date) -> [String] {
        PoolPolicy.order(own: "own", accounts: [own, lender], prefer: ["own"], ownFirst: true, family: "opus", now: date)
    }
    check(ranked(work, at: now) == ["work", "own"] && ranked(work, at: now + 600) == ["own", "work"],
          "precisely at the target, another account goes first until the week resets")
    work.weeklyTarget = 50
    check(ranked(work, at: now) == ["own", "work"], "if all have reached their targets the usual order still works")
    work.weeklyTarget = nil
    work.limits?.models = ["opus": .init(used: 0.99, reset: now + 60)]
    check(ranked(work, at: now) == ["own"], "a target cannot revive a lender out of the model")
    work.limits?.models = nil
    work.limits?.fiveHour = 0.98
    check(ranked(work, at: now) == ["own"], "nor one out of its five hours")
    work.limits?.fiveHour = 0
    work.limits?.week = 0.99
    check(ranked(work, at: now) == ["own"], "nor one at the normal weekly limit")

    let finished = DispatchSemaphore(value: 0)
    let answers = OSAllocatedUnfairLock(initialState: [String]())
    Task.detached {
        let relay = PoolState()
        let members = [PoolMember(id: "own", name: "Own", identify: [], limits: reading, borrowsFrom: ["work"]),
                       PoolMember(id: "work", name: "Work", identify: [], token: "work", limits: reading, weeklyTarget: 90)]
        var config = PoolConfiguration(enabled: true, members: members, holders: ["chat": "work"], first: ["work"])
        await relay.configure(config, now: now)
        let held = await relay.plan(own: "own", session: "chat", pinned: false, now: now)
        await relay.observe("work", [("anthropic-ratelimit-unified-status", "rejected"),
                                     ("anthropic-ratelimit-unified-representative-claim", "seven_day_opus")], now: now + 1)
        await relay.observe("work", [("anthropic-ratelimit-unified-5h-utilization", "0.24")], now: now + 2)
        let partial = await relay.plan(own: "own", session: "chat", pinned: false, now: now + 2)
        config.members[0].weeklyTarget = 90
        config.members[1].weeklyTarget = nil
        await relay.configure(config, now: now)
        let bound = await relay.plan(own: "own", session: "unseen", pinned: false, bound: true, now: now)
        let fresh = await relay.plan(own: "own", session: "new", pinned: false, now: now)
        answers.withLock { $0 = [held, partial, bound, fresh].compactMap { $0.first?.member } }
        finished.signal()
    }
    check(finished.wait(timeout: .now() + 5) == .success && answers.withLock({ $0 }) == ["own", "own", "own", "work"],
          "a lender at its target still yields after partial headers, but unknown reasoning stays with its sender")

    var activity = AccountActivity()
    var reply = PoolMemberStatus(id: "work", limits: reading, served: 1, lastServed: now, tokenRefused: false)
    activity.record(reply)
    reply.lastServed = now - 30
    reply.limits?.week = 0.40
    reply.limits?.observed = now - 30
    activity.record(reply)
    let snapshot = try! JSONEncoder().encode(activity)
    let restored = try! JSONDecoder().decode(AccountActivity.self, from: snapshot)
    let first = restored.figures(live: nil, now: now), reset = restored.figures(live: nil, now: now + 60)
    check(restored.lastUsed == now && first?.fiveHour == 76 && first?.week == 90,
          "a lender's newest answer and figures survive older readings and a restart")
    check(reset?.fiveHour == 0 && reset?.fiveHourReset == nil && reset?.week == 90
            && restored.figures(live: nil, now: now + 600)?.week == 0,
          "each saved window clears at its own reset even without another answer")
    let live = Graft.Usage(fiveHour: nil, week: 93, organization: nil, sampled: now + 1)
    check(restored.figures(live: live, now: now + 2) == live,
          "a newer local reading wins and an account without a five-hour limit still has none")
    let rejected = [("anthropic-ratelimit-unified-status", "rejected")]
    reply.limits = PoolLimits.parse(rejected, now: now + 10)
    activity.record(reply)
    check(activity.limits?.week == 0.9 && activity.limits?.observed == now,
          "a refusal without figures does not replace a saved week with zero")
    let denial = PoolLimits.parse(rejected, now: now + 10, keeping: reading)
    check(denial?.refusedUntil == now + 70 && denial?.observed == now && denial?.weekReset == now + 600,
          "a status-only refusal keeps the original sample, reset and protection")
    let weekly = PoolLimits.parse([("anthropic-ratelimit-unified-7d-utilization", "0.94")],
                                  now: now + 1, keeping: reading)
    check(weekly?.fiveHour == 0.76 && weekly?.fiveHourReset == now + 60 && weekly?.weekReset == now + 600,
          "a weekly figure alone cannot erase the other window or a known reset")
    let undated = AccountActivity(lastUsed: now, limits: PoolLimits(
        fiveHourPercent: 98, fiveHourReset: nil, weekPercent: 82, weekReset: nil, observed: now))
    let tomorrow = undated.figures(live: nil, now: now + 86_400)
    check(tomorrow?.fiveHour == 0 && tomorrow?.week == 82
          && undated.figures(live: nil, now: now + 8 * 86_400) == nil && undated.lastUsed == now,
          "saved readings without reset dates age out by window without losing the last answer")
}

section("Compacting before another account answers")

do {
    let old = Data(#"{"lenders":{"main":["work"]},"assignments":{}}"#.utf8)
    var sharing = try! JSONDecoder().decode(UsageSharing.self, from: old)
    check(sharing.compactor == .off && sharing.compactor.model == nil,
          "a conversation moves whole until somebody chooses a model to compact it")
    for (writer, model) in [(PoolCompaction.Writer.haiku, "claude-haiku-5-5"), (.sonnet, "claude-sonnet-5-6")] {
        sharing.compactor = writer
        sharing = try! JSONDecoder().decode(UsageSharing.self, from: try! JSONEncoder().encode(sharing))
        check(sharing.compactor.model == model, "\(writer.rawValue), once chosen, stays chosen")
    }
    sharing.compactor = .off
    check(sharing.compactWith == nil && sharing.compactor.model == nil, "and turned off, no model is named to the relay")
    sharing.compactWith = "a later one"
    check(sharing.compactor == .off, "a choice this version does not know compacts nothing")

    let picture = #"{"messages":[{"role":"user","content":[{"type":"image","source":{"data":"\#(String(repeating: "A", count: 4000))"}},{"type":"text","text":"\#(String(repeating: "é", count: 400))"}]},{"role":"assistant","content":[{"type":"thinking","thinking":"","signature":"\#(String(repeating: "B", count: 4000))"}]}],"system":"\#(String(repeating: "C", count: 4000))"}"#
    let length = PoolCompaction.length(of: Data(picture.utf8))
    check((100..<120).contains(length), "a conversation's length is its text, not its pictures, its signatures or the system prompt (\(length))")
    check(PoolCompaction.length(of: Data("[1]".utf8)) == 0 && PoolCompaction.summaryRequest(Data("no".utf8), by: "m") == nil,
          "a body that is no request has no length and no summary")
    let asked = PoolCompaction.summaryRequest(Data(#"{"model":"a","max_tokens":5,"messages":[{"content":"a/b \u00e9 😀"}]}"#.utf8), by: "m")
    let read = asked.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    check(read?["model"] as? String == "m" && read?["max_tokens"] as? Int == 5 && read?["output_config"] == nil
            && ((read?["messages"] as? [[String: Any]])?.first?["content"] as? String) == "a/b é 😀",
          "a summary asked of another model keeps every character, and gains nothing it did not have")
}

section("A Claude whose own account is turned off")

do {
    let old = Data(#"{"lenders":{"main":["work"]},"assignments":{}}"#.utf8)
    var sharing = try! JSONDecoder().decode(UsageSharing.self, from: old)
    check(sharing.usesOwn("main") && sharing.usesOwn("cli"), "an account answers its own Claude until somebody turns it off")
    sharing.setUsesOwn(false, for: "main")
    sharing.setUsesOwn(false, for: "main")
    sharing = try! JSONDecoder().decode(UsageSharing.self, from: try! JSONEncoder().encode(sharing))
    check(sharing.ownOff == ["main"] && !sharing.usesOwn("main") && sharing.usesOwn("cli"),
          "turned off, it stays off through a restart, for that Claude alone")
    sharing.setLenders(["work", "other"], of: "main")
    check(!sharing.usesOwn("main"), "another account to draw on leaves it off")
    sharing.setLenders([], of: "main")
    check(sharing.usesOwn("main") && sharing.ownOff == nil && sharing.lenders["main"] == nil,
          "with nobody left to draw on, its own account answers again")

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func limits(hours: Double = 0.1, week: Double = 0.1, fable: Double? = nil) -> PoolLimits {
        PoolLimits(fiveHour: hours, fiveHourReset: now + 60, week: week, weekReset: now + 600, refusedUntil: nil,
                   observed: now, models: fable.map { ["fable": .init(used: $0, reset: now + 300)] })
    }
    let open = limits(), fullHours = limits(hours: 1), fullWeek = limits(week: 1), fullModel = limits(fable: 1)
    func account(_ id: String, _ limits: PoolLimits?, usable: Bool = true, shut: Bool = false) -> PoolPolicy.Account {
        PoolPolicy.Account(id: id, limits: limits, usable: usable, shut: shut)
    }
    func soonest(_ accounts: PoolPolicy.Account...) -> String? {
        PoolPolicy.soonest(accounts, family: "fable", now: now)
    }
    check(PoolPolicy.fullUntil(fullModel, family: "fable", now: now) == now + 300
            && PoolPolicy.fullUntil(fullModel, family: "opus", now: now) == nil,
          "an account out of one model has room for it again when that model's week resets")
    check(soonest(account("week", fullWeek), account("model", fullModel), account("hours", fullHours)) == "hours",
          "with every account full, the one with room again soonest is asked")
    check(soonest(account("hours", fullHours, usable: false), account("week", fullWeek)) == "week",
          "but never one whose login was refused")
    check(soonest(account("lacks", open, shut: true), account("week", fullWeek)) == "week"
            && soonest(account("lacks", open, shut: true)) == "lacks",
          "one that said no to this model alone is asked only when it is all there is")
    check(soonest(account("own", open, usable: false)) == nil, "and with no login left to lend, nobody is")

    let finished = DispatchSemaphore(value: 0)
    let answers = OSAllocatedUnfairLock(initialState: [String: [String]]())
    Task.detached {
        let relay = PoolState()
        func member(_ id: String, _ limits: PoolLimits? = nil, account: String? = nil, lends: Bool = true) -> PoolMember {
            PoolMember(id: id, name: id, account: account, identify: [], token: lends ? id : nil, limits: limits)
        }
        func planned(_ lenders: [PoolMember], off: Bool = true, session: String = "chat", pinned: Bool = false,
                     at time: Date) async -> [String] {
            var own = member("own", open, account: "mine")
            own.borrowsFrom = lenders.map(\.id)
            own.ownOff = off
            await relay.configure(PoolConfiguration(enabled: true, members: [own] + lenders, assignments: ["moved": "own"],
                                                    holders: ["held": "own"], first: ["own"], ownFirst: true), now: time)
            return await relay.plan(own: "own", session: session, pinned: pinned, bound: session == "held", now: time)
                .map { ($0.member ?? "nobody") + ($0.token == nil ? " as sent" : "") }
        }
        func dated(_ limits: PoolLimits, _ time: Date) -> PoolLimits {
            var limits = limits
            limits.observed = time
            return limits
        }
        var result = [String: [String]]()
        result["new"] = await planned([member("work"), member("other")], at: now)
        result["moved"] = await planned([member("work"), member("other")], session: "moved", at: now)
        result["held"] = await planned([member("work"), member("other")], session: "held", at: now)
        result["pinned"] = await planned([member("work")], pinned: true, at: now)
        result["one full"] = await planned([member("work", dated(fullWeek, now + 1)), member("other")], at: now + 1)
        result["all full"] = await planned([member("work", dated(fullWeek, now + 2)), member("other", dated(fullHours, now + 2))],
                                           at: now + 2)
        result["no login"] = await planned([member("work", lends: false)], at: now + 3)
        result["same account"] = await planned([member("twin", account: "mine")], at: now + 4)
        result["alone"] = await planned([], at: now + 5)
        result["on again"] = await planned([member("third")], off: false, at: now + 6)
        answers.withLock { $0 = result }
        finished.signal()
    }
    check(finished.wait(timeout: .now() + 5) == .success, "the relay plans for an account turned off")
    let plans = answers.withLock { $0 }
    check(plans["new"]?.sorted() == ["other", "work"] && plans["moved"]?.sorted() == ["other", "work"]
            && plans["held"]?.sorted() == ["other", "work"],
          "it is left out of every plan, whatever the order, a choice for the conversation or its last answer say")
    check(plans["pinned"] == ["own as sent"], "a request no other account can take still goes to it")
    check(plans["one full"] == ["other"] && plans["all full"] == ["other"],
          "it does not stand in for a full account, and with all of them full only the soonest is asked")
    check(plans["no login"] == [] && plans["same account"] == [],
          "with no other account able to answer, the plan is empty rather than its own")
    check(plans["alone"] == ["own as sent"], "a Claude that draws on nobody goes on as before")
    check(plans["on again"] == ["own as sent", "third", "own as sent"], "and turned on again, it is asked in its place")

    let previous = Graft.applicationSupportOverride
    Graft.applicationSupportOverride = root.appending(path: "own-account-off")
    defer { Graft.applicationSupportOverride = previous }
    let pool = UsagePoolController()
    let main = UsagePoolController.mainKey
    pool.setUsesOwn(false, for: main)
    check(pool.usesOwn(main) && pool.sharing.ownOff == nil, "a Claude that draws on nobody has no account to turn off")
    pool.addLender("second", to: main)
    pool.assign("s1", to: main)
    pool.startNext(in: main, on: main)
    check(pool.choices(in: main) == [main, "second"] && pool.choice(for: "s1", in: main)?.to == main
            && pool.nextConversation(in: main)?.chosen == main,
          "its own account is one a conversation can be given")
    pool.setUsesOwn(false, for: main)
    check(!UsagePoolController().usesOwn(main) && pool.usesOwn(UsagePoolController.commandLineKey),
          "turning it off is kept between launches, for that Claude alone")
    check(pool.choices(in: main) == ["second"] && pool.members(of: main) == [main, "second"],
          "no conversation can be given to it, though it is still whose Claude this is")
    check(pool.choice(for: "s1", in: main) == nil && pool.next(in: main) == nil && pool.nextConversation(in: main) == nil,
          "a conversation given to it earlier goes by the order, and so does the next one")
    pool.addLender("third", to: main)
    check(pool.nextConversation(in: main)?.choices == ["second", "third"],
          "with two accounts left the next conversation can still be given to either")
    check(!pool.nobodyAnswers(main), "accounts not known to be unable to answer raise no alarm")
    pool.removeLender("third", from: main)
    pool.learnAccounts([main: Allowance(account: "same"), "second": Allowance(account: "same")])
    check(pool.nobodyAnswers(main), "left with nothing but the same account under another name, it says nobody can answer")
    pool.setUsesOwn(true, for: main)
    check(!pool.nobodyAnswers(main) && pool.choice(for: "s1", in: main)?.to == main,
          "turned on again, a conversation given to it goes back to it")
    pool.setUsesOwn(false, for: main)
    pool.removeLender("second", from: main)
    check(pool.usesOwn(main) && UsagePoolController().sharing.ownOff == nil,
          "taking away the last account it draws on turns it on again")
}

// MARK: - Usage pool

section("Usage pool")

do {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let hour: TimeInterval = 60 * 60
    let day = 24 * hour
    let prefix = "anthropic-ratelimit-unified-"
    func stamp(_ offset: TimeInterval) -> String { String(Int(now.timeIntervalSince1970 + offset)) }

    let read = PoolLimits.parse([
        (prefix + "5h-utilization", "0.42"), (prefix + "5h-reset", stamp(2 * hour)),
        (prefix + "7d-utilization", "0.9"), (prefix + "7d-reset", stamp(3 * day)),
        (prefix + "status", "allowed"),
    ], now: now)
    check(read?.fiveHour == 0.42 && read?.week == 0.9,
          "an answer's headers give the account's two windows as fractions")
    check(read?.weekReset == now.addingTimeInterval(3 * day) && read?.fiveHourReset == now.addingTimeInterval(2 * hour),
          "and when each resets, in seconds since 1970")
    check(read != nil && read?.refusedUntil == nil, "an allowed answer leaves the account open")
    check(PoolLimits.parse([(prefix + "status", "rejected")], now: now)?.refusedUntil == now.addingTimeInterval(60),
          "a refusal that names no reset closes the account for a minute")
    check(PoolLimits.parse([("content-type", "application/json")], now: now) == nil,
          "an answer that never reached the model teaches nothing about the account")
    check(PoolLimits.parse([("Anthropic-RateLimit-Unified-5h-Utilization", "0.5")], now: now)?.fiveHour == 0.5,
          "header names are matched whatever their case")
    check(["nan", "inf", "-1", "1e100"].allSatisfy {
        PoolLimits.parse([(prefix + "5h-utilization", $0)], now: now) == nil
            && PoolLimits.retryDelay($0) == nil
    }, "out-of-range headers cannot set an unusable delay or a percentage too large to display")
    check(PoolLimits.parse([(prefix + "status", "rejected"), (prefix + "reset", "-inf")], now: now)?.refusedUntil == now + 60,
          "a refusal with an unreadable reset still waits a minute")
    check(PoolPolicy.nextWeekReset(now - 14 * day, now: now) == now + 7 * day
            && PoolPolicy.nextWeekReset(Date(timeIntervalSince1970: -.infinity), now: now) == nil,
          "a weekly reset that falls exactly now advances a week and an invalid date is ignored")
    let percent = PoolLimits(fiveHourPercent: 34, fiveHourReset: nil, weekPercent: 71, weekReset: nil, observed: now)
    check(abs(percent.fiveHour - 0.34) < 1e-9 && abs(percent.week - 0.71) < 1e-9,
          "the usage endpoint's percentages become the same fractions")

    func limits(five: Double = 0.1, fiveReset: TimeInterval? = nil, week: Double = 0.1,
                weekReset: TimeInterval?, refused: TimeInterval? = nil) -> PoolLimits {
        PoolLimits(fiveHour: five, fiveHourReset: fiveReset.map { now + $0 }, week: week,
                   weekReset: weekReset.map { now + $0 }, refusedUntil: refused.map { now + $0 },
                   observed: now)
    }
    func order(_ accounts: [PoolPolicy.Account], prefer: [String] = []) -> [String] {
        PoolPolicy.order(own: "own", accounts: accounts, prefer: prefer, now: now)
    }
    let soon = PoolPolicy.Account(id: "soon", limits: limits(weekReset: day), usable: true)
    let later = PoolPolicy.Account(id: "later", limits: limits(weekReset: 5 * day), usable: true)
    let own = PoolPolicy.Account(id: "own", limits: limits(weekReset: 3 * day), usable: true)
    check(order([later, own, soon]) == ["soon", "own", "later"],
          "the account whose week resets soonest is asked first, its own included")
    let spent = PoolPolicy.Account(id: "soon", limits: limits(five: 0.99, fiveReset: 2 * hour, weekReset: day),
                                   usable: true)
    check(order([later, own, spent]) == ["own", "later"],
          "an account with its five hours spent is passed over until they reset")
    let rolled = PoolPolicy.Account(id: "soon", limits: limits(five: 0.99, fiveReset: -hour, weekReset: day),
                                    usable: true)
    check(order([later, own, rolled]).first == "soon",
          "and is back at the front once the window it spent has reset")
    let weekGone = PoolPolicy.Account(id: "soon", limits: limits(week: 1, weekReset: day), usable: true)
    check(!order([own, weekGone]).contains("soon"), "a spent week is passed over too")
    let refusing = PoolPolicy.Account(id: "soon", limits: limits(weekReset: day, refused: 30 * 60), usable: true)
    check(!order([own, refusing]).contains("soon"),
          "an account the service refused is left alone until the time it named")
    let unheard = PoolPolicy.Account(id: "unheard", limits: nil, usable: true)
    check(order([unheard, later]) == ["later", "unheard", "own"],
          "an account nobody has heard from goes after every one with a known reset")
    check(order([PoolPolicy.Account(id: "other", limits: nil, usable: true),
                 PoolPolicy.Account(id: "own", limits: nil, usable: true)]) == ["own", "other"],
          "with nothing known about anyone, a request stays with the account that sent it")
    check(order([own, PoolPolicy.Account(id: "soon", limits: limits(weekReset: day), usable: false)]) == ["own"],
          "an account whose login cannot be used lends nothing")
    let fullOwn = PoolPolicy.Account(id: "own", limits: limits(five: 1, fiveReset: hour, weekReset: 3 * day),
                                     usable: true)
    check(order([fullOwn, later]) == ["later", "own"],
          "a sender with no room of its own is still the last resort, so the service decides")
    func held(by holder: String?, moved assigned: String? = nil, bound: Bool = false) -> [String] {
        PoolPolicy.preferred(assigned: assigned, holder: holder, bound: bound, own: "own")
    }
    check(order([later, own, soon], prefer: held(by: "later")).first == "later",
          "a conversation stays on the account that answered it last, whatever its model and however long it sat")
    check(order([own, spent, later], prefer: held(by: "soon")).first == "own",
          "but not on one that has since run out of room")
    check(order([later, own, soon], prefer: held(by: "later", moved: "own")) == ["own", "later", "soon"],
          "a conversation moved by hand goes where it was put, ahead of where it was answered")
    check(held(by: nil, bound: true) == ["own"] && held(by: "later", bound: true) == ["later"],
          "a request only its writer can read stays with its sender when nobody is known to have answered it")
    check(held(by: nil).isEmpty && order([later, own, soon], prefer: held(by: nil)).first == "soon",
          "and a new conversation goes where the ranking says")

    do {
        let finished = DispatchSemaphore(value: 0)
        let answers = OSAllocatedUnfairLock(initialState: [String: String]())
        Task.detached {
            let relay = PoolState()
            let members = [PoolMember(id: "own", name: "Own", identify: [], borrowsFrom: ["work", "other"]),
                           PoolMember(id: "work", name: "Work", identify: [], token: "work"),
                           PoolMember(id: "other", name: "Other", identify: [], token: "other")]
            var config = PoolConfiguration(enabled: true, members: members, first: ["work", "other", "own"])
            func first(_ session: String = "chat", after seconds: TimeInterval, pinned: Bool = false) async -> String? {
                await relay.plan(own: "own", session: session, pinned: pinned, bound: true,
                                 now: now + seconds).first?.member
            }
            var result = [String: String]()
            await relay.configure(config, now: now)
            await relay.served(by: "other", from: "own", session: "chat", status: 200,
                               passedOver: [], model: nil, now: now)
            result["default"] = await first(after: 1)
            config.returnToPreferred = true
            await relay.configure(config, now: now + 2)
            await relay.apply(.exhausted(until: now + 60), to: "work", now: now + 2)
            result["full"] = await first(after: 59)
            result["reset"] = await first(after: 61)
            result["pinned"] = await first(after: 61, pinned: true)
            result["unknown"] = await first("unknown", after: 61)
            await relay.served(by: "other", from: "other", session: "mirrored", status: 200,
                               passedOver: [], model: nil, now: now + 61)
            result["mirrored"] = await first("mirrored", after: 61)
            await relay.learn(launchers: ["chat"], of: "side")
            result["side"] = await first("side", after: 61)
            config.assignments = ["chat": "own"]
            await relay.configure(config, now: now + 62)
            result["chosen"] = await first(after: 62)
            config.assignments = nil
            config.first = nil
            await relay.configure(config, now: now + 63)
            result["weekly"] = await first(after: 63)
            answers.withLock { $0 = result }
            finished.signal()
        }
        check(finished.wait(timeout: .now() + 5) == .success, "the relay answers across a reset")
        let result = answers.withLock { $0 }
        check(result["default"] == "other" && result["weekly"] == "other",
              "only an explicit order with return turned on can displace the last answer")
        check(result["mirrored"] == "other", "a different sender's last answer does not trigger automatic return")
        check(result["full"] == "other" && result["reset"] == "work" && result["chosen"] == "own",
              "return waits for room and never outranks a choice for the conversation")
        check(result["pinned"] == "own" && result["unknown"] == "own" && result["side"] == "other",
              "return leaves sender-only requests, unknown reasoning and the start of a side chat alone")
    }

    // A side chat's transcript: its conversation's lines, then its own.
    do {
        let sideChat = "5f0c2a8e-3b1d-4c6f-9a7e-2d4b6c8e0f1a", asked = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
        let before = "7e6d5c4b-3a29-4180-9f8e-7d6c5b4a3928"
        func came(_ session: String, _ entries: [[String: String]]) -> String {
            let line: [String: Any] = ["v": 1, "sessionId": session,
                                       "sessions": entries.map { $0.merging(["type": "claude_code_session"]) { old, _ in old } }]
            let rest = String(decoding: try! JSONSerialization.data(withJSONObject: line, options: .sortedKeys), as: UTF8.self)
            return #"{"type":"derived-from","# + rest.dropFirst()
        }
        let itsOwn = came(sideChat, [["id": asked, "via": "compact"], ["id": asked, "via": "fork"],
                                     ["id": asked, "via": "launch", "started": sideChat],
                                     ["id": before, "via": "launch", "started": sideChat]])
        let copied = came(asked, [["id": before, "via": "fork"], ["id": asked, "via": "compact"]])
        let quoted = #"{"type":"user","message":{"role":"user","content":"\n{\"type\":\"derived-from\",\"sessionId\":\""#
            + sideChat + #"\"}"},"sessionId":""# + sideChat + #""}"#
        func launched(_ session: String, _ lines: [String]) -> [String] {
            PoolLineage.launchers(of: session, transcript: Data(lines.joined(separator: "\n").utf8))
        }
        check(launched(sideChat, [copied, itsOwn, quoted]) == [asked, before],
              "a side chat's transcript names the conversation it was asked beside, and what that one came from after it")
        check(launched(sideChat, [copied, quoted]).isEmpty && launched(asked, [copied, itsOwn]).isEmpty,
              "a line copied in with the conversation, or quoted in a message, says nothing of who started a session")
        let lineage = Graft.claudeProjects.appending(path: "-Users-test-lineage")
        try! fm.createDirectory(at: lineage, withIntermediateDirectories: true)
        try! Data(([copied, itsOwn].joined(separator: "\n") + "\n").utf8)
            .write(to: lineage.appending(path: "\(sideChat).jsonl"))
        check(PoolLineage.launchers(of: sideChat) == [asked, before] && PoolLineage.launchers(of: asked).isEmpty
                && PoolLineage.launchers(of: "../\(sideChat)").isEmpty,
              "it is read from the transcript filed under the session's own id, and nothing is read for an id that is not one")
        let fork = "c1d2e3f4-a5b6-4c7d-8e9f-0a1b2c3d4e5f"
        let turn = #"{"type":"user","message":{"role":"user","content":""# + String(repeating: "x", count: 64 * 1024) + #""}}"#
        let long = [came(fork, [["id": asked, "via": "fork"], ["id": asked, "via": "launch", "started": fork]])]
            + Array(repeating: turn, count: Int(PoolLineage.reach) / (64 * 1024) + 8)
        try! Data((long.joined(separator: "\n") + "\n").utf8).write(to: lineage.appending(path: "\(fork).jsonl"))
        check(PoolLineage.launchers(of: fork) == [asked],
              "a fork's line is written first, and is still found with more of the conversation after it than is read back")
    }
    func home(_ accounts: [PoolPolicy.Account], prefer: [String] = [], first: [String] = []) -> [String] {
        PoolPolicy.order(own: "own", accounts: accounts, prefer: prefer, first: first, ownFirst: true, now: now)
    }
    check(home([later, own, soon]) == ["own", "soon", "later"],
          "told to begin at home, a new conversation starts on its sender's account whatever the resets say")
    check(home([later, own, soon], first: ["later"]) == ["own", "later", "soon"],
          "and whatever order somebody set, which is where it goes once its own account is spent")
    check(home([fullOwn, later, soon]) == ["soon", "later", "own"],
          "a sender with no room of its own begins by the order as before")
    check(home([later, own, soon], prefer: held(by: "later")).first == "later",
          "a conversation another account has answered stays there, though its sender has room again")
    check(home([later, own, soon], prefer: held(by: nil, moved: "soon")) == ["soon", "own", "later"],
          "and one moved by hand still goes where it was put")
    func ranked(_ accounts: [PoolPolicy.Account], first: [String] = [], family: String? = nil) -> [String] {
        PoolPolicy.order(own: "own", accounts: accounts, first: first, family: family, now: now)
    }
    check(ranked([later, own, soon], first: ["later"]) == ["later", "soon", "own"],
          "an account somebody put first is used before the ones whose weeks reset sooner")
    check(ranked([later, own, soon], first: ["own", "later"]) == ["own", "later", "soon"],
          "the order given is kept among the accounts it names, and the rest follow by their resets")
    check(ranked([later, own, spent], first: ["soon"]) == ["own", "later"],
          "an account put first with no room left is passed over like any other")
    var fableSpent = soon
    fableSpent.limits?.models = ["fable": PoolLimits.Window(used: 1, reset: now + 2 * day)]
    check(ranked([later, own, fableSpent], first: ["soon"], family: "fable") == ["own", "later"]
            && ranked([later, own, fableSpent], first: ["soon"], family: "opus").first == "soon",
          "an account put first and out of one model is skipped for that model and still first for the others")
    var fableBack = soon
    fableBack.limits?.models = ["fable": PoolLimits.Window(used: 1, reset: now - hour)]
    check(ranked([own, fableBack], family: "fable").first == "soon",
          "a week of one model that has reset counts as empty")
    var lacking = soon
    lacking.shut = true
    check(ranked([own, lacking, later]) == ["own", "later"],
          "an account that refused the model being asked for is left out for it")
    check(PoolRequest.family(of: "claude-opus-5-5") == "opus" && PoolRequest.family(of: "claude-fable-5-2[1m]") == "fable"
            && PoolRequest.family(of: "claude-3-5-sonnet-20241022") == "sonnet" && PoolRequest.family(of: nil) == nil,
          "a model's family is its name without the version, wherever the name sits")
    let oneModel = [(prefix + "status", "rejected"), (prefix + "reset", stamp(hour)),
                    (prefix + "representative-claim", "seven_day_overage_included")]
    check(PoolPolicy.outcome(status: 429, headers: oneModel, borrowed: true, now: now) == .modelExhausted(until: now + hour),
          "a refusal naming a limit that counts one model closes the account for that model alone")
    check(PoolLimits.parse(oneModel, now: now).map { $0.refusedUntil == nil } == true
            && PoolLimits.parse([(prefix + "status", "rejected"), (prefix + "reset", stamp(hour)),
                                 (prefix + "representative-claim", "seven_day")], now: now)?.refusedUntil == now + hour,
          "and leaves it open to every other, where a refusal for the whole week closes it")
    check(PoolPolicy.nextWeekReset(now - day, now: now) == now + 6 * day,
          "a weekly reset that has passed is followed by one a week later")

    check(PoolPolicy.outcome(status: 429, headers: [("retry-after", "30")], borrowed: true, now: now)
            == .exhausted(until: now + 30),
          "a refusal for lack of room moves on, for as long as the service asked")
    check(PoolPolicy.outcome(status: 429, headers: [(prefix + "status", "rejected"), (prefix + "reset", stamp(hour))],
                             borrowed: false, now: now) == .exhausted(until: now + hour),
          "or until the reset it named")
    check(PoolRequest.wantsCredits(Data(#"{"type":"error","error":{"type":"rate_limit_error","details":{"error_code":"credits_required"}}}"#.utf8))
            && PoolRequest.wantsCredits(Data(#"{"error":{"message":"Usage credits are required for this model."}}"#.utf8)),
          "a refusal for a model the plan sells apart is known by its code or its words")
    check(!PoolRequest.wantsCredits(Data(#"{"type":"error","error":{"type":"rate_limit_error","message":"Too many requests."}}"#.utf8))
            && !PoolRequest.wantsCredits(Data()),
          "and a busy service's refusal, or one that cannot be read, is not taken for it")
    check(PoolPolicy.outcome(status: 401, headers: [], borrowed: true, now: now) == .loginRefused,
          "a borrowed login that is refused is not lent again")
    check(PoolPolicy.outcome(status: 401, headers: [], borrowed: false, now: now) == .deliver,
          "a sender's own refusal reaches it untouched")
    check([400, 403, 404].allSatisfy {
              PoolPolicy.outcome(status: $0, headers: [], borrowed: true, now: now) == .refusedForAccount },
          "a request another account cannot serve goes back to the one it came from")
    check([400, 403, 404].allSatisfy {
              PoolPolicy.outcome(status: $0, headers: [], borrowed: false, now: now) == .deliver },
          "and on that account it is delivered as the service answered it")
    check([200, 500, 529].allSatisfy {
              PoolPolicy.outcome(status: $0, headers: [], borrowed: true, now: now) == .deliver },
          "an answer, or a service that is down for everyone, is passed straight back")

    check(PoolRequest.isInference(method: "POST", target: "/v1/messages?beta=true"),
          "a message to the model is the request worth moving")
    check(!PoolRequest.isInference(method: "POST", target: "/v1/messages/count_tokens?beta=true"),
          "counting tokens is not")
    check(!PoolRequest.isInference(method: "GET", target: "/v1/messages"), "nor is anything but a POST")
    check(!PoolRequest.isInference(method: "POST", target: "/api/oauth/profile"),
          "nor anything under the account's own API")
    let upload = Data(#"{"model":"claude-x","messages":[{"content":[{"type":"document","source":{"type":"file","file_id":"file_1"}}]}]}"#.utf8)
    check(PoolRequest.mustStayWithSender(body: upload, contentEncoding: nil),
          "a request naming an uploaded file stays with the account holding the file")
    let artifact = Data(#"{"model":"claude-x","messages":[{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"artifact","input":{"container":"{\"kind\":\"project\",\"id\":\"p1\"}"}}]}]}"#.utf8)
    check(!PoolRequest.mustStayWithSender(body: artifact, contentEncoding: nil),
          "an artifact tool's container argument does not pin inference to its account")
    check(PoolRequest.mustStayWithSender(body: Data(#"{"container":{"id":"c1"},"messages":[]}"#.utf8), contentEncoding: nil),
          "the API's real container still stays with its account")
    check(PoolRequest.mustStayWithSender(body: Data(#"{"container":"c1","messages":[]}"#.utf8), contentEncoding: nil),
          "and so does one named by its id alone")
    let artifactObject = Data(#"{"model":"claude-x","messages":[{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"artifact","input":{"container":{"id":"p1","kind":"project"}}}]}]}"#.utf8)
    check(!PoolRequest.mustStayWithSender(body: artifactObject, contentEncoding: nil),
          "an artifact argument written as an object with an id pins nothing either")
    check(PoolRequest.mustStayWithSender(body: Data(#"{"model":"claude-x","messages":["#.utf8), contentEncoding: nil),
          "a body that cannot be read cannot be shown to refer to nothing, so it stays")
    let quoted = Data(#"{"messages":[{"content":"what is \"file_id\": for"}]}"#.utf8)
    check(!PoolRequest.mustStayWithSender(body: quoted, contentEncoding: nil),
          "the same key quoted inside a prompt pins nothing")
    check(PoolRequest.mustStayWithSender(body: quoted, contentEncoding: "gzip"),
          "a compressed body cannot be read, so it is not moved")
    check(!PoolRequest.mustStayWithSender(body: quoted, contentEncoding: "identity"),
          "an uncompressed one can be")
    let reasoned = Data(#"{"model":"claude-sonnet-5-5","messages":[{"role":"assistant","content":[{"type":"thinking","thinking":"…","signature":"x"}]}]}"#.utf8)
    check(PoolRequest.carriesBoundReasoning(body: reasoned),
          "a conversation carrying reasoning back is held to the account that wrote it")
    check(PoolRequest.carriesBoundReasoning(body: Data(#"{"model":"claude-haiku-5-5","messages":[{"content":[{"type":"redacted_thinking","data":"x"}]}]}"#.utf8)),
          "and so is one carrying reasoning the service wrote out of sight")
    check(!PoolRequest.carriesBoundReasoning(body: Data(#"{"model":"claude-sonnet-5-5","thinking":{"type":"adaptive"},"messages":[{"role":"user","content":"hi"}]}"#.utf8)),
          "a new conversation asking to reason has none yet to lose, so it may go anywhere")
    check(!PoolRequest.carriesBoundReasoning(body: Data(#"{"model":"claude-sonnet-5-5","messages":[{"content":"what does \"type\":\"thinking\" mean"}]}"#.utf8)),
          "the words quoted inside a prompt hold nothing")
    check(!PoolRequest.carriesBoundReasoning(body: Data(String(decoding: reasoned, as: UTF8.self)
              .replacingOccurrences(of: "claude-sonnet-5-5", with: "claude-opus-5-5[1m]").utf8)),
          "a model whose reasoning was seen surviving the move is routed as before")
    check(PoolRequest.carriesBoundReasoning(body: Data(String(decoding: reasoned, as: UTF8.self)
              .replacingOccurrences(of: "claude-sonnet-5-5", with: "claude-next-1").utf8)),
          "while one nobody has measured is taken to be bound")
    check(PoolRequest.model(in: upload) == "claude-x", "the model is read off the request for the record")
    check(PoolRequest.bearer(in: [("authorization", "Bearer abc ")]) == "abc",
          "the bearer is found whatever the field's case")
    check(PoolRequest.bearer(in: [("Authorization", "Basic abc")]) == nil, "and only a bearer counts")

    let sent = HTTPHead.parse(Data("""
        POST /v1/messages?beta=true HTTP/1.1\r
        Host: api.anthropic.com\r
        Content-Length: 12\r
        Connection: keep-alive, x-hop\r
        X-Hop: 1\r
        Authorization: Bearer mine\r
        X-Claude-Code-Session-Id: s1\r
        \r

        """.utf8))
    check(sent?.requestBody == .length(12), "a request's length is read from its head")
    check(HTTPHead.parse(Data("POST / HTTP/1.1\r\nContent-Length: 3\r\nContent-Length: 4\r\n\r\n".utf8))?
            .requestBody == nil,
          "two lengths that disagree are refused rather than guessed between")
    check(HTTPHead.parse(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8))?.requestBody
            == .chunked,
          "a chunked request is read as chunks")
    check(HTTPHead.parse(Data("GET /ws HTTP/1.1\r\nConnection: keep-alive, Upgrade\r\nUpgrade: websocket\r\n\r\n".utf8))?
            .asksToUpgrade == true,
          "a request for a socket is known as one, so the relay passes it on rather than rebuilding it")
    check(HTTPHead.parse(Data("GET /ws HTTP/1.1\r\nUpgrade: websocket\r\n\r\n".utf8))?.asksToUpgrade == false,
          "while an Upgrade the connection does not name asks for nothing a server would honour")
    let stream = HTTPHead.parse(Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n".utf8))
    check(stream?.responseBody(to: "POST") == .untilClose,
          "a stream with neither a length nor chunks runs until the connection closes")
    check(stream?.responseBody(to: "HEAD") == HTTPBody.none, "an answer to HEAD has no body whatever it says")
    check(HTTPHead.parse(Data("HTTP/1.1 204 No Content\r\nContent-Length: 10\r\n\r\n".utf8))?
            .responseBody(to: "POST") == HTTPBody.none,
          "and neither has a 204")
    if let sent {
        let lent = String(decoding: HTTPMessage.request(sent, body: Data("hello".utf8),
                                                        authorization: "Bearer theirs"), as: UTF8.self)
        check(lent.contains("Authorization: Bearer theirs\r\n") && !lent.contains("mine"),
              "a lent request carries the lender's token and not the sender's")
        check(lent.contains("X-Claude-Code-Session-Id: s1\r\n"), "every end-to-end field goes on as it came")
        check(!lent.lowercased().contains("x-hop") && !lent.lowercased().contains("connection:"),
              "the hop's own fields, and any it names, do not")
        check(lent.contains("Content-Length: 5\r\n") && lent.hasSuffix("\r\n\r\nhello"),
              "the body goes whole, with a length of its own")
        let kept = String(decoding: HTTPMessage.request(sent, body: Data("hello".utf8), authorization: nil),
                          as: UTF8.self)
        check(kept.contains("Authorization: Bearer mine\r\n"), "a request kept by its sender keeps its own token")
    }

    let wire = Data("5\r\nhello\r\n6;x=1\r\n world\r\n0\r\nTrailer: y\r\n\r\nNEXT".utf8)
    var framing = ChunkedFraming()
    var payload: Data? = Data()
    var used = 0
    var malformed = false
    for byte in wire where !framing.isDone {
        do { used += try framing.consume(Data([byte]), collecting: &payload) } catch { malformed = true; break }
    }
    check(!malformed && framing.isDone && payload == Data("hello world".utf8),
          "a chunked body is read whole however its bytes arrive")
    check(used == wire.count - 4, "and nothing after its end is taken from the next message")
    var broken = ChunkedFraming()
    var ignored: Data?
    check((try? broken.consume(Data("zz\r\n".utf8), collecting: &ignored)) == nil, "a chunk size that is not hex is refused")
    var longLine = ChunkedFraming()
    let extensionLine = Data(("0;" + String(repeating: "a", count: 16384) + "\r\n").utf8)
    check((try? longLine.consume(extensionLine, collecting: &ignored)) == nil,
          "a chunk line has the same size limit when it arrives in one read")

    let member = PoolMember(id: "main", name: "Claude", identify: [UsagePool.digest("token")], token: "token",
                            limits: percent)
    let command = PoolCommand(configure: PoolConfiguration(enabled: true, members: [member], ownFirst: true))
    let delivered = (try? JSONEncoder().encode(command))
        .flatMap { try? JSONDecoder().decode(PoolCommand.self, from: $0) }
    check(delivered?.configure == command.configure, "the pool reaches the relay exactly as Graft described it")

    // Replacing a relay. A relay holds the logins it was last given, and a new
    // one knows none until it is told, so only a Graft that can tell it
    // everything replaces one.
    func relayAnswering(_ line: String) -> String {
        let path = NSTemporaryDirectory() + "graft-\(getpid())-\(UUID().uuidString.prefix(6)).sock"
        unlink(path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = PoolSocket.unixAddress(path)!
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        listen(listener, 1)
        DispatchQueue.global().async {
            let client = accept(listener, nil, nil)
            _ = PoolSocket.readLine(client, limit: 1 << 20)
            _ = PoolSocket.writeAll(client, Data((line + "\n").utf8))
            close(client)
            close(listener)
            unlink(path)
        }
        return path
    }
    let today = PoolStatus(binary: "today", pid: 1, started: Date(), enabled: true, configured: true,
                           members: [], recent: [], sessions: [], openExchanges: 0)
    let todayLine = String(decoding: try! JSONEncoder().encode(today), as: UTF8.self)
    check(UsagePoolController.ask(PoolCommand(), at: relayAnswering(todayLine)).reply == .running(binary: "today"),
          "a relay that answers in this release's shape is known by its binary")
    // A release that dropped fields this one requires: no sessions, no count
    // of open exchanges.
    let older = #"{"binary":"older","pid":1,"started":0,"enabled":true,"configured":true,"members":[],"recent":[]}"#
    check(UsagePoolController.ask(PoolCommand(), at: relayAnswering(older)).reply == .unreadable,
          "one answering in an older shape is still a relay, one whose status cannot be read")
    check(UsagePoolController.ask(PoolCommand(), at: NSTemporaryDirectory() + "graft-nobody.sock").reply == .nobody,
          "and a socket nobody listens on is no relay at all")
    check(String(decoding: try! JSONEncoder().encode(PoolCommand(quit: true)), as: UTF8.self) == #"{"quit":true}"#,
          "the quit sent to a relay that cannot be read is bare, which every relay since 2.0.0 reads")

    let step = UsagePoolController.relayStep
    check(step(.unreadable, "today", true) == .replace,
          "a relay whose status cannot be read is asked to step aside, rather than a second started beside it")
    check(step(.running(binary: "older"), "today", true) == .replace,
          "and so is one built from another binary, by a Graft that can tell its successor everything")
    check(step(.running(binary: "older"), "today", false) == .keep && step(.unreadable, "today", false) == .keep,
          "but a Graft shut out of the keychain leaves either with the logins it was lending")
    check(step(.running(binary: "today"), "today", true) == .keep && step(.running(binary: "today"), "today", false) == .keep,
          "a relay built from this binary is kept whatever this Graft can read")
    check(step(.nobody, "today", false) == .start && step(.nobody, "today", true) == .start,
          "and with none at all one is started either way, since a Claude pointed at no relay has no Claude Code")

    // A config caught mid-write reads as a login that cannot be read, and the
    // relay would forget who that Claude is for the pass.
    let whole: UsagePoolController.Login = (.ready, ["digest"], "token", "org")
    let caughtMidWrite: UsagePoolController.Login = (.unreadable, [], nil, nil)
    let carried = UsagePoolController.steady(caughtMidWrite, kept: (whole, now.addingTimeInterval(-30)), now: now)
    check(carried.state == .ready && carried.identify == ["digest"] && carried.token == "token",
          "a login caught mid-write is lent as it was last read whole")
    check(UsagePoolController.steady(caughtMidWrite, kept: (whole, now.addingTimeInterval(-3600)), now: now).state
            == .unreadable,
          "but not for long: a file still unreadable after ten minutes is not a rename")
    check(UsagePoolController.steady((.signedOut, [], nil, nil), kept: (whole, now.addingTimeInterval(-30)), now: now).state
            == .signedOut,
          "and a login read whole always says what it says")
    check(UsagePool.digest("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
          "a login is known to the relay by its SHA-256 alone")

    // One login can sit in two organizations, each with its own allowance.
    let personal = Allowance(account: "login", organization: "org-a")
    let team = Allowance(account: "login", organization: "org-b")
    let unseen = Allowance(account: "login")
    let differentlyCased = Allowance(account: "LOGIN", organization: "ORG-A")
    check(personal.isSame(as: differentlyCased)
            && Set(Allowance.names(["one": personal, "two": differentlyCased]).values) == ["login"],
          "two spellings of the same account and organization share one allowance")
    check(Allowance.names(["main": personal, "account:login": unseen,
                           "other": Allowance(account: "else", organization: "org-a")])
            == ["main": "login", "account:login": "login", "other": "else"],
          "a login seen in one organization is one allowance, whoever knows the organization")
    let split = Allowance.names(["main": personal, "two": team, "account:login": unseen])
    check(split["main"] == "login/org-a" && split["two"] == "login/org-b",
          "the same login in two organizations is two allowances")
    check(split["account:login"] == "login", "and one whose organization nobody has seen is neither of them")
    check(personal.isSame(as: unseen) && unseen.isSame(as: team) && !personal.isSame(as: team)
            && !personal.isSame(as: Allowance(account: "else", organization: "org-a")),
          "an organization nobody has seen is taken for the other's, and a different one never is")
    check(ClaudeCredentials.organization(in: "acct:AAAA|client:ORG-1:https://api.anthropic.com:user:inference user:profile")
            == "org-1"
            && ClaudeCredentials.organization(in: "client:org-2:https://api.anthropic.com:user:inference") == "org-2"
            && ClaudeCredentials.organization(in: "client:https://api.anthropic.com:user:inference") == nil
            && ClaudeCredentials.organization(in: "something else") == nil,
          "a cached login names its organization, with or without the account in front of it")
    func cached(_ value: String, _ organization: String?, lasting: TimeInterval) -> ClaudeCredentials.Token {
        ClaudeCredentials.Token(value: value, expires: now.addingTimeInterval(lasting), plan: nil,
                                scopes: [UsagePool.lendingScope], organization: organization)
    }
    let both = [cached("a", "org-a", lasting: 3600), cached("b", "org-b", lasting: 7200)]
    check(UsagePoolController.lent(from: both, inUse: "org-a")?.value == "a",
          "a profile holding a login for each of two organizations lends the one it is using")
    check(UsagePoolController.lent(from: both, inUse: nil)?.value == "b"
            && UsagePoolController.lent(from: both, inUse: "org-c")?.value == "b",
          "and the newest when nothing says which, or the one in use has no login")
    check(ClaudeCredentials.inUse(both, organization: "ORG-A").map(\.value) == ["a"]
            && ClaudeCredentials.inUse(both + [cached("c", nil, lasting: 60)], organization: "org-b").map(\.value) == ["b", "c"],
          "its figures are asked for with the login of the organization it is in, or one that names none")
    check(ClaudeCredentials.inUse(both, organization: nil).count == 2
            && ClaudeCredentials.inUse(both, organization: "org-c").count == 2,
          "and with any it holds where nothing says which, or that organization has none")
    let reading = { (file: String) in
        (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/App/" + file), encoding: .utf8)) ?? ""
    }
    check(reading("UsageMonitor.swift").contains("organization: onDisk?.organization)?.value")
            && reading("SessionStarter.swift").contains("organization: Graft.usage(of: profile)?.organization)"),
          "the usage bars and Start Session both say which organization their Claude is in")
    func signedIn(_ id: String, _ organization: String?, named: String? = nil) -> PoolAccount {
        PoolAccount(id: id, accountUuid: "login", email: "one@example.com", organizationName: organization,
                    organizationUuid: organization, scopes: [], expires: now, added: now, sealed: "", name: named)
    }
    let twice = [signedIn("account:login", "Personal"), signedIn("account:login/team", "Team")]
    check(twice[0].title(among: twice) == "one@example.com · Personal"
            && twice[1].title(among: twice) == "one@example.com · Team",
          "two organizations of one address each say which they are")
    check(twice[0].title(among: [twice[0]]) == "one@example.com"
            && signedIn("x", "Team", named: "Work").title(among: twice) == "Work",
          "and an address here once, or an account somebody named, reads as it did")

    // A program Claude Code starts has the proxy and not the authority.
    let claudeApp = "/Applications/Claude.app/Contents/"
    let code = "/Users/x/Library/Application Support/Claude/claude-code/2.1.330/claude.app/Contents/MacOS/claude"
    let started = [claudeApp + "Helpers/disclaimer", claudeApp + "MacOS/Claude"]
    func opened(_ lineage: [String]) -> Bool { PoolPeer.isOpened(lineage) { $0.hasPrefix(claudeApp) } }
    check(opened([code] + started) && opened(started),
          "Claude Code as Claude starts it has its connection to the service opened")
    check(!opened(["/usr/bin/curl", "/bin/zsh", code] + started) && !opened(["/usr/bin/python3", code] + started),
          "a program Claude Code started is passed through unopened, since it would refuse the certificate")
    check(opened([code, "/bin/zsh", code] + started), "unless it is Claude Code again")
    check(opened(["/usr/bin/curl", "/bin/zsh", "/sbin/launchd"]) && opened([]),
          "and one not traced to Claude at all is opened as it always was")
    let terminal = ["/bin/zsh", "/usr/bin/login", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"]
    let cask = "/opt/homebrew/Caskroom/claude-code@latest/2.1.332/claude"
    let native = "/Users/x/.local/share/claude/versions/2.1.332"
    let bundled = "/Applications/Editor.app/Contents/Resources/node_modules/"
        + "@anthropic-ai/claude-agent-sdk-darwin-arm64/claude"
    check(opened([cask] + terminal) && opened([native] + terminal)
            && opened([bundled, "/Applications/Editor.app/Contents/MacOS/Editor"]),
          "Claude Code started from a terminal or by another app is opened, however it was installed")
    check(!opened(["/usr/bin/curl", "/bin/zsh", cask] + terminal) && !opened(["/usr/bin/python3", native] + terminal),
          "and a program it starts is passed through, as under Claude")
    check(opened([native, "/bin/zsh", cask] + terminal), "unless that is Claude Code again")
    check(!PoolPeer.isClaudeCode("/Applications/Claude.app/Contents/MacOS/Claude")
            && !PoolPeer.isClaudeCode("/opt/homebrew/bin/node") && !PoolPeer.isClaudeCode("/Users/x/claude/notes"),
          "Claude itself, node, and a folder that only sounds like Claude Code are not taken for it")
    let relayCertificate = UsagePool.certificateFile.path
    check(PoolPeer.trustsRelay(nil, certificate: relayCertificate) && PoolPeer.trustsRelay([:], certificate: relayCertificate)
            && PoolPeer.trustsRelay(["NODE_EXTRA_CA_CERTS": relayCertificate], certificate: relayCertificate),
          "Claude Code started with no certificate of its own, or with the relay's, takes the relay's from its settings")
    check(!PoolPeer.trustsRelay(["NODE_EXTRA_CA_CERTS": "/Users/x/corporate.pem"], certificate: relayCertificate),
          "and one started with another takes none from them, so it is passed through")
    func kernelTable(_ arguments: [String], _ environment: [String]) -> [UInt8] {
        var bytes = withUnsafeBytes(of: Int32(arguments.count).littleEndian) { Array($0) }
        bytes += Array("/opt/homebrew/bin/claude".utf8) + [0, 0, 0, 0]
        for text in arguments + environment { bytes += Array(text.utf8) + [0] }
        return bytes + [0] + Array("executable_path=/opt/homebrew/bin/claude".utf8) + [0]
    }
    let table = kernelTable(["claude", "--resume"], ["HOME=/Users/x", "NODE_EXTRA_CA_CERTS=/certs/a=b.pem", "STRAY"])
    check(PoolPeer.environment(inArguments: table) == ["HOME": "/Users/x", "NODE_EXTRA_CA_CERTS": "/certs/a=b.pem"],
          "the environment a program started with is read past its path and arguments, up to the first gap")
    check(PoolPeer.environment(inArguments: Array(table.prefix(30))) == nil && PoolPeer.environment(inArguments: []) == nil,
          "and a table cut short says nothing rather than something wrong")
    check(PoolPeer.startingEnvironment(of: getpid())?["PATH"] == ProcessInfo.processInfo.environment["PATH"],
          "this process's own is read from the kernel")
    check(!PoolPeer.claudeCodeStarted(before: Date(timeIntervalSince1970: 0)),
          "and no Claude Code running began before there were any")
    let listening = socket(AF_INET, SOCK_STREAM, 0), calling = socket(AF_INET, SOCK_STREAM, 0)
    var loopback = sockaddr_in()
    loopback.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    loopback.sin_family = sa_family_t(AF_INET)
    loopback.sin_addr.s_addr = inet_addr("127.0.0.1")
    func port(of descriptor: Int32) -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        return UInt16(bigEndian: address.sin_port)
    }
    func with(_ address: sockaddr_in, _ call: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = address
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }
    _ = with(loopback) { bind(listening, $0, $1) }
    listen(listening, 1)
    var far = loopback
    far.sin_port = port(of: listening).bigEndian
    let connected = with(far) { connect(calling, $0, $1) } == 0
    check(connected && PoolPeer.holders(local: port(of: calling), remote: port(of: listening)) == [getpid()],
          "the program at the other end of a loopback connection is found by its two ports")
    check(PoolPeer.lineage(of: getpid()).first.map { ($0 as NSString).lastPathComponent }
            == (CommandLine.arguments[0] as NSString).lastPathComponent
            && PoolPeer.lineage(of: getpid()).count > 1,
          "and its executable is read with every parent's above it")
    close(calling)
    close(listening)
    check(PoolEnvironment.lines == ["HTTPS_PROXY": "http://127.0.0.1:47823",
                                    "NODE_EXTRA_CA_CERTS": UsagePool.certificateFile.path],
          "Claude Code is pointed at a port on this Mac alone, and told to trust the relay's own certificate")
    check(UsagePool.certificateFile.path.hasSuffix("ClaudeGraft/pool/relay-ca.pem"),
          "which is kept with Graft's state")

    // Claude Code run outside Claude reads the same two lines from its own settings.
    let settings = root.appending(path: "home/.claude/settings.json")
    CommandLineEnvironment.settingsFileOverride = settings
    func settingsText() -> String { (try? String(contentsOf: settings, encoding: .utf8)) ?? "" }
    func lay(_ text: String) { try! Data(text.utf8).write(to: settings) }
    let proxy = PoolEnvironment.proxyValue, authority = PoolEnvironment.certificateValue
    check(CommandLineEnvironment.read() == .empty && CommandLineEnvironment.takeOut() == .unchanged
            && !fm.fileExists(atPath: settings.path),
          "a Mac where Claude Code was never set up has no settings, and taking the lines out makes none")
    check(CommandLineEnvironment.putIn() == .written && settingsText() == """
        {
          "env": {
            "HTTPS_PROXY": "\(proxy)",
            "NODE_EXTRA_CA_CERTS": "\(authority)"
          }
        }

        """,
          "putting them in makes the folder and the file, holding the two lines alone")
    check(CommandLineEnvironment.read() == CommandLineEnvironment.Reading(holding: true, complete: true, conflict: nil)
            && CommandLineEnvironment.putIn() == .unchanged,
          "and lines already in place are not written again")
    let beforeUpkeep = settingsText()
    let upkeep = UsagePoolController.readOnlyRelayCommand(commandLineHeld: false)
    check(upkeep != nil && upkeep?.configure == nil && upkeep?.quit == nil && settingsText() == beforeUpkeep,
          "a command line still pointed at the relay keeps it up without changing settings or sending logins")
    lay("""
        {
          "spinnerTipsEnabled": false,
          "env": {
            "DISABLE_TELEMETRY": "1",
            "HTTPS_PROXY": "\(proxy)"
          },
          "permissions": {"allow": ["Bash(ls:*)"], "deny": []},
          "note": "caf\\u00e9",
          "cleanupPeriodDays": 30
        }
        """)
    check(CommandLineEnvironment.read() == CommandLineEnvironment.Reading(holding: true, complete: false, conflict: nil),
          "one line of the two is read as Graft's, and not yet enough")
    let others = """
          "permissions": {
            "allow": [
              "Bash(ls:*)"
            ],
            "deny": []
          },
          "note": "caf\\u00e9",
          "cleanupPeriodDays": 30
        }
        """
    check(CommandLineEnvironment.putIn() == .written && settingsText() == """
        {
          "spinnerTipsEnabled": false,
          "env": {
            "DISABLE_TELEMETRY": "1",
            "HTTPS_PROXY": "\(proxy)",
            "NODE_EXTRA_CA_CERTS": "\(authority)"
          },

        """ + others,
          "both go in beside the person's own, and every other setting keeps its place and its text")
    check(CommandLineEnvironment.takeOut() == .written && settingsText() == """
        {
          "spinnerTipsEnabled": false,
          "env": {
            "DISABLE_TELEMETRY": "1"
          },

        """ + others,
          "and taking them out leaves the person's own")
    lay("{\"spinnerTipsEnabled\": false}\n")
    CommandLineEnvironment.putIn()
    CommandLineEnvironment.takeOut()
    check(settingsText() == "{\n  \"spinnerTipsEnabled\": false\n}\n", "a block left empty goes with them")

    let theirs = "{\"env\": {\"https_proxy\": \"http://proxy.example.com:8080\"}}"
    lay(theirs)
    check(CommandLineEnvironment.read()?.conflict == PoolEnvironment.proxyName
            && CommandLineEnvironment.putIn() == .refused && settingsText() == theirs,
          "a proxy of the person's own, in either spelling, is left alone and nothing goes in beside it")
    lay("{\"env\": {\"HTTPS_PROXY\": \"\(proxy)\", \"NODE_EXTRA_CA_CERTS\": \"/Users/x/corporate.pem\"}}")
    let mixed = CommandLineEnvironment.read()
    check(mixed?.conflict == PoolEnvironment.certificateName && mixed?.holding == true,
          "a certificate of the person's own beside Graft's proxy is read as both")
    check(UsagePoolController.settleCommandLine(wanted: true, relayReady: true, reading: mixed)
            == .conflict(PoolEnvironment.certificateName)
            && settingsText() == "{\n  \"env\": {\n    \"NODE_EXTRA_CA_CERTS\": \"/Users/x/corporate.pem\"\n  }\n}",
          "and the command line is not shared there, with Graft's own line taken back out")
    let commented = "{\n  // mine\n  \"env\": {}\n}\n"
    lay(commented)
    check(CommandLineEnvironment.read() == nil && CommandLineEnvironment.putIn() == .refused
            && CommandLineEnvironment.takeOut() == .refused && settingsText() == commented,
          "a file with comments in it, which a strict reader refuses, is never rewritten")
    lay("{\"env\": \"HTTPS_PROXY\"}")
    check(CommandLineEnvironment.read() == nil && CommandLineEnvironment.putIn() == .refused
            && UsagePoolController.settleCommandLine(wanted: true, relayReady: true, reading: nil) == .unreadable,
          "nor one whose environment is not a block of names, which the page says it could not read")
    let repeatedEnv = #"{"env":{"HTTPS_PROXY":"\#(proxy)"},"\u0065nv":{"KEEP":"mine"}}"#
    lay(repeatedEnv)
    check(CommandLineEnvironment.read() == nil && CommandLineEnvironment.putIn() == .refused
            && CommandLineEnvironment.takeOut() == .refused && settingsText() == repeatedEnv,
          "two environment blocks are ambiguous even when one name is escaped, so neither is changed")

    lay("{}\n")
    func settled(wanted: Bool, relayReady: Bool) -> UsagePoolController.CommandLineState {
        UsagePoolController.settleCommandLine(wanted: wanted, relayReady: relayReady,
                                              reading: CommandLineEnvironment.read())
    }
    check(settled(wanted: true, relayReady: false) == .waiting && CommandLineEnvironment.read() == .empty,
          "while the relay is not answering the lines stay out, since a command line sent to it could reach nothing")
    check(settled(wanted: true, relayReady: true) == .on && CommandLineEnvironment.read()?.complete == true,
          "they go in once it answers")
    check(settled(wanted: true, relayReady: false) == .waiting && CommandLineEnvironment.read() == .empty,
          "and come out again the moment it stops")
    CommandLineEnvironment.putIn()
    check(settled(wanted: false, relayReady: true) == .off && CommandLineEnvironment.read() == .empty,
          "or once the command line draws on nobody")

    let dotfiles = root.appending(path: "dotfiles/claude-settings.json")
    try? fm.createDirectory(at: dotfiles.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data("{}\n".utf8).write(to: dotfiles)
    try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dotfiles.path)
    try? fm.removeItem(at: settings)
    try! fm.createSymbolicLink(at: settings, withDestinationURL: dotfiles)
    CommandLineEnvironment.putIn()
    check((try? fm.destinationOfSymbolicLink(atPath: settings.path)) == dotfiles.path
            && CommandLineEnvironment.read()?.complete == true
            && ((try? fm.attributesOfItem(atPath: dotfiles.path))?[.posixPermissions] as? Int) == 0o600,
          "a settings file kept as a link stays one, and the file it points at keeps its permissions")
    try? fm.createDirectory(at: UsagePool.directory, withIntermediateDirectories: true)
    try? fm.removeItem(at: CommandLineEnvironment.recordFile)
    CommandLineEnvironment.takeOut(now: Date(timeIntervalSince1970: 1_000))
    check(CommandLineEnvironment.takenOut() == Date(timeIntervalSince1970: 1_000),
          "taking the lines out notes when, for any Claude Code that read them before then")
    check(UsagePoolController.readOnlyRelayCommand(commandLineHeld: false) == nil
            && CommandLineEnvironment.takenOut() == Date(timeIntervalSince1970: 1_000),
          "a read-only pass leaves the relay and the old removal date alone when nothing still needs it")
    check(!CommandLineEnvironment.stillPointing() && CommandLineEnvironment.takenOut() == nil,
          "and the note goes once nothing that old is running")
    try! fm.removeItem(at: dotfiles)
    check(CommandLineEnvironment.read() == nil && CommandLineEnvironment.putIn() == .refused
            && Graft.isSymlink(settings) && !fm.fileExists(atPath: dotfiles.path),
          "a settings link whose destination went missing is left for its owner to repair")
    try? fm.removeItem(at: settings)
    CommandLineEnvironment.settingsFileOverride = root.appending(path: "claude-settings.json")
    check(CommandLineEnvironment.quoted("a \"b\" \\ c\n\u{01}") == "\"a \\\"b\\\" \\\\ c\\n\\u0001\""
            && CommandLineEnvironment.decoded(CommandLineEnvironment.quoted("é ✓ \u{01}")) == "é ✓ \u{01}",
          "a value is written as JSON.stringify writes it, and reads back as it was")

    let secret = Data(("{\"claudeAiOauth\":{\"accessToken\":\"access-for-the-command-line\",\"refreshToken\":\"r\","
        + "\"expiresAt\":1767225600000,\"scopes\":[\"user:inference\"]}}\n").utf8)
    check(CommandLineLogin.token(in: secret) == .found(digest: UsagePool.digest("access-for-the-command-line"),
                                                        expires: Date(timeIntervalSince1970: 1_767_225_600)),
          "the command line's login is known by its token's digest alone, with when it runs out")
    check(CommandLineLogin.token(in: Data("{\"claudeAiOauth\":{}}".utf8)) == nil
            && CommandLineLogin.token(in: Data("not json".utf8)) == nil,
          "and an item holding no token is no login")
    let credentials = CommandLineLogin.credentialsFile
    try! Data("{\"claudeAiOauth\":{\"accessToken\":\"kept-in-a-file\",\"expiresAt\":1767225600000}}".utf8)
        .write(to: credentials)
    check(CommandLineLogin.token(fromKeychain: (44, Data())) == .found(digest: UsagePool.digest("kept-in-a-file"),
                                                                     expires: Date(timeIntervalSince1970: 1_767_225_600)),
          "a login Claude Code kept in its file, with no keychain item, is read from the file")
    check(CommandLineLogin.token(fromKeychain: (0, secret)) == CommandLineLogin.token(in: secret),
          "and an item in the keychain wins over the file, as Claude Code reads them")
    check(CommandLineLogin.token(fromKeychain: (36, Data())) == .unreadable
            && CommandLineLogin.token(fromKeychain: nil) == .unreadable,
          "a keychain that cannot be read decides nothing, whatever the file holds")
    try? fm.removeItem(at: credentials)
    check(CommandLineLogin.token(fromKeychain: (44, Data())) == .signedOut,
          "with neither an item nor a file, the command line is signed out")
    let commandLineConfig = root.appending(path: "home/.claude.json")
    Graft.claudeConfigFileOverride = commandLineConfig
    try! JSONSerialization.data(withJSONObject: ["oauthAccount": [
        "accountUuid": "cli-account", "organizationUuid": "cli-org",
        "emailAddress": "cli@example.com", "organizationName": "Team",
    ]]).write(to: commandLineConfig)
    check(CommandLineLogin.account() == CommandLineLogin.Account(account: "cli-account", organization: "cli-org",
                                                                 email: "cli@example.com", organizationName: "Team"),
          "its account is read off its own config, with the address and organization it shows")
    try! Data("{}".utf8).write(to: commandLineConfig)
    check(CommandLineLogin.account() == nil, "and a command line never signed in has none")
    Graft.claudeConfigFileOverride = nil
    check(CommandLineLogin.Account(account: "a", organization: "o", email: "cli@example.com",
                                   organizationName: "Team").signedIn
            == L10n.format("Signed in as %@ · %@", "cli@example.com", "Team")
            && CommandLineLogin.Account(account: "a", organization: "o", email: "cli@example.com",
                                        organizationName: "cli@example.com's Organization").signedIn
            == L10n.format("Signed in as %@", "cli@example.com"),
          "the page names a team the login works in, but not the organization a personal account is named after")

    let pool = UsagePoolController()
    let main = UsagePoolController.mainKey
    check(pool.sharing == UsageSharing() && pool.accounts.isEmpty,
          "a machine that never shared usage has nothing set up")
    pool.addLender("second", to: main)
    check(pool.lenders(of: main) == ["second"], "a Claude is given an account to draw on")
    pool.addLender("second", to: main)
    pool.addLender(main, to: main)
    check(pool.lenders(of: main) == ["second"], "once, and never itself")
    check(UsagePoolController().lenders(of: main) == ["second"], "what each Claude draws on is kept between launches")
    check(pool.lenders(of: "second").isEmpty, "lending to a Claude does not make it a borrower")
    pool.removeLender("second", from: main)
    check(pool.sharing.lenders.isEmpty, "a Claude given nothing has no entry left")
    let cli = UsagePoolController.commandLineKey
    pool.addLender(main, to: cli)
    pool.addLender("second", to: cli)
    check(UsagePoolController().lenders(of: cli) == [main, "second"] && pool.borrowers(of: main) == [cli],
          "the command line is given accounts to draw on like a Claude, and keeps them between launches")
    let fromTerminal = UsagePoolController.Chat(id: "s", title: nil, claude: cli, servedBy: nil, assigned: nil,
                                                choices: [], lastAt: now, passedOver: false)
    check(pool.name(of: cli) == "Claude Code CLI" && UsagePoolController.isCommandLine(fromTerminal),
          "it goes by that name, and a conversation of its own is known for one")
    pool.removeLender(main, from: cli)
    pool.removeLender("second", from: cli)
    check(pool.sharing.lenders.isEmpty, "and given nothing it has no entry left either")
    check(reading("CommandLineView.swift").contains("showPage(ContentView.accountsID)")
            && reading("ContentView.swift").contains("CommandLineView(showPage: { selection = $0 })"),
          "its page opens the Accounts page, where the order every account is used in is changed")

    let pi = UsagePoolController.piKey
    pool.addLender("second", to: pi)
    check(UsagePoolController().lenders(of: pi) == ["second"] && pool.borrowers(of: "second") == [pi]
            && pool.name(of: pi) == "Pi",
          "Pi is given accounts to draw on the same way, under its own name")
    do {
        let desktop = Allowance(account: "me", organization: "home")
        let work = Allowance(account: "me", organization: "work")
        pool.learnAccounts([main: desktop, cli: work, pi: work])
        check(pool.everyone == [main, pi], "a standalone borrower has a weekly switch point even without a desktop profile")
        pool.setWeeklyTarget(85, for: pi)
        pool.addLender(main, to: cli)
        check(pool.everyone == [main, cli] && pool.weeklyTarget(of: cli) == 85 && pool.weeklyTarget(of: main) == 99,
              "two external borrowers on one allowance share a single switch point, not another team's")
        pool.setWeeklyTarget(99, for: cli)
        pool.learnAccounts([main: desktop, cli: desktop])
        check(pool.everyone == [main], "neither an unknown login nor a desktop alias adds a second account row")
        pool.removeLender(main, from: cli)
        pool.learnAccounts([:])
    }
    pool.removeLender("second", from: pi)
    check(pool.sharing.lenders.isEmpty, "and given nothing, Pi has no entry left")
    check(reading("PiView.swift").contains("showPage(ContentView.accountsID)")
            && reading("ContentView.swift").contains("PiView(showPage: { selection = $0 })"),
          "Pi's page sends the order to the Accounts page too")

    let piFolder = PiHarness.agentDirectory
    check(!PiHarness.isInstalled && !PiHarness.hasAnthropicAuth() && PiHarness.login() == .signedOut,
          "a Mac without Pi has no Pi, no pi-anthropic-auth and no Pi login")
    try! fm.createDirectory(at: piFolder, withIntermediateDirectories: true)
    let piPackages = { (list: [Any]) in
        try! JSONSerialization.data(withJSONObject: ["packages": list])
            .write(to: piFolder.appending(path: "settings.json"))
    }
    piPackages(["npm:pi-web-search", "git:github.com/aaditya-v-more/pi-cold-compact"])
    check(PiHarness.isInstalled && !PiHarness.hasAnthropicAuth(),
          "Pi with other packages but not pi-anthropic-auth is installed and not shaped")
    piPackages(["npm:@gotgenes/pi-anthropic-auth"])
    let byName = PiHarness.hasAnthropicAuth()
    piPackages([["source": "npm:@gotgenes/pi-anthropic-auth@3.7.0", "extensions": [String]()] as [String: Any]])
    let pinned = PiHarness.hasAnthropicAuth()
    piPackages(["git:github.com/gotgenes/pi-anthropic-auth"])
    check(byName && pinned && PiHarness.hasAnthropicAuth(),
          "pi-anthropic-auth is found however Pi lists it: by name, pinned inside an object, or from git")

    let piAuth = piFolder.appending(path: "auth.json")
    try! Data(#"{"anthropic":{"type":"oauth","access":"pi-login","refresh":"r","expires":1767225600000}}"#.utf8)
        .write(to: piAuth)
    check(PiHarness.login() == .found(digest: UsagePool.digest("pi-login"),
                                      expires: Date(timeIntervalSince1970: 1_767_225_600), token: "pi-login"),
          "Pi's Anthropic login is read off its own file, with the time it runs out")
    try! Data(#"{"anthropic":{"type":"api_key","key":"a-key"}}"#.utf8).write(to: piAuth)
    check(PiHarness.login() == .signedOut, "and a key in place of a subscription login is no login to share")
    try! Data(#"{"anthropic":{"type":"oau"#.utf8).write(to: piAuth)
    check(PiHarness.login() == .unreadable, "a file caught half written decides nothing")
    check(UsageAPI.owner(from: ["account": ["uuid": "acc", "email_address": "pi@example.com"],
                                "organization": ["uuid": "ORG", "name": "Team"]])
            == CommandLineLogin.Account(account: "acc", organization: "org", email: "pi@example.com",
                                        organizationName: "Team")
            && UsageAPI.owner(from: ["organization": ["uuid": "org"]]) == nil,
          "whose login Pi has is read off the profile the service sends for it")

    let addOn = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources/Pi/claude-graft.ts")
    let addOnText = (try? String(contentsOf: addOn, encoding: .utf8)) ?? ""
    check(addOnText.contains("const PORT = \(UsagePool.port);")
            && addOnText.contains("\"Library/Application Support/\(Graft.graftFolderName)/pool/relay.sock\""),
          "the add-on asks for the relay at the port and socket the relay keeps")
    check(addOnText.contains("const NAMED = \"\(PiDoor.named)\";"),
          "and names the service after the session the way the relay's door reads it")
    piPackages(["git:github.com/aaditya-v-more/pi-cold-compact"])
    check(UsagePoolController.settlePi(wanted: true, relayReady: true, otherBuild: false, addOn: addOn) == .needsShaping
            && !fm.fileExists(atPath: PiHarness.addOnFile.path),
          "without pi-anthropic-auth nothing goes in Pi's folder, and the page says what is missing")
    piPackages(["git:github.com/aaditya-v-more/pi-cold-compact", "npm:@gotgenes/pi-anthropic-auth"])
    check(UsagePoolController.settlePi(wanted: true, relayReady: false, otherBuild: false, addOn: addOn) == .waiting
            && (try? Data(contentsOf: PiHarness.addOnFile)) == (try? Data(contentsOf: addOn)),
          "with it, the add-on goes in before the relay answers, since it asks the relay itself")
    check(PiHarness.placeAddOn(from: addOn) == .unchanged
            && UsagePoolController.settlePi(wanted: true, relayReady: true, otherBuild: false, addOn: addOn) == .on,
          "an add-on already in place is left as it is, so a Pi starting never finds half of one")
    check((try? fm.contentsOfDirectory(atPath: PiHarness.addOnFile.deletingLastPathComponent().path))
            == [PiHarness.addOnName],
          "and nothing else is left in Pi's extensions folder")
    let earlierAddOn = Data("// Claude Graft for Pi. An earlier build.\n".utf8)
    try! earlierAddOn.write(to: PiHarness.addOnFile)
    do {
        let previous = Graft.applicationSupportOverride
        Graft.applicationSupportOverride = root.appending(path: "damaged-pool")
        defer { Graft.applicationSupportOverride = previous }
        let profile = PoolEnvironment.key(for: Graft.mainProfile)
        let entry = PoolEnvironment.Entry(wanted: false, plain: nil, pooled: "proxy")
        let journal = PoolEnvironment.Journal(profiles: [profile: entry])
        PoolEnvironment.writeJournal(journal)
        try! JSONEncoder().encode(twice).write(to: UsagePool.accountsFile)
        let sharing = try! JSONEncoder().encode(UsageSharing(lenders: [pi: [twice[0].id]]))
        try! sharing.write(to: UsagePool.settingsFile)
        let loaded = UsagePoolController()
        check(loaded.accountUuid(of: twice[0].id) == "login/personal"
                && loaded.accountUuid(of: twice[1].id) == "login/team",
              "stored accounts have their organization names even before any Claude reports its login")
        let damaged = Data("[".utf8)
        try! damaged.write(to: UsagePool.accountsFile)
        let blocked = UsagePoolController()
        blocked.reinstallPiAddOn()
        check(loaded.canReinstallPiAddOn && !blocked.canReinstallPiAddOn
                && (try? Data(contentsOf: PiHarness.addOnFile)) == earlierAddOn,
              "a damaged account list prevents taking out the Pi add-on when it cannot be reinstalled")
        let command = UsagePoolController.readOnlyRelayCommand(commandLineHeld: false)
        check(command != nil && command?.configure == nil && command?.quit == nil
                && PoolEnvironment.readJournal() == journal && (try? Data(contentsOf: UsagePool.accountsFile)) == damaged
                && (try? Data(contentsOf: UsagePool.settingsFile)) == sharing,
              "a profile awaiting removal of its proxy still needs the relay, with its journal and both lists untouched")
    }
    check(UsagePoolController.settlePi(wanted: true, relayReady: true, otherBuild: true, addOn: addOn) == .on
            && (try? Data(contentsOf: PiHarness.addOnFile)) == earlierAddOn,
          "beside a relay from another build, kept while the keychain is shut, the add-on there is left as it is")
    PiHarness.removeAddOn()
    check(UsagePoolController.settlePi(wanted: true, relayReady: true, otherBuild: true, addOn: addOn) == .waiting
            && !fm.fileExists(atPath: PiHarness.addOnFile.path),
          "and none goes in where there was none, so Pi goes to the service until that relay is replaced")
    check(UsagePoolController.settlePi(wanted: true, relayReady: true, otherBuild: false, addOn: addOn) == .on
            && (try? Data(contentsOf: PiHarness.addOnFile)) == (try? Data(contentsOf: addOn)),
          "once the relay is this build's, the add-on taken out to be reinstalled goes back in")
    check(UsagePoolController.settlePi(wanted: true, relayReady: true, otherBuild: false, addOn: nil) == .unwritable
            && !fm.fileExists(atPath: PiHarness.addOnFile.path),
          "a Graft that has lost its copy of the add-on takes Pi's out and says it is not shared")
    _ = UsagePoolController.settlePi(wanted: true, relayReady: true, otherBuild: false, addOn: addOn)
    check(UsagePoolController.settlePi(wanted: false, relayReady: true, otherBuild: false, addOn: addOn) == .off
            && !fm.fileExists(atPath: PiHarness.addOnFile.path),
          "and once Pi draws on nobody, the add-on is taken out again")

    let personalExtension = Data("// My own Pi extension\n".utf8)
    try! personalExtension.write(to: PiHarness.addOnFile)
    check(UsagePoolController.settlePi(wanted: true, relayReady: true, otherBuild: false, addOn: addOn) == .unwritable
            && UsagePoolController.settlePi(wanted: false, relayReady: true, otherBuild: false, addOn: addOn) == .off
            && (try? Data(contentsOf: PiHarness.addOnFile)) == personalExtension,
          "turning Pi sharing on and off leaves an unrelated extension with the same name alone")
    try? fm.removeItem(at: PiHarness.addOnFile)
    try! fm.createSymbolicLink(at: PiHarness.addOnFile, withDestinationURL: addOn)
    check(PiHarness.placeAddOn(from: addOn) == .failed && !PiHarness.removeAddOn() && Graft.isSymlink(PiHarness.addOnFile),
          "a link to an add-on is neither installed nor removed by Graft")
    try? fm.removeItem(at: PiHarness.addOnFile)
    try! fm.createDirectory(at: PiHarness.addOnFile, withIntermediateDirectories: true)
    let nestedExtension = PiHarness.addOnFile.appending(path: "index.ts")
    try! personalExtension.write(to: nestedExtension)
    check(!PiHarness.removeAddOn() && (try? Data(contentsOf: nestedExtension)) == personalExtension,
          "removing Pi's add-on never removes a folder or anything in it")
    try? fm.removeItem(at: PiHarness.addOnFile)

    let piSettings = piFolder.appending(path: "settings.json")
    check(PiHarness.sessionsDirectory == piFolder.appending(path: "sessions"),
          "Pi keeps its conversations in its own folder unless told otherwise")
    let elsewhereForPi = root.appending(path: "pi-elsewhere")
    try! JSONSerialization.data(withJSONObject: ["sessionDir": elsewhereForPi.path]).write(to: piSettings)
    let movedOutright = PiHarness.sessionsDirectory == elsewhereForPi
    try! JSONSerialization.data(withJSONObject: ["sessionDir": "~/pi-elsewhere"]).write(to: piSettings)
    let movedHome = PiHarness.sessionsDirectory.path == ("~/pi-elsewhere" as NSString).expandingTildeInPath
    try! JSONSerialization.data(withJSONObject: ["sessionDir": "pi-elsewhere"]).write(to: piSettings)
    check(movedOutright && movedHome && PiHarness.sessionsDirectory == piFolder.appending(path: "sessions"),
          "a folder named in its settings is followed, and one relative to wherever Pi runs is not")
    piPackages(["git:github.com/aaditya-v-more/pi-cold-compact", "npm:@gotgenes/pi-anthropic-auth"])

    let piCase = piFolder.appending(path: "sessions/--Users-test-pi-case--")
    try! fm.createDirectory(at: piCase, withIntermediateDirectories: true)
    let piFile = piCase.appending(path: "2026-11-30T09-00-00-000Z_0199a1b2-c3d4.jsonl")
    func piAppend(_ text: String) {
        guard let handle = try? FileHandle(forWritingTo: piFile) else { return try! Data(text.utf8).write(to: piFile) }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
        try? handle.close()
    }
    func piLine(_ entry: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: entry, options: [.withoutEscapingSlashes]),
               as: UTF8.self) + "\n"
    }
    let piHeader = piLine(["type": "session", "version": 3, "id": "0199a1b2-c3d4", "cwd": "/Users/test/pi-case"])
    piAppend(piHeader + piLine(["type": "message", "id": "m1", "message": [
        "role": "user", "content": [["type": "text", "text": "\n  Make the login page load faster\nIt takes four seconds."]],
    ] as [String: Any]]))
    check(PiHarness.sessionFile(of: "0199a1b2-c3d4") == piFile && PiHarness.sessionFile(of: "c3d4") == nil,
          "a Pi conversation's file is found by the session id at the end of its name, and only by the whole id")
    var piTitle = PiHarness.SessionTitle()
    piTitle.read(piFile)
    let firstAsked = "Make the login page load faster It takes four seconds."
    check(piTitle.title == firstAsked,
          "an unnamed Pi conversation goes by the first thing asked in it, on one line, as Pi's own list shows it")
    piAppend(piLine(["type": "message", "id": "m2", "message": ["role": "assistant", "content": "Done."]])
             + piLine(["type": "session_info", "id": "m3", "name": "Login speed"])
             + piLine(["type": "message", "id": "m4", "message": ["role": "user", "content": "And the sign-up page?"]]))
    piTitle.read(piFile)
    check(piTitle.title == "Login speed", "the name it is given wins over what was asked, then or since")
    piAppend(piLine(["type": "session_info", "id": "m5"]))
    piTitle.read(piFile)
    check(piTitle.title == firstAsked, "and once the name is taken back, the first question returns")
    piAppend(#"{"type":"session_info","id":"m6","name":"Faster lo"#)
    piTitle.read(piFile)
    let halfRead = piTitle.title == firstAsked
    piAppend(#"gin"}"# + "\n")
    piTitle.read(piFile)
    let piSize = UInt64((try? Data(contentsOf: piFile))?.count ?? 0)
    check(halfRead && piTitle.title == "Faster login" && piTitle.offset == piSize,
          "a line Pi is still writing is read once it ends, and each read goes on from where the last stopped")
    try! Data((piHeader + piLine(["type": "message", "id": "n1", "message": ["role": "user", "content": "Plain question"]]))
        .utf8).write(to: piFile)
    piTitle.read(piFile)
    check(piTitle.title == "Plain question", "a file written anew is read from its start, its old name forgotten")

    let piLooks = UsagePoolController()
    let piChats = ["0199a1b2-c3d4", "0199a1b2-ffff"].map {
        PoolSession(id: $0, from: pi, servedBy: "second", lastAt: now, requests: 1, model: nil, passedOver: [],
                    startedAt: now)
    }
    let firstLook = piLooks.lookUpRecords(piChats, profiles: [], now: now)
    check(firstLook.filed["0199a1b2-c3d4"]?.title == "Plain question"
            && firstLook.filed["0199a1b2-ffff"].map { $0.title == nil } == true,
          "the conversations bar names a Pi conversation from Pi's file, and one with no file yet goes untitled")
    try! Data((piLine(["type": "session", "id": "0199a1b2-ffff"])
               + piLine(["type": "message", "id": "o1", "message": ["role": "user", "content": "Just begun"]])).utf8)
        .write(to: piCase.appending(path: "2026-11-30T09-01-00-000Z_0199a1b2-ffff.jsonl"))
    let tooSoon = piLooks.lookUpRecords(piChats, profiles: [], now: now.addingTimeInterval(2))
    let onceWritten = piLooks.lookUpRecords(piChats, profiles: [], now: now.addingTimeInterval(6))
    check(tooSoon.filed["0199a1b2-ffff"].map { $0.title == nil } == true
            && onceWritten.filed["0199a1b2-ffff"]?.title == "Just begun",
          "a conversation just begun is looked for again a few seconds on, once Pi has written its file")
    try! fm.removeItem(at: piCase.appending(path: "2026-11-30T09-01-00-000Z_0199a1b2-ffff.jsonl"))
    let deleted = piLooks.lookUpRecords(piChats, profiles: [], now: now.addingTimeInterval(8))
    check(deleted.filed["0199a1b2-ffff"]?.gone == true && deleted.filed["0199a1b2-c3d4"]?.gone == false,
          "and one deleted from Pi's own list leaves the bar, as a chat deleted in Claude does")

    let piPort = UsagePool.port
    check(PiDoor.open(target: "/pi/9f1c-42/v1/messages?beta=true", host: "127.0.0.1:\(piPort)", port: piPort)?
            .session == "9f1c-42"
            && PiDoor.open(target: "/pi/9f1c-42/v1/messages?beta=true", host: "LOCALHOST:\(piPort)", port: piPort)?
            .target == "/v1/messages?beta=true",
          "a request at Pi's door names its session, then the path the service is sent")
    check(PiDoor.open(target: "/pi/9f1c-42/api.anthropic.com/v1/messages?beta=true", host: "127.0.0.1:\(piPort)",
                      port: piPort)?.target == "/v1/messages?beta=true"
            && PiDoor.open(target: "/pi/9f1c-42/pages.example/v1/messages", host: "127.0.0.1:\(piPort)",
                           port: piPort)?.target == "/pages.example/v1/messages",
          "the service's name after the session comes off with it, and any other name is left for the service to refuse")
    check(PiDoor.open(target: "/pi/s/v1/messages", host: "rebound.example:\(piPort)", port: piPort) == nil
            && PiDoor.open(target: "/pi/s/v1/messages", host: nil, port: piPort) == nil
            && PiDoor.open(target: "/pi/s/v1/messages", host: "127.0.0.1:1", port: piPort) == nil,
          "and is turned away when it names another host, as a page pointing its own name at loopback would")
    check([
        "/pi/../v1/messages", "/pi//v1/messages", "/pi/a.b/v1/messages", "/pi/sessionless", "/v1/messages",
        "/pi/" + String(repeating: "a", count: 65) + "/v1/messages",
    ].allSatisfy { PiDoor.open(target: $0, host: "127.0.0.1:\(piPort)", port: piPort) == nil },
          "a session that is not a plain name, or no session at all, opens nothing")
    let atDoor = HTTPHead.parse(Data("""
        POST /pi/s1/v1/messages?beta=true HTTP/1.1\r
        host: 127.0.0.1:\(piPort)\r
        Authorization: Bearer p\r
        Content-Length: 2\r
        \r

        """.utf8))
    let sentOn: String = atDoor.map { String(decoding: PiDoor.addressed($0, to: "/v1/messages?beta=true").data,
                                                as: UTF8.self) } ?? ""
    check(sentOn == "POST /v1/messages?beta=true HTTP/1.1\r\nHost: api.anthropic.com\r\nAuthorization: Bearer p\r\n"
            + "Content-Length: 2\r\n\r\n",
          "and is sent on addressed to the service, with everything else Pi wrote left as it was")

    func account(_ id: String, uuid: String?, sealed: String) -> PoolAccount {
        PoolAccount(id: id, accountUuid: uuid, email: "\(uuid ?? "x")@example.com", organizationName: nil,
                    scopes: [AccountSignIn.scope], expires: now + 365 * day, added: now, sealed: sealed)
    }
    pool.add(account("account:a", uuid: "a", sealed: "first"), to: main)
    pool.add(account("account:other-id", uuid: "a", sealed: "second"), to: main)
    check(pool.accounts.count == 1 && pool.accounts.first?.id == "account:a" && pool.accounts.first?.sealed == "second",
          "one account signed in twice is one entry, holding the newer login")
    check(pool.lenders(of: main) == ["account:a"], "and is lent once")
    check(pool.name(of: "account:a") == "a@example.com" && pool.name(of: main) == "Claude",
          "a signed-in account goes by its address, Claude's own profile by its name")
    pool.add(account("account:a", uuid: "a", sealed: "third"), to: "elsewhere")
    pool.removeLender("account:a", from: main)
    check(pool.accounts.count == 1, "an account another Claude still draws on is kept")
    pool.removeLender("account:a", from: "elsewhere")
    check(pool.accounts.isEmpty && UsagePoolController().accounts.isEmpty,
          "and goes, login and all, when nothing draws on it any more")

    pool.add(account("account:a", uuid: "a", sealed: "first"), to: main)
    pool.rename("account:a", to: "  Work  ")
    check(pool.name(of: "account:a") == "Work" && UsagePoolController().accounts.first?.name == "Work",
          "a signed-in account can be given a name, which is kept between launches")
    pool.recolour("account:a", to: .violet)
    check(pool.preset(of: "account:a") == .violet && UsagePoolController().accounts.first?.iconPreset == .violet,
          "and a colour of its own")
    check(pool.drawnOn(by: main) == ["account:a"] && pool.address(of: "account:a") == "a@example.com",
          "a Claude lists each account it draws on besides its own, by the address it signs in with")
    check(pool.accountsAlone(besides: [main]).isEmpty && pool.accountsAlone(besides: []).map(\.id) == ["account:a"],
          "an account listed under a Claude is not listed again alone, and one under no Claude shown still is")
    check(pool.autoStartKey(of: "account:a") == "account:a" && pool.autoStartKey(of: main) == main,
          "an account's Auto-start goes by the account, wherever it is listed")
    pool.learn(addresses: ["someone-else": "else@example.com"])
    check(pool.address(of: main) == nil, "a Claude whose login has not said whose it is shows no address")
    var again = account("account:fresh", uuid: "a", sealed: "renewed")
    again.scopes = AccountSignIn.scopes
    pool.renew("account:a", with: again)
    pool.renew("account:a", with: account("account:b", uuid: "b", sealed: "wrong"))
    pool.renew("account:a", with: account("account:c", uuid: nil, sealed: "unknown"))
    check(pool.accounts.first?.sealed == "renewed" && UsagePoolController().accounts.first?.sealed == "renewed",
          "a missing or different identity cannot replace the selected account")
    check(personal.acceptsRenewal(Allowance(account: "LOGIN", organization: "ORG-A"))
            && unseen.acceptsRenewal(personal) && !personal.acceptsRenewal(team) && !personal.acceptsRenewal(unseen),
          "a renewal can learn its organization but cannot switch it or forget it")
    let renewed = pool.accounts.first
    check(pool.accounts.count == 1 && renewed?.id == "account:a" && renewed?.sealed == "renewed"
            && renewed?.scopes == AccountSignIn.scopes && renewed?.name == "Work" && renewed?.iconPreset == .violet
            && pool.lenders(of: main) == ["account:a"],
          "signing an account in again replaces its login, and leaves its name, its colour and who draws on it alone")
    pool.renew("account:nobody", with: again)
    check(pool.accounts.count == 1, "and signs nothing in that was not here already")
    pool.add(account("account:other-id", uuid: "a", sealed: "added"), to: main)
    check(pool.accounts.first?.name == "Work" && pool.accounts.first?.sealed == "added",
          "adding it a second time keeps its name too")
    pool.rename("account:a", to: "a@example.com")
    check(pool.accounts.first?.name == nil && pool.name(of: "account:a") == "a@example.com",
          "an account named for its own address goes by its address")
    pool.rename("account:a", to: "Work")
    pool.rename("account:a", to: "   ")
    check(pool.accounts.first?.name == nil, "as does one whose name is cleared")
    check(pool.borrowers(of: "account:a") == [main] && pool.borrowers(of: "account:nobody").isEmpty,
          "an account knows which Claudes draw on it")
    check(pool.accountsAlone.map(\.id) == ["account:a"],
          "one that no Claude here is signed in to is listed by itself")
    let noFigures = pool.entry(forAccount: "account:a")
    check(noFigures?.id == "account:a" && noFigures?.name == "a@example.com" && noFigures?.usage == nil
            && noFigures?.mayStartSession == true && pool.entry(forAccount: "account:nobody") == nil,
          "an account nothing has been heard from has a row under its name, and no figures yet")
    check(!pool.needsSignIn("account:a") && !pool.needsSignIn(main) && !pool.needsAttention("account:a"),
          "nothing is asked to sign in again before its login has been looked at")
    let onWeb = WebUsage.Held(reading: UsageAPI.Reading(fiveHour: 12, week: 40, fable: 68), fetched: Date())
    // Another reading of the same files, so the checks below see none of it.
    let webPool = UsagePoolController()
    webPool.learn(web: onWeb, for: "account:a")
    webPool.learn(web: onWeb, for: "account:gone")
    let webEntry = webPool.entry(forAccount: "account:a")
    check(webEntry?.usage?.fable == 68 && webEntry?.usage?.week == 40 && webEntry?.isLive == true,
          "what an account's claude.ai sign-in says of it is shown as its figures, its Fable week included")
    check(webPool.seenOnWeb["account:gone"] == nil, "and nothing is kept for an account no longer signed in")

    let said = PoolLimits(fiveHour: 0.42, fiveHourReset: now + hour, week: 0.18, weekReset: now + day,
                          refusedUntil: nil, observed: now)
    let shown = UsagePoolController.usage(from: said)
    check(shown.fiveHour == 42 && shown.week == 18 && shown.fiveHourReset == now + hour
            && shown.weekReset == now + day && shown.sampled == now,
          "what the service says on an answer is shown as the percentages the usage endpoint gives")
    var windowless = said
    windowless.fiveHour = 0
    windowless.fiveHourReset = nil
    check(UsagePoolController.usage(from: windowless).fiveHour == nil,
          "and an answer naming no five-hour reset is an account with no five-hour window")
    var withFable = shown
    withFable.fable = 7
    check(UsagePoolController.usage(from: said, keeping: withFable).fable == 7,
          "a figure the answers never carry is kept from the last time it was asked")

    var lapsed = account("account:old", uuid: "old", sealed: "x")
    // By the clock, which is what the login is held to: `now` here is a date to come.
    lapsed.expires = Date().addingTimeInterval(-day)
    var readLapsed = true
    do { _ = try UsageMonitor.token(of: lapsed, prompting: .no) } catch ClaudeCredentials.Failure.expired {
        readLapsed = false
    } catch {}
    check(!readLapsed, "a login past its date is never read out of its seal")
    let unsent = SessionStarter.start(account: lapsed)
    let saysExpired = unsent.failure?.errorDescription
        == L10n.text("That account's login has expired. Sign in to it again.")
    check(saysExpired && unsent.limits == nil,
          "and a session is not started with one: the press is told to sign in again, and nothing is sent")
    check(UsageMonitor.failureLine(ClaudeCredentials.Failure.expired, signedIn: true)
            != UsageMonitor.failureLine(ClaudeCredentials.Failure.expired),
          "an account's lapsed login says to sign in again, having no Claude to open")
    check(UsageMonitor.Entry(name: "Work", profile: UsageMonitor.Entry.noProfile, usage: shown, isRunning: false,
                             refreshed: now, account: "account:a").freshness(now: now)
            != UsageMonitor.Entry(name: "Claude", profile: Graft.mainProfile, usage: shown, isRunning: false,
                                  refreshed: now).freshness(now: now),
          "figures heard on an account's answer are not passed off as a profile's own record")

    pool.addLender("account:a", to: "elsewhere")
    pool.remove(account: "account:a")
    check(pool.accounts.isEmpty && pool.sharing.lenders.isEmpty && UsagePoolController().accounts.isEmpty,
          "removing an account takes it out of every Claude at once, and its login with it")

    do {
        let previous = Graft.applicationSupportOverride
        Graft.applicationSupportOverride = root.appending(path: "account-storage")
        defer { Graft.applicationSupportOverride = previous }
        let list = UsagePool.accountsFile
        let settings = UsagePool.settingsFile
        let profiles = Graft.shortcutsFile
        let here = UsagePoolController()
        var work = account("account:a", uuid: "a", sealed: "work")
        work.organizationUuid = "org"
        here.add(work, to: main)
        here.add(account("account:a", uuid: "a", sealed: "unknown"), to: main)
        check(here.accounts.map(\.sealed) == ["work", "unknown"] && Set(here.accounts.map(\.id)).count == 2,
              "adding a login with no organization does not replace a known organization's login or reuse its key")
        work.sealed = "updated"
        here.add(work, to: main)
        check(here.accounts.map(\.sealed) == ["updated", "unknown"],
              "an exact organization still wins when an older login has no organization")
        let saved = try! Data(contentsOf: list)
        let sharing = try! Data(contentsOf: settings)
        let unknown = here.accounts.last?.id ?? ""
        var collision = work
        collision.accountUuid = "A"
        collision.organizationUuid = "ORG"
        collision.sealed = "rejected"
        check(here.renew(unknown, with: collision) != nil && here.accounts.map(\.sealed) == ["updated", "unknown"]
                && (try? Data(contentsOf: list)) == saved && (try? Data(contentsOf: settings)) == sharing,
              "a renewal cannot give another row the same login and organization or change its borrowers")
        collision.organizationUuid = "personal"
        check(UsagePoolController().renew(unknown, with: collision) == nil && UsagePoolController().accounts.last?.organizationUuid == "personal"
                && (try? Data(contentsOf: settings)) == sharing,
              "a login with no organization can learn one that has no row yet")
        try! saved.write(to: list)
        check([list, settings].allSatisfy { (try? fm.attributesOfItem(atPath: $0.path)[.posixPermissions] as? Int) == 0o600 },
              "only this user can read the account file and its list of borrowers")
        let broken = Data("[".utf8)
        for bad in [broken, try! JSONEncoder().encode([work, work])] {
            try! bad.write(to: list)
            let damaged = UsagePoolController()
            damaged.add(work, to: main)
            damaged.remove(account: work.id)
            check(damaged.loadProblem != nil && (try? Data(contentsOf: list)) == bad
                    && (try? Data(contentsOf: settings)) == sharing,
                  "an unreadable or ambiguous account list leaves both the logins and their borrowers intact")
        }
        try! saved.write(to: list)
        try! broken.write(to: settings)
        let damaged = UsagePoolController()
        damaged.removeLender(work.id, from: main)
        damaged.rename(work.id, to: "New")
        check(damaged.loadProblem != nil && (try? Data(contentsOf: list)) == saved
                && (try? Data(contentsOf: settings)) == broken,
              "an unreadable list of borrowers cannot cost a login its place or its name")
        try! sharing.write(to: settings)
        try! broken.write(to: profiles)
        let store = ShortcutStore()
        store.shortcuts.append(Shortcut(name: "Draft"))
        let blocked = UsagePoolController()
        blocked.attach(store: store, usage: UsageMonitor())
        blocked.remove(account: work.id)
        check(store.loadProblem != nil && blocked.loadProblem != nil && (try? Data(contentsOf: profiles)) == broken
                && (try? Data(contentsOf: list)) == saved && (try? Data(contentsOf: settings)) == sharing,
              "a damaged shortcut list is never replaced with a draft or treated as a reason to forget lenders")
        try! fm.removeItem(at: profiles)
        try! fm.removeItem(at: list)
        try! fm.createDirectory(at: list, withIntermediateDirectories: true)
        here.removeLender(work.id, from: main)
        check(here.saveProblem != nil && here.accounts.count == 2 && here.lenders(of: main).contains(work.id)
                && (try? Data(contentsOf: settings)) == sharing,
              "removing the last borrower waits until the account list can be saved too")
        try! fm.removeItem(at: list)
        try! saved.write(to: list)
        try! fm.removeItem(at: settings)
        try! fm.createDirectory(at: settings, withIntermediateDirectories: true)
        here.remove(account: work.id)
        check(here.saveProblem != nil && here.accounts.count == 2 && here.lenders(of: main).contains(work.id)
                && (try? Data(contentsOf: list)) == saved,
              "a failed save keeps the borrower and its account together")
        here.add(account("account:b", uuid: "b", sealed: "third"), to: main)
        check(here.saveProblem != nil && here.accounts.count == 2 && UsagePoolController().accounts.count == 2
                && (try? Data(contentsOf: list)) == saved,
              "a failed second save leaves no unlisted login behind")
        try! fm.removeItem(at: settings)
        here.remove(account: work.id)
        check(here.saveProblem == nil && UsagePoolController().accounts.map(\.sealed) == ["unknown"],
              "the change can be tried again as soon as the folder is writable")
        try! fm.removeItem(at: list)
        try! fm.removeItem(at: settings)
        let empty = UsagePoolController()
        try! fm.createDirectory(at: settings, withIntermediateDirectories: true)
        empty.add(work, to: main)
        check(empty.saveProblem != nil && empty.accounts.isEmpty && empty.sharing.lenders.isEmpty && !Graft.exists(list),
              "a failed first borrower write leaves no account file behind")
    }

    try? fm.createDirectory(at: Graft.mainProfile, withIntermediateDirectories: true)
    let mainConfig = Graft.mainProfile.appending(path: "config.json")
    let hadConfig = fm.fileExists(atPath: mainConfig.path)
    if !hadConfig {
        try! Data(#"{"lastKnownAccountUuid":"a"}"#.utf8).write(to: mainConfig)
        check(pool.sameAccount(as: main, besides: "elsewhere") == nil,
              "nothing is known of a Claude's account until a pass has read it, which no view does")
        pool.learnAccounts(UsagePoolController.readAccounts([(main, Graft.mainProfile)])
            .mapValues { Allowance(account: $0) })
        pool.add(account("account:a", uuid: "a", sealed: "s"), to: "elsewhere")
        check(pool.sameAccount(as: "account:a", besides: "elsewhere") == main,
              "an account signed in here that a Claude already holds is named as the same account")
        check(pool.sameAccount(as: "account:a", besides: main) == nil, "but not to the Claude that holds it")
        pool.removeLender("account:a", from: "elsewhere")
        try? fm.removeItem(at: mainConfig)
    }

    // Sealing the way Claude's own store seals, with a key made up here.
    let key = Data((0..<16).map { UInt8($0 * 7 + 1) })
    let plain = Data(#"{"A":"1"}"#.utf8)
    let sealed = ClaudeCredentials.seal(plain, key: key)
    check(sealed.flatMap { ClaudeCredentials.unseal($0, key: key) } == plain,
          "a value sealed with Claude's key opens with it")
    check(sealed != nil && sealed == ClaudeCredentials.seal(plain, key: key)
            && Data(base64Encoded: sealed!)?.prefix(3) == Data("v10".utf8),
          "and seals the same every time, in Claude's own format, so a launcher can recognise it")
    check(ClaudeCodeEnvironment.seal(["B": "/x/y", "A": "1"], key: key)
            .flatMap { ClaudeCredentials.unseal($0, key: key) } == Data(#"{"A":"1","B":"/x/y"}"#.utf8),
          "variables are written compact and in order, slashes left alone, the way Claude writes them")

    func profile(_ name: String, _ object: [String: Any]?) -> URL {
        let url = support.appending(path: "Pool-" + name)
        try? fm.removeItem(at: url)
        try! fm.createDirectory(at: url, withIntermediateDirectories: true)
        if let object {
            try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
                .write(to: url.appending(path: PoolEnvironment.fileName))
        }
        return url
    }
    func seal(_ variables: [String: String]) -> String { ClaudeCodeEnvironment.seal(variables, key: key)! }
    func variables(_ value: String?) -> [String: String]? {
        value.flatMap { ClaudeCredentials.unseal($0, key: key) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
    }
    let lines = PoolEnvironment.lines

    let empty = profile("empty", nil)
    if let reading = ClaudeCodeEnvironment.read(empty, wanted: true, key: key) {
        check(!reading.holding && reading.entry.plain == nil && variables(reading.entry.pooled) == lines,
              "a Claude with no Code environment yet gets one holding just the two lines")
    } else { check(false, "a Claude with no Code environment yet gets one holding just the two lines") }

    let existing = ["FOO": "bar", "PATH_EXTRA": "/opt/x"]
    let kept = profile("kept", ["envVars": seal(existing), "tmpDirOverride": NSNull()])
    if let reading = ClaudeCodeEnvironment.read(kept, wanted: true, key: key) {
        check(!reading.holding && reading.entry.plain == seal(existing),
              "what a Claude already holds is recognised byte for byte")
        check(variables(reading.entry.pooled) == existing.merging(lines) { $1 },
              "and the lines go in beside its own variables, which stay as they were")
    } else { check(false, "what a Claude already holds is recognised byte for byte") }

    let holdingProfile = profile("holding", ["envVars": seal(existing.merging(lines) { $1 })])
    if let reading = ClaudeCodeEnvironment.read(holdingProfile, wanted: false, key: key) {
        check(reading.holding && variables(reading.entry.plain) == existing,
              "a Claude holding the lines can be given back exactly what it had without them")
    } else { check(false, "a Claude holding the lines can be given back exactly what it had without them") }
    let bare = profile("bare", ["envVars": seal(lines)])
    if let reading = ClaudeCodeEnvironment.read(bare, wanted: false, key: key), reading.holding {
        check(reading.entry.plain == nil, "and one that had nothing before gets nothing back")
    } else { check(false, "and one that had nothing before gets nothing back") }

    let ownProxy = ["https_proxy": "http://proxy.example:8080"]
    let corporate = profile("corporate", ["envVars": seal(ownProxy)])
    let corporateReading = ClaudeCodeEnvironment.read(corporate, wanted: true, key: key)
    check(corporateReading?.conflict == "HTTPS_PROXY" && corporateReading?.entry.wanted == false
            && corporateReading?.holding == false,
          "a proxy of the person's own is theirs, whatever its case, and is left alone")
    let scopedOwn = seal([:])
    let scoped = profile("scoped", ["envVars": scopedOwn,
                                    "scopedEnvVars": ClaudeCredentials.seal(
                                        Data(#"{"acct":{"scope":{"NODE_EXTRA_CA_CERTS":"/mine.pem"}}}"#.utf8),
                                        key: key)!])
    check(ClaudeCodeEnvironment.read(scoped, wanted: true, key: key)?.conflict == "NODE_EXTRA_CA_CERTS",
          "and so is a certificate set for one folder, which would win over the lines without a word")
    let garbled = profile("garbled", ["envVars": "not sealed at all"])
    check(ClaudeCodeEnvironment.read(garbled, wanted: true, key: key) == nil,
          "an environment that will not open is not read as an empty one")
    check(ClaudeCodeEnvironment.read(kept, wanted: true, key: Data(repeating: 9, count: 16)) == nil,
          "nor is one sealed with a key Graft does not have")
    let torn = profile("torn", ["envVars": seal(existing)])
    fm.createFile(atPath: torn.appending(path: PoolEnvironment.fileName + ".journal").path, contents: Data())
    check(ClaudeCodeEnvironment.read(torn, wanted: true, key: key) == nil,
          "nor one Claude was part way through writing")

    // The swap a launcher makes, which needs no key at all.
    func field(_ profile: URL) -> String? { PoolEnvironment.field(in: profile).value }
    func journal(_ entries: [URL: PoolEnvironment.Entry]) {
        var written = PoolEnvironment.Journal()
        for (url, entry) in entries { written.profiles[PoolEnvironment.key(for: url)] = entry }
        PoolEnvironment.writeJournal(written)
    }
    let swap = profile("swap", ["envVars": "P", "other": ["kept": true]])
    journal([swap: PoolEnvironment.Entry(wanted: true, plain: "P", pooled: "Q")])
    PoolEnvironment.settle(beforeOpening: swap) { true }
    check(field(swap) == "Q", "a Claude that wants the lines is given them as it opens")
    let rest = (try? JSONSerialization.jsonObject(with: Data(contentsOf: swap.appending(path: PoolEnvironment.fileName))))
        as? [String: Any]
    check((rest?["other"] as? [String: Bool])?["kept"] == true, "and nothing else in the file changes")
    let mode = (try? fm.attributesOfItem(atPath: swap.appending(path: PoolEnvironment.fileName).path))?[.posixPermissions] as? Int
    check(mode == 0o600, "which stays readable by this user alone")
    PoolEnvironment.settle(beforeOpening: swap) { false }
    check(field(swap) == "P", "a Claude whose relay cannot be started opens without the lines rather than without Claude Code")
    journal([swap: PoolEnvironment.Entry(wanted: false, plain: nil, pooled: "P")])
    var asked = false
    PoolEnvironment.settle(beforeOpening: swap) { asked = true; return true }
    check(field(swap) == nil && rest?["other"] != nil && !asked,
          "lines no longer wanted come out, a field that was not there before goes, and nobody asks after the relay")
    let edited = profile("edited", ["envVars": "edited since"])
    journal([edited: PoolEnvironment.Entry(wanted: true, plain: "P", pooled: "Q")])
    PoolEnvironment.settle(beforeOpening: edited) { true }
    check(field(edited) == "edited since", "an environment changed since Graft read it is left for Graft to read again")
    let waitingForRelay = profile("waitingForRelay", ["envVars": "P"])
    journal([waitingForRelay: PoolEnvironment.Entry(wanted: true, plain: "P", pooled: "Q")])
    PoolEnvironment.settle(beforeOpening: waitingForRelay) {
        try! Data(#"{"envVars":"newer"}"#.utf8).write(to: PoolEnvironment.file(in: waitingForRelay))
        return true
    }
    check(field(waitingForRelay) == "newer", "a change made while the launcher waits for the relay survives its reply")
    let tornSwap = profile("tornSwap", ["envVars": "P"])
    fm.createFile(atPath: tornSwap.appending(path: PoolEnvironment.fileName + ".journal").path, contents: Data())
    journal([tornSwap: PoolEnvironment.Entry(wanted: true, plain: "P", pooled: "Q")])
    PoolEnvironment.settle(beforeOpening: tornSwap) { true }
    try? fm.removeItem(at: tornSwap.appending(path: PoolEnvironment.fileName + ".journal"))
    check(field(tornSwap) == "P", "and so is one Claude was part way through writing")
    fm.createFile(atPath: PoolEnvironment.file(in: tornSwap).path + ".journal", contents: Data())
    _ = ClaudeCodeEnvironment.settle(wanted: [:], key: key, relay: nil, relayReady: true, running: { _ in false })
    try! fm.removeItem(atPath: PoolEnvironment.file(in: tornSwap).path + ".journal")
    PoolEnvironment.settle(beforeOpening: tornSwap) { true }
    check(field(tornSwap) == "P" && PoolEnvironment.readJournal().profiles[PoolEnvironment.key(for: tornSwap)]?.wanted == false,
          "stopping sharing during Claude's own write keeps the recovery pair but cancels adding the lines")

    // What removing Graft runs, as `graft-launch --stop-sharing`, with no key.
    let leftClosed = profile("leftClosed", ["envVars": "Q"])
    let leftOpen = profile("leftOpen", ["envVars": "Q2"])
    let leftEdited = profile("leftEdited", ["envVars": "edited since"])
    journal([leftClosed: PoolEnvironment.Entry(wanted: true, plain: "P", pooled: "Q"),
             leftOpen: PoolEnvironment.Entry(wanted: true, plain: nil, pooled: "Q2"),
             leftEdited: PoolEnvironment.Entry(wanted: true, plain: "P", pooled: "Q3")])
    let stillHeld = PoolEnvironment.takeOutLines { PoolEnvironment.key(for: $0) == PoolEnvironment.key(for: leftOpen) }
    check(field(leftClosed) == "P", "removing Graft gives a closed Claude back what it held before sharing")
    check(field(leftOpen) == "Q2" && field(leftEdited) == "edited since"
            && Set(stillHeld) == [PoolEnvironment.key(for: leftOpen), PoolEnvironment.key(for: leftEdited)],
          "and leaves an open one, and one changed since Graft read it, saying both may still point at the relay")
    check(PoolEnvironment.readJournal().profiles.values.allSatisfy { !$0.wanted },
          "while nothing is left wanting the lines, so a launcher left behind puts none back")
    let remembered = PoolEnvironment.readJournal()
    try? fm.removeItem(at: PoolEnvironment.journalFile)
    let stillOpen = PoolEnvironment.takeOutLines(remembered) { _ in false }
    check(field(leftOpen) == nil && stillOpen == [PoolEnvironment.key(for: leftEdited)]
            && !fm.fileExists(atPath: PoolEnvironment.journalFile.path),
          "a journal remembered after a zap took the file still serves, and is not written back")

    // A whole pass, as Graft runs it.
    PoolEnvironment.writeJournal(PoolEnvironment.Journal())
    let closed = profile("closed", ["envVars": seal(existing)])
    let opened = profile("open", ["envVars": seal(existing)])
    var states = ClaudeCodeEnvironment.settle(wanted: [closed: true, opened: true], key: key, relay: "/relay",
                                              relayReady: true, running: { $0 == opened })
    check(states[PoolEnvironment.key(for: closed)] == .on && variables(field(closed)) == existing.merging(lines) { $1 },
          "a closed Claude is given the lines straight away")
    check(states[PoolEnvironment.key(for: opened)] == .waiting && variables(field(opened)) == existing,
          "an open one is left alone until it next starts, and says so")
    check(PoolEnvironment.readJournal().relay == "/relay"
            && PoolEnvironment.readJournal().profiles[PoolEnvironment.key(for: opened)]?.wanted == true,
          "which is the launcher's to do, from what Graft left it")
    states = ClaudeCodeEnvironment.settle(wanted: [:], key: key, relay: "/relay", relayReady: true,
                                          running: { _ in false })
    check(states[PoolEnvironment.key(for: closed)] == .off && states[PoolEnvironment.key(for: opened)] == .off
            && variables(field(closed)) == existing && variables(field(opened)) == existing,
          "a Claude that stops borrowing has its own environment back, exactly")
    check(PoolEnvironment.readJournal().profiles.isEmpty, "and nothing is left for a launcher to do")
    states = ClaudeCodeEnvironment.settle(wanted: [closed: true], key: key, relay: nil, relayReady: false,
                                          running: { _ in false })
    check(states[PoolEnvironment.key(for: closed)] == .waiting && variables(field(closed)) == existing,
          "with no relay to send it to, a Claude is not pointed at one")
    _ = ClaudeCodeEnvironment.settle(wanted: [:], key: key, relay: nil, relayReady: false, running: { _ in false })

    do {
        let previous = Graft.applicationSupportOverride
        Graft.applicationSupportOverride = root.appending(path: "Custom pool settings")
        defer { Graft.applicationSupportOverride = previous }
        let store = ShortcutStore()
        var item = Shortcut(name: "Portable", source: .own)
        let location = root.appending(path: "Other drive")
        try fm.createDirectory(at: location, withIntermediateDirectories: false)
        let base = try ProfileBase(choosing: location, owner: item.id)
        item.profileBase = base
        item.installedName = item.name
        let portable = item.profileDir
        try base.create(portable)
        store.shortcuts = [item]
        let path = PoolEnvironment.key(for: portable)
        let environmentFile = PoolEnvironment.file(in: portable)
        try JSONSerialization.data(withJSONObject: ["envVars": seal(existing)]).write(to: environmentFile)
        func settlePortable(_ wants: [URL: Bool]) -> ClaudeCodeEnvironment.State? {
            ClaudeCodeEnvironment.settle(wanted: wants, key: key, relay: nil, relayReady: true, running: { _ in false })[path]
        }
        check(settlePortable([portable: true]) == .on && PoolEnvironment.readJournal().profiles[path]?.customBase == base,
              "sharing keeps the original custom profile's proof with its environment")
        let pooled = try Data(contentsOf: environmentFile)
        let moved = base.url.appending(path: "Saved portable profile")
        try fm.moveItem(at: portable, to: moved)
        store.shortcuts = []
        check(settlePortable([:]) == .unreadable && PoolEnvironment.readJournal().profiles[path]?.wanted == false
                && !Graft.exists(portable), "a missing custom profile keeps its undo entry without being recreated")
        try fm.copyItem(at: moved, to: portable)
        PoolEnvironment.settle(beforeOpening: portable) { true }
        _ = PoolEnvironment.takeOutLines { _ in false }
        check(settlePortable([:]) == .unreadable && (try? Data(contentsOf: environmentFile)) == pooled,
              "neither a launcher, uninstall nor a sharing pass changes a substitute profile with a copied receipt")
        try fm.removeItem(at: portable)
        try fm.moveItem(at: moved, to: portable)
        check(settlePortable([:]) == .off && variables(field(portable)) == existing
                && PoolEnvironment.readJournal().profiles[path] == nil,
              "only the original profile gets its environment back, even after shortcut removal")
    } catch {
        check(false, "custom profile environments finish their round trip: \(error)")
    }

    // A value of the person's own set beside the lines after they went in:
    // the line of Graft's that is left is still Graft's, and still keeps the
    // relay up while that Claude is open.
    let ownCertificate = ["NODE_EXTRA_CA_CERTS": "/mine.pem"]
    let beside = profile("beside", ["envVars": seal(existing.merging(ownCertificate) { $1 }
        .merging([PoolEnvironment.proxyName: PoolEnvironment.proxyValue]) { $1 })])
    let besideReading = ClaudeCodeEnvironment.read(beside, wanted: true, key: key)
    check(besideReading?.holding == true && besideReading?.conflict == "NODE_EXTRA_CA_CERTS"
            && variables(besideReading?.entry.plain) == existing.merging(ownCertificate) { $1 },
          "a line of Graft's beside a certificate of the person's own is still Graft's to take out")
    states = ClaudeCodeEnvironment.settle(wanted: [beside: true], key: key, relay: "/relay", relayReady: true,
                                          running: { $0 == beside })
    check(states[PoolEnvironment.key(for: beside)] == .conflict("NODE_EXTRA_CA_CERTS", holding: true)
            && states[PoolEnvironment.key(for: beside)]?.holdsLines == true
            && PoolEnvironment.readJournal().profiles[PoolEnvironment.key(for: beside)] != nil,
          "and while that Claude is open it says why it is not shared and keeps the relay up")
    states = ClaudeCodeEnvironment.settle(wanted: [:], key: key, relay: "/relay", relayReady: true,
                                          running: { PoolEnvironment.key(for: $0) == PoolEnvironment.key(for: beside) })
    check(states[PoolEnvironment.key(for: beside)] == .leaving,
          "even once nothing is lent to it any more")
    states = ClaudeCodeEnvironment.settle(wanted: [beside: true], key: key, relay: "/relay", relayReady: true,
                                          running: { _ in false })
    check(states[PoolEnvironment.key(for: beside)] == .conflict("NODE_EXTRA_CA_CERTS", holding: false)
            && variables(field(beside)) == existing.merging(ownCertificate) { $1 },
          "once it closes the proxy comes out and the person's certificate stays")
    let lone = profile("lone", ["envVars": seal(existing.merging(
        [PoolEnvironment.proxyName: PoolEnvironment.proxyValue]) { $1 })])
    states = ClaudeCodeEnvironment.settle(wanted: [lone: false], key: key, relay: "/relay", relayReady: true,
                                          running: { $0 == lone })
    check(states[PoolEnvironment.key(for: lone)] == .leaving,
          "a proxy of Graft's left alone after the certificate was deleted still counts as pointing at the relay")
    states = ClaudeCodeEnvironment.settle(wanted: [lone: false], key: key, relay: "/relay", relayReady: true,
                                          running: { _ in false })
    check(states[PoolEnvironment.key(for: lone)] == .off && variables(field(lone)) == existing,
          "and comes out when that Claude closes, though no finished value matched it")
    _ = profile("lone", ["envVars": seal(existing.merging(
        [PoolEnvironment.proxyName: PoolEnvironment.proxyValue]) { $1 })])
    states = ClaudeCodeEnvironment.settle(wanted: [lone: true], key: key, relay: "/relay", relayReady: true,
                                          running: { _ in false })
    check(states[PoolEnvironment.key(for: lone)] == .on && variables(field(lone)) == existing.merging(lines) { $1 },
          "while a Claude still borrowing has the pair made whole")
    _ = ClaudeCodeEnvironment.settle(wanted: [:], key: key, relay: nil, relayReady: false, running: { _ in false })

    // A copy Claude made of the lines for one folder, which it lays over the
    // profile-wide ones and which would otherwise outlive them.
    func scopedField(_ object: [String: Any]) -> String {
        ClaudeCredentials.seal(try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), key: key)!
    }
    func scopedVariables(_ profile: URL) -> [String: Any]? {
        let outer = (try? JSONSerialization.jsonObject(
            with: Data(contentsOf: profile.appending(path: PoolEnvironment.fileName)))) as? [String: Any]
        return (outer?[PoolEnvironment.scopedField] as? String)
            .flatMap { ClaudeCredentials.unseal($0, key: key) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    let copiedScopes: [String: Any] = ["acct": [":machine:builtin_local": lines.merging(["FOO": "bar"]) { $1 },
                                                "builtin_local": ["OWN": "1"]]]
    let copied = profile("copied", ["envVars": seal(existing), "scopedEnvVars": scopedField(copiedScopes)])
    check(ClaudeCodeEnvironment.holdsLines(copied, key: key),
          "lines copied into a folder's own environment still point Claude Code at the relay")
    states = ClaudeCodeEnvironment.settle(wanted: [copied: false], key: key, relay: "/relay", relayReady: true,
                                          running: { $0 == copied })
    check(states[PoolEnvironment.key(for: copied)] == .leaving
            && PoolEnvironment.readJournal().profiles[PoolEnvironment.key(for: copied)] != nil,
          "so a Claude holding them that way keeps the relay, until it closes")
    states = ClaudeCodeEnvironment.settle(wanted: [copied: false], key: key, relay: "/relay", relayReady: true,
                                          running: { _ in false })
    let scopesAfter = scopedVariables(copied)?["acct"] as? [String: [String: String]]
    check(states[PoolEnvironment.key(for: copied)] == .off
            && scopesAfter?[":machine:builtin_local"] == ["FOO": "bar"]
            && scopesAfter?["builtin_local"] == ["OWN": "1"]
            && variables(field(copied)) == existing,
          "and once it closes the copies come out, leaving everything else in every folder as it was")
    _ = ClaudeCodeEnvironment.settle(wanted: [:], key: key, relay: nil, relayReady: false, running: { _ in false })

    let invalidLifetimes: [Any] = [true, "invalid", Double.infinity, -30.0, 1e100, NSNull()]
    check(AccountSignIn.grantedLifetime(nil) == Double(AccountSignIn.lifetime)
            && AccountSignIn.grantedLifetime(3600) == 3600
            && invalidLifetimes.allSatisfy { AccountSignIn.grantedLifetime($0) == nil },
          "an invalid lifetime cannot turn into a year of access or an impossible date")
    let requested = AccountSignIn.scopes
    check(AccountSignIn.grantedScopes(nil, requested: requested) == requested
            && AccountSignIn.grantedScopes("user:inference", requested: requested) == [AccountSignIn.scope],
          "a missing list keeps the requested permissions and a narrower answer keeps only what was granted")
    let insufficient: [Any] = ["user:profile", "user:inference-extra", "", NSNull(), ["user:inference"]]
    check(insufficient.allSatisfy { AccountSignIn.grantedScopes($0, requested: requested) == nil },
          "an answer without permission for model requests cannot replace the saved login")
    let verifier = AccountSignIn.randomToken()
    check(verifier.count == 43 && !verifier.contains { "+/=".contains($0) },
          "a sign-in's secrets are thirty-two random bytes, written the way a URL can carry them")
    let authorize = AccountSignIn.authorizeURL(redirect: "http://localhost:4321/callback", verifier: verifier,
                                               state: "st")
    let query = URLComponents(url: authorize, resolvingAgainstBaseURL: false)?.queryItems ?? []
    func item(_ name: String) -> String? { query.first { $0.name == name }?.value }
    check(authorize.host == "claude.com" && item("scope") == "user:inference user:profile"
            && item("redirect_uri") == "http://localhost:4321/callback" && item("state") == "st"
            && item("client_id") == AccountSignIn.clientID,
          "an account is signed in for model requests and its own usage, back to this Mac")
    let narrow = AccountSignIn.authorizeURL(redirect: "http://localhost:4321/callback", verifier: verifier,
                                            state: "st", scopes: [AccountSignIn.scope])
    check(URLComponents(url: narrow, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "scope" }?.value == "user:inference",
          "and for model requests alone when the wider login is not granted")
    check(AccountSignIn.Failure.refused(400, nil).isOfTheGrant && AccountSignIn.Failure.shortLived.isOfTheGrant
            && !AccountSignIn.Failure.ownAccount.isOfTheGrant && !AccountSignIn.Failure.otherAccount.isOfTheGrant
            && !AccountSignIn.Failure.cancelled.isOfTheGrant && !AccountSignIn.Failure.keychain.isOfTheGrant,
          "only a refusal of what was asked for is asked again for less")
    check(!AccountSignIn.Failure.refused(0, nil).isOfTheGrant && !AccountSignIn.Failure.refused(503, nil).isOfTheGrant
            && !AccountSignIn.Failure.refused(429, nil).isOfTheGrant && AccountSignIn.Failure.refused(403, nil).isOfTheGrant,
          "and no answer at all, or a service in trouble, is not taken for one")
    let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    check(item("code_challenge") == challenge && item("code_challenge_method") == "S256",
          "and the code that comes back is worth nothing without the secret that stayed here")
    check(!authorize.absoluteString.contains(verifier), "which never leaves this Mac")
    check(AccountSignIn.page("<b>&").contains("&lt;b&gt;&amp;"), "the page the browser comes back to shows text, never markup")

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func sources(_ folder: String) -> [String] {
        let directory = repo.appending(path: folder)
        let names = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(".swift") }
            .compactMap { try? String(contentsOf: directory.appending(path: $0), encoding: .utf8) }
    }
    let everything = sources("Sources/App") + sources("Sources/Relay") + sources("Sources/Shared")
    let named = ["Sources/App", "Sources/Relay", "Sources/Shared"].flatMap { folder in
        ((try? fm.contentsOfDirectory(atPath: repo.appending(path: folder).path)) ?? [])
            .filter { name in
                (try? String(contentsOf: repo.appending(path: folder).appending(path: name), encoding: .utf8))?
                    .contains("ccd-environment-config") == true
            }
    }
    check(!everything.isEmpty && named == ["PoolEnvironment.swift"],
          "Claude's Code environment is named in one place, and only that place writes it")
    let signInSource = sources("Sources/App").first { $0.contains("final class AccountSignIn") } ?? ""
    check(!signInSource.isEmpty && !signInSource.contains("\"refresh_token\""),
          "the refresh token a sign-in returns is never read")
    let notes = sources("Sources/Relay").flatMap { $0.components(separatedBy: "\n") }
        .filter { $0.contains("Diagnostics.note") }
    check(!notes.isEmpty && notes.allSatisfy { !$0.lowercased().contains("token") && !$0.lowercased().contains("bearer") },
          "the relay never writes a login into the diagnostics log")
}

section("The conversation on screen")

do {
    let now = Date()
    func chat(_ id: String, quiet: TimeInterval = 0, focused: TimeInterval? = nil, typed: TimeInterval? = nil,
              begun: TimeInterval? = nil, servedBy: String? = "main", assigned: String? = nil)
        -> UsagePoolController.Chat {
        UsagePoolController.Chat(id: id, title: nil, claude: "main", servedBy: servedBy, assigned: assigned,
                                 choices: ["main", "c2"], lastAt: now.addingTimeInterval(-quiet), passedOver: false,
                                 startedAt: begun.map { now.addingTimeInterval(-$0) },
                                 focusedAt: focused.map { now.addingTimeInterval(-$0) },
                                 promptedAt: typed.map { now.addingTimeInterval(-$0) })
    }
    func focus(_ session: String, _ ago: TimeInterval) -> UsagePoolController.Focus {
        UsagePoolController.Focus(session: session, at: now.addingTimeInterval(-ago))
    }
    check(UsagePoolController.current([chat("a", typed: 5), chat("b", quiet: 900, focused: 60)],
                                      focused: focus("b", 60), now: now)?.id == "b",
          "the bar names the conversation Claude last brought on screen, whatever was typed elsewhere")
    var twin = chat("a", focused: 10), other = chat("b", focused: 30)
    twin.title = "Is 391 prime?"
    other.title = "Is 391 prime?"
    check(UsagePoolController.current([twin, other], focused: focus("a", 10), now: now)?.id == "a"
            && UsagePoolController.current([twin, other], focused: focus("b", 5), now: now)?.id == "b",
          "two conversations with one name are told apart by their session, never their title")
    check(UsagePoolController.current([chat("a", quiet: 3 * 3600, focused: 3 * 3600)],
                                      focused: focus("a", 3 * 3600), now: now)?.id == "a",
          "and goes on naming it however long it has been quiet")
    check(UsagePoolController.current([chat("a", focused: 300, typed: 30)], focused: focus("x", 2), now: now) == nil,
          "a conversation on screen that the bar may not name names nothing, rather than the one before it")
    let unsent = UsagePoolController.Focus(session: "old", at: now.addingTimeInterval(-2), title: "Before sharing began")
    let alone = UsagePoolController.uncarried(unsent, in: "main", carried: [], choices: ["main", "c2"], assigned: nil)
    check(alone?.title == "Before sharing began" && alone?.carried == false
            && UsagePoolController.current([chat("a", focused: 300, typed: 30)] + [alone].compactMap { $0 },
                                           focused: unsent, now: now)?.id == "old",
          "a conversation opened that the relay has not carried is named from its record")
    check(alone.map(UsagePoolController.answeringKey) == .some(nil)
            && NewChatTicker.text(title: alone?.title, account: nil) == "Before sharing began"
            && NewChatTicker.spoken(title: alone?.title, account: nil) == "Conversation on screen “Before sharing began”",
          "by its title alone, since no account has answered it")
    var archivedUnsent = unsent
    archivedUnsent.putAway = true
    let carriedOld = PoolSession(id: "old", from: "main", servedBy: "main", lastAt: now, requests: 1, model: nil,
                                 passedOver: [])
    func carried(_ id: String, by account: String?, at: Date) -> PoolSession {
        PoolSession(id: id, from: "main", servedBy: account, lastAt: at, requests: 1, model: nil, passedOver: [])
    }
    let yesterday = now.addingTimeInterval(-86_400)
    let remembered = UsagePoolController.holders(
        ["left": .init(to: "gone", at: yesterday), "quiet": .init(to: "main", at: yesterday)],
        hearing: [carried("busy", by: "c2", at: now), carried("unanswered", by: nil, at: now)], known: ["main", "c2"])
    check(remembered == ["quiet": .init(to: "main", at: yesterday), "busy": .init(to: "c2", at: now)],
          "the account that answered each conversation is kept for the next relay, and one no longer here is not")
    check(UsagePoolController.holders(remembered, hearing: [carried("busy", by: "c2", at: now.addingTimeInterval(600))],
                                      known: ["main", "c2"]) == remembered
            && UsagePoolController.holders(remembered, hearing: [carried("busy", by: "main", at: now.addingTimeInterval(600))],
                                           known: ["main", "c2"])["busy"]?.to == "main",
          "a conversation still in use is not written again on every pass, and one that moved is")
    let crowd = (0..<300).map { carried("s\($0)", by: "main", at: now.addingTimeInterval(Double($0))) }
    let capped = UsagePoolController.holders([:], hearing: crowd, known: ["main"])
    check(capped.count == UsagePoolController.holdersKept && capped["s299"] != nil && capped["s0"] == nil,
          "only the newest conversations are kept, so the list handed over stays small")
    let chosen = UsageSharing.Assignment(to: "c2", at: now.addingTimeInterval(-60))
    check(UsagePoolController.passedOver(carried("moved", by: "main", at: now), choice: chosen)
            && !UsagePoolController.passedOver(carried("moved", by: "main", at: now.addingTimeInterval(-120)), choice: chosen),
          "a conversation answered elsewhere since it was moved says so, and one not answered since still names the choice")
    check(!UsagePoolController.passedOver(carried("moved", by: "main", at: now), choice: chosen, account: { _ in "one" })
            && !UsagePoolController.passedOver(carried("moved", by: "c2", at: now), choice: chosen),
          "an account answering under its other name is the account chosen")
    let fableFigures = Graft.Usage(fiveHour: 10, week: 20, organization: nil, sampled: now, fable: 100, fableReset: now)
    check(UsagePoolController.modelWindows(fableFigures) == ["fable": PoolLimits.Window(used: 1, reset: now)]
            && UsagePoolController.modelWindows(Graft.Usage(fiveHour: 10, week: 20, organization: nil, sampled: now)) == nil,
          "the week Fable has of its own is told to the relay as a fraction, and an account without one tells nothing")
    check(UsagePoolController.uncarried(archivedUnsent, in: "main", carried: [], choices: [], assigned: nil) == nil
            && UsagePoolController.uncarried(unsent, in: "main", carried: [carriedOld], choices: [], assigned: nil) == nil,
          "but not once it is put away, nor when the relay carried it and its own row decides")
    check(UsagePoolController.current([chat("a", typed: 5)], focused: focus("x", 600), now: now)?.id == "a",
          "one typed into since the last focus Claude recorded is the one on screen")
    check(UsagePoolController.current([chat("a", typed: 120), chat("b", begun: 30)], now: now)?.id == "b",
          "with no word from Claude, the conversation begun or typed into last is named")
    check(UsagePoolController.current([chat("a", quiet: 60), chat("b", quiet: 10)], now: now)?.id == "b",
          "and with nothing to say even that, the one that last heard back")
    check(UsagePoolController.current([chat("a", quiet: 31 * 60, typed: 31 * 60)], now: now) == nil,
          "a conversation quiet for half an hour is not guessed to be on screen")

    let pool = UsagePoolController()
    check(UsagePoolController.answeringKey(chat("a", servedBy: "main", assigned: "c2")) == "c2",
          "a conversation just moved names the account it was moved to, before that account has answered")
    var refused = chat("a", servedBy: "main", assigned: "c2")
    refused.passedOver = true
    check(UsagePoolController.answeringKey(refused) == "main"
            && UsagePoolController.answeringKey(chat("a", servedBy: "main")) == "main",
          "and the one that answered in its place once it had no room, as for one left to the ranking")
    // The bar's figure is the answering account's, found among the names the
    // Claude in front lists, which need not be the name the relay used.
    let uuids = ["main": "u-main", "c2": "u-two", "account:work": "u-work", "account:again": "u-two"]
    let names = ["main", "c2", "account:work"]
    check(UsagePoolController.answering(chat("a", servedBy: "account:work"), among: names, account: { uuids[$0] })
            == "account:work",
          "a conversation answered by an account signed in here has that account's figure beside it")
    check(UsagePoolController.answering(chat("a", servedBy: "account:again"), among: names, account: { uuids[$0] })
            == "c2",
          "an account the relay knows by another of its names is found by the account itself")
    check(UsagePoolController.answering(chat("a", servedBy: "main", assigned: "account:work"), among: names,
                                        account: { uuids[$0] }) == "account:work",
          "a conversation just moved shows the figure of the account it was moved to")
    check(UsagePoolController.answering(chat("a", servedBy: nil), among: names, account: { uuids[$0] }) == nil
            && UsagePoolController.answering(nil, among: names, account: { uuids[$0] }) == nil
            && UsagePoolController.answering(chat("a", servedBy: "gone"), among: names, account: { uuids[$0] }) == nil,
          "and with nobody known to answer, the Claude in front keeps its own figure")

    var elsewhere = chat("b", servedBy: "account:work")
    elsewhere.claude = "c2"
    check(UsagePoolController.spent([chat("a", servedBy: "account:work")], open: ["main"],
                                    account: { uuids[$0] }, now: now) == ["u-work"],
          "an account answering a conversation in an open Claude is being spent")
    check(UsagePoolController.spent([elsewhere, chat("a", quiet: 31 * 60, servedBy: "account:work")], open: ["main"],
                                    account: { uuids[$0] }, now: now).isEmpty,
          "one whose Claude has closed, or whose conversation went quiet half an hour ago, is not")
    check(UsagePoolController.spent([chat("a", servedBy: "stranger")], open: ["main"],
                                    account: { uuids[$0] }, now: now) == ["stranger"],
          "and an account whose owner is not known yet still counts, by its own name")

    check(pool.automaticTitle(chat("a", servedBy: "main")) == "Automatic · now Claude",
          "Automatic says which account it has settled on")
    check(pool.automaticTitle(chat("a", servedBy: "c2", assigned: "c2")) == "Automatic"
            && pool.automaticTitle(chat("a", servedBy: nil)) == "Automatic",
          "and only that, once an account is chosen or before anyone has answered")

    let typed = #"{"model":"m","messages":[{"role":"user","content":[{"type":"text","text":"Is 391 prime?"}]}],"thread":{"type":"create"}}"#
    let lone = #"{"model":"m","messages":[{"role":"user","content":"Name this conversation: Is 391 prime?"}]}"#
    let toolAnswer = #"{"model":"m","thread":{"id":"t"},"messages":[{"role":"user","content":"Is 391 prime?"},"#
        + #"{"role":"assistant","content":[{"type":"tool_use","id":"u"}]},"#
        + #"{"role":"user","content":[{"type":"tool_result","tool_use_id":"u","content":"17 x 23"}]}]}"#
    let nextTurn = #"{"model":"m","thread":{"id":"t"},"messages":[{"role":"user","content":[{"type":"tool_result","tool_use_id":"u","content":"17 x 23"}]},"#
        + #"{"role":"assistant","content":"No: 17 x 23."},{"role":"user","content":"And 397?"}]}"#
    let aside = #"{"model":"m","messages":[{"role":"user","content":"Is 391 prime?"},"#
        + #"{"role":"assistant","content":"No."},{"role":"user","content":"Name this conversation."}]}"#
    check(PoolRequest.startsTurn(body: Data(typed.utf8)) && PoolRequest.startsTurn(body: Data(nextTurn.utf8)),
          "a conversation's first message and a turn typed on its thread are a person typing")
    check(!PoolRequest.startsTurn(body: Data(toolAnswer.utf8)),
          "Claude Code carrying on with a tool's answer is not")
    check(!PoolRequest.startsTurn(body: Data(aside.utf8)),
          "nor is a short request made beside a conversation, which carries no thread")
    check(!PoolRequest.startsTurn(body: Data(lone.utf8)),
          "nor a lone message with no thread, as likely a title asked for as a first message")

    let older = #"{"id":"s","from":"c2","lastAt":0,"requests":1,"passedOver":[]}"#
    let read = try? JSONDecoder().decode(PoolSession.self, from: Data(older.utf8))
    check(read != nil && read?.startedAt == nil && read?.promptedAt == nil,
          "a relay from before conversations were marked new or typed into is still read")

    // Two Claudes whose chats are shared, laid out as Claude keeps them.
    let mainProfile = root.appending(path: "on-screen/Claude")
    let otherProfile = root.appending(path: "on-screen/Claude-2")
    func store(_ profile: URL) -> URL {
        let dir = profile.appending(path: "claude-code-sessions/\(ownerAccount)/\(ownerOrg)")
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    func record(_ profile: URL, _ name: String, session: String, title: String? = nil,
                archived: Bool = false, focused: TimeInterval? = nil, startedBy: [String: Any]? = nil) {
        var json: [String: Any] = ["sessionId": "local_\(name)", "cliSessionId": session, "isArchived": archived]
        if let title { json["title"] = title }
        if let startedBy { json["spawnedFrom"] = startedBy }
        if let focused { json["lastFocusedAt"] = Int(now.addingTimeInterval(-focused).timeIntervalSince1970 * 1000) }
        try! JSONSerialization.data(withJSONObject: json).write(to: store(profile).appending(path: "local_\(name).json"))
    }
    func gone(_ profile: URL, _ name: String) {
        try? fm.removeItem(at: store(profile).appending(path: "local_\(name).json"))
    }
    record(mainProfile, "r-open", session: "s-open", title: "Is 391 prime?", focused: 60)
    record(otherProfile, "r-open", session: "s-open", title: "Is 391 prime?", archived: true)
    record(mainProfile, "r-earlier", session: "s-earlier", title: "Earlier", focused: 300)
    record(mainProfile, "r-archived", session: "s-archived", title: "Old idea", archived: true, focused: 600)
    record(mainProfile, "s-marked", session: "s-marked", title: "Filed by Graft")
    try! Data("1762600000000".utf8).write(to: store(mainProfile).appending(path: "deleted_s-marked"))
    record(mainProfile, "r-deleted", session: "s-deleted", title: "Throwaway")
    record(mainProfile, "r-mirrored", session: "s-mirrored", title: "Mirrored")
    record(otherProfile, "r-mirrored", session: "s-mirrored", title: "Mirrored")
    let stash = mainProfile.appending(path: "claude-code-sessions/\(ownerAccount)/.\(ownerOrg)\(Graft.stashSuffix)")
    try! fm.createDirectory(at: stash, withIntermediateDirectories: true)
    try! JSONSerialization.data(withJSONObject: ["cliSessionId": "s-deleted", "title": "Stashed"])
        .write(to: stash.appending(path: "local_r-stashed.json"))
    let projects = Graft.claudeProjects.appending(path: "-Users-test-on-screen")
    try! fm.createDirectory(at: projects, withIntermediateDirectories: true)
    try! (#"{"type":"user","message":{"role":"user","content":"hi"},"sessionId":"s-untitled"}"# + "\n"
          + #"{"type":"custom-title","customTitle":"Prime \"numbers\" — checked","sessionId":"s-untitled"}"#)
        .write(to: projects.appending(path: "s-untitled.jsonl"), atomically: true, encoding: .utf8)

    let sessions = ["s-open", "s-earlier", "s-archived", "s-marked", "s-deleted", "s-mirrored", "s-untitled"].map {
        PoolSession(id: $0, from: "main", servedBy: "main", lastAt: now, requests: 1, model: nil,
                    passedOver: [])
    }
    let profiles = [("main", mainProfile), ("c2", otherProfile)]
    let first = pool.lookUpRecords(sessions, profiles: profiles, now: now)
    let open = first.filed["s-open"]
    check(open?.title == "Is 391 prime?" && open?.archived == false && open?.gone == false,
          "a conversation is named by the record its Claude keeps")
    check(open?.focusedAt.map { abs($0.timeIntervalSince(now.addingTimeInterval(-60))) < 0.01 } == true
            && first.focused["main"] == UsagePoolController.Focus(session: "s-open", at: open!.focusedAt!,
                                                                  title: "Is 391 prime?"),
          "and the one Claude focused last is read from the milliseconds Claude writes, with its title")
    check(first.filed["s-archived"]?.archived == true,
          "a conversation archived in its sidebar is put away")
    check(open?.archived == false,
          "a copy archived in a Claude that shares the chats does not put away the one in its own")
    check(first.filed["s-marked"]?.gone == true,
          "a record of Graft's with a deletion marker beside it is gone at once")
    check(first.filed["s-untitled"]?.title == "Prime \"numbers\" — checked",
          "a conversation with no record yet takes its title from the transcript, quotes and dashes whole")
    check(first.filed["s-deleted"]?.title == "Throwaway",
          "a stash beside the store is not read as a record")

    // The command line keeps no records, so its transcripts say what it holds.
    try! (#"{"type":"user","message":{"role":"user","content":"hi"},"sessionId":"s-terminal"}"# + "\n")
        .write(to: projects.appending(path: "s-terminal.jsonl"), atomically: true, encoding: .utf8)
    let terminalPool = UsagePoolController()
    try! (#"{"type":"user","message":{"role":"user","content":"hi"},"sessionId":"s-earlier"}"# + "\n")
        .write(to: projects.appending(path: "s-earlier.jsonl"), atomically: true, encoding: .utf8)
    let fromCommandLine = ["s-terminal", "s-titling", "s-earlier"].map {
        PoolSession(id: $0, from: UsagePoolController.commandLineKey, servedBy: "main", lastAt: now, requests: 1,
                    model: nil, passedOver: [])
    }
    let unrecorded = PoolSession(id: "s-unrecorded", from: "main", servedBy: "main", lastAt: now, requests: 1,
                                 model: nil, passedOver: [])
    let commandLine = terminalPool.lookUpRecords(fromCommandLine + [unrecorded], profiles: profiles, now: now)
    check(commandLine.filed["s-terminal"]?.noTranscript == false,
          "a conversation from the command line that kept a transcript is listed")
    check(commandLine.filed["s-titling"]?.noTranscript == true,
          "a call that kept none, as an app makes to name a thread, is no conversation to list")
    check(commandLine.filed["s-unrecorded"]?.noTranscript == false,
          "and a conversation in Claude is not judged by its transcript")
    check(commandLine.filed["s-earlier"]?.noTranscript == false && commandLine.filed["s-earlier"]?.title == "Earlier",
          "one resumed in a terminal from Claude's sidebar is found by its transcript and keeps its record's title")

    // The relay sees a command line's first call a few seconds before its transcript is written.
    let beginning = PoolSession(id: "s-beginning", from: UsagePoolController.commandLineKey, servedBy: "main",
                                lastAt: now, requests: 1, model: nil, passedOver: [], startedAt: now)
    let longRunning = PoolSession(id: "s-long-running", from: UsagePoolController.commandLineKey, servedBy: "main",
                                  lastAt: now, requests: 1, model: nil, passedOver: [])
    let beforeWritten = terminalPool.lookUpRecords([beginning, longRunning], profiles: profiles, now: now)
    check(beforeWritten.filed["s-beginning"]?.noTranscript == true && beforeWritten.awaiting == ["s-beginning"],
          "a transcript is waited for only for a command line conversation the relay saw begin")
    for id in ["s-beginning", "s-long-running"] {
        try! (#"{"type":"user","message":{"role":"user","content":"hii"},"sessionId":"\#(id)"}"# + "\n")
            .write(to: projects.appending(path: "\(id).jsonl"), atomically: true, encoding: .utf8)
    }
    let changed = ["s-long-running.jsonl", "s-beginning/subagents/agent-s-beginning.jsonl", "s-beginning.jsonl"]
        .map { projects.appending(path: $0).path }
    let written = TranscriptWatch.sessions(in: changed, awaited: beforeWritten.awaiting)
    check(written.map(\.0) == ["s-beginning"],
          "a change in the transcripts folder is matched to the conversation awaited by the file's name alone")
    for (session, url) in written { terminalPool.transcriptWritten(session, at: url) }
    let afterWritten = terminalPool.lookUpRecords([beginning, longRunning], profiles: profiles,
                                                  now: now.addingTimeInterval(6))
    check(afterWritten.filed["s-beginning"]?.noTranscript == false && afterWritten.awaiting.isEmpty,
          "once its transcript is written it is listed on the next look, not a minute later, and no longer waited for")
    check(afterWritten.filed["s-long-running"]?.noTranscript == true,
          "while one the relay did not see begin is still looked for once a minute")
    let quiet = PoolSession(id: "s-quiet", from: UsagePoolController.commandLineKey, servedBy: "main",
                            lastAt: now, requests: 1, model: nil, passedOver: [], startedAt: now)
    check(terminalPool.lookUpRecords([quiet], profiles: profiles, now: now.addingTimeInterval(180)).awaiting.isEmpty,
          "and a call that keeps no transcript is not waited for past its first two minutes")

    gone(mainProfile, "r-deleted")
    gone(mainProfile, "r-mirrored")
    let second = pool.lookUpRecords(sessions, profiles: profiles, now: now)
    check(second.filed["s-deleted"]?.gone == false,
          "a record caught missing once may be in the middle of being rewritten, so nothing is gone yet")
    let third = pool.lookUpRecords(sessions, profiles: profiles, now: now)
    check(third.filed["s-deleted"]?.gone == true,
          "a record seen before and missing on two passes was deleted from its sidebar")
    check(third.filed["s-mirrored"]?.gone == true,
          "and a copy still in a Claude that shares the chats does not keep it")

    gone(mainProfile, "r-open")
    let afterDelete = pool.lookUpRecords(sessions, profiles: profiles, now: now)
    check(afterDelete.focused["main"]?.session == "s-open"
            && UsagePoolController.current([chat("s-earlier", focused: 300)],
                                           focused: afterDelete.focused["main"], now: now) == nil,
          "deleting the conversation on screen names nothing, never the one focused before it")

    gone(mainProfile, "r-earlier")
    let org = store(mainProfile)
    try! fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: org.path)
    _ = pool.lookUpRecords(sessions, profiles: profiles, now: now)
    let unopened = pool.lookUpRecords(sessions, profiles: profiles, now: now)
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: org.path)
    check(unopened.filed["s-earlier"]?.gone == false && unopened.focused["main"]?.session == "s-open",
          "a store that will not open hides nothing, and what it held last still stands")

    // Two Claudes whose stores the mirror keeps alike, the second one used last.
    let mirrorPool = UsagePoolController()
    let here = root.appending(path: "mirror-focus/Claude"), there = root.appending(path: "mirror-focus/Claude-2")
    let pair = [("main", here), ("c2", there)]
    record(here, "m-a", session: "m-a", title: "Here", focused: 120)
    record(there, "m-a", session: "m-a", title: "Here", focused: 120)
    _ = mirrorPool.lookUpRecords([], profiles: pair, now: now)
    record(there, "m-b", session: "m-b", title: "There", focused: 30)
    let seenThere = mirrorPool.lookUpRecords([], profiles: pair, now: now)
    record(here, "m-b", session: "m-b", title: "There", focused: 30)
    let copiedHere = mirrorPool.lookUpRecords([], profiles: pair, now: now)
    check(seenThere.focused["c2"]?.session == "m-b" && copiedHere.focused["c2"]?.session == "m-b"
            && copiedHere.focused["main"]?.session == "m-a",
          "a focus the mirror copies in from another Claude is that Claude's, and this one still shows its own")
    record(there, "m-a", session: "m-a", title: "Here", focused: 20)
    _ = mirrorPool.lookUpRecords([], profiles: pair, now: now)
    record(here, "m-a", session: "m-a", title: "Here, renamed", focused: 20)
    let overwritten = mirrorPool.lookUpRecords([], profiles: pair, now: now)
    check(overwritten.focused["main"]?.session == "m-a" && overwritten.focused["main"]?.putAway == false
            && overwritten.focused["main"]?.title == "Here, renamed",
          "and keeps showing it when the mirror writes another Claude's focus over its record")
    record(here, "m-c", session: "m-c", title: "Back here", focused: 1)
    let back = mirrorPool.lookUpRecords([], profiles: pair, now: now)
    check(back.focused["main"]?.session == "m-c" && back.focused["main"]?.title == "Back here",
          "a conversation this Claude brings on screen afterwards is its own again")
    gone(here, "m-c")
    let missingOnce = mirrorPool.lookUpRecords([], profiles: pair, now: now)
    let missingTwice = mirrorPool.lookUpRecords([], profiles: pair, now: now)
    check(missingOnce.focused["main"]?.session == "m-c" && missingOnce.focused["main"]?.putAway == false
            && missingTwice.focused["main"]?.session == "m-c" && missingTwice.focused["main"]?.putAway == true,
          "the conversation on screen is deleted once its record is missing on two passes, not one caught mid-write")
    record(here, "m-d", session: "s-untitled", focused: 0.5)
    check(mirrorPool.lookUpRecords([], profiles: pair, now: now).focused["main"]?.title == "Prime \"numbers\" — checked",
          "one on screen whose record has no title yet takes it from the transcript")

    // A conversation with a side chat asked beside it, as Claude records the two.
    let sidePool = UsagePoolController()
    let desk = [("main", root.appending(path: "side-chat/Claude"))]
    let askedBeside: [String: Any] = ["sessionId": "local_p-main", "sideSession": true, "userFork": true, "btw": true]
    func onScreen() -> UsagePoolController.Focus? { sidePool.lookUpRecords([], profiles: desk, now: now).focused["main"] }
    record(desk[0].1, "p-main", session: "p-resumed", title: "Ledger import", focused: 60)
    record(desk[0].1, "p-side", session: "p-side", title: "btw: which column is the date", focused: 58, startedBy: askedBeside)
    record(desk[0].1, "p-other", session: "p-other", title: "Elsewhere", focused: 300)
    let besideIt = onScreen()
    check(besideIt?.session == "p-resumed" && besideIt?.title == "Ledger import"
            && besideIt.map { abs($0.at.timeIntervalSince(now.addingTimeInterval(-58))) < 0.01 } == true,
          "a side chat focused after the conversation it was asked beside leaves that conversation the one on screen")
    record(desk[0].1, "p-other", session: "p-other", title: "Elsewhere", focused: 30)
    let away = onScreen()
    record(desk[0].1, "p-side", session: "p-side", title: "btw: which column is the date", focused: 10, startedBy: askedBeside)
    check(away?.session == "p-other" && onScreen()?.session == "p-resumed",
          "and after another conversation, a focus on the side chat alone brings back the one it sits beside")
    record(desk[0].1, "p-task", session: "p-task", title: "Nightly export", focused: 5,
           startedBy: ["sessionId": "local_p-main", "sideSession": true, "title": "Nightly export"])
    check(onScreen()?.session == "p-task",
          "a session another one started is a conversation of its own")
    gone(desk[0].1, "p-main")
    record(desk[0].1, "p-side", session: "p-side", title: "btw: which column is the date", focused: 2, startedBy: askedBeside)
    check(onScreen()?.session == "p-side",
          "a side chat whose conversation was deleted is named itself")

    let stampFile = root.appending(path: "stamped.json"), stampLink = root.appending(path: "stamped-link.json")
    try! Data("{}".utf8).write(to: stampFile)
    try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000.25)], ofItemAtPath: stampFile.path)
    try? fm.removeItem(at: stampLink)
    try! fm.createSymbolicLink(at: stampLink, withDestinationURL: stampFile)
    let agrees = [stampFile, stampLink].allSatisfy { url in
        guard let read = Graft.modificationDate(atPath: url.path),
              let listed = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return false }
        return abs(read.timeIntervalSince(listed)) < 0.000_001
    }
    check(agrees && Graft.modificationDate(atPath: stampLink.path) != Graft.modificationDate(atPath: stampFile.path)
            && Graft.modificationDate(atPath: root.appending(path: "never-stamped.json").path) == nil,
          "a record's date read with one lstat says what FileManager says, a link's own date and not its file's")

    // FSEvents leaves out the process that wrote, so the write comes from another.
    let watchedProfile = root.appending(path: "watched")
    let watchedOrg = watchedProfile.appending(path: "claude-code-sessions/\(ownerAccount)/\(ownerOrg)")
    try! fm.createDirectory(at: watchedOrg, withIntermediateDirectories: true)
    var wakes = 0
    let storeWatch = StoreWatch { wakes += 1 }
    storeWatch.watch([UsagePoolController.recordStore(of: watchedProfile),
                      UsagePoolController.recordStore(of: root.appending(path: "never-made"))])
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let touch = Process()
    touch.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
    touch.arguments = [watchedOrg.appending(path: "local_w.json").path]
    try? touch.run()
    touch.waitUntilExit()
    let wakeBy = Date().addingTimeInterval(5)
    while wakes == 0 && Date() < wakeBy { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    check(wakes > 0, "a record written into a watched store is read when it lands, not on the next tick")
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    wakes = 0
    try! Data("{}".utf8).write(to: watchedOrg.appending(path: "local_x.json"))
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    check(wakes == 0, "while Graft's own writes, the sweep's and the mirror's, wake nothing")
    storeWatch.watch([])

    let plainIcon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
        NSColor.systemBlue.setFill()
        rect.fill()
        return true
    }
    let ringed = PoolStrip.strip([plainIcon, plainIcon], lit: 0)
    let stripPixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ringed.size.width * 2),
                                       pixelsHigh: Int(ringed.size.height * 2), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    stripPixels.size = ringed.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: stripPixels)
    ringed.draw(in: NSRect(origin: .zero, size: ringed.size))
    NSGraphicsContext.restoreGraphicsState()
    func reddish(_ x: CGFloat) -> Bool {
        guard let colour = stripPixels.colorAt(x: Int(x * 2), y: Int(ringed.size.height)) else { return false }
        return colour.redComponent > 0.7 && colour.blueComponent < 0.5 && colour.alphaComponent > 0.5
    }
    let faintAt = FrontIcon.side + PoolStrip.gap
    check(reddish(0.5) && !reddish(FrontIcon.side / 2) && !reddish(faintAt + 0.5),
          "the account answering is ringed in red, and only that one")

    let controllerSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/UsagePoolController.swift"),
        encoding: .utf8)) ?? ""
    let barSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/MenuBarController.swift"),
        encoding: .utf8)) ?? ""
    let removal = barSource.components(separatedBy: "func remove()").last?.components(separatedBy: "\n    }").first ?? ""
    check(removal.contains("newChat = nil") && removal.contains("tickerText = nil")
            && (barSource.components(separatedBy: "func install()").last?.components(separatedBy: "\n    }").first ?? "")
                .contains("showNewChat()"),
          "a status item taken out and put back starts the conversation's text moving again")
    check(controllerSource.contains("now.timeIntervalSince(session.lastAt) < 30 * 60 && isShown(session)")
            && controllerSource.contains("isShown(session) && profile(of: session.from).map(PoolEnvironment.key(for:)) == key"),
          "a conversation put away leaves the dropdown and the bar alike")
    let rowSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/SharedUsageSection.swift"),
        encoding: .utf8)) ?? ""
    check(rowSource.contains(".pickerStyle(.inline)") && rowSource.contains("Text(pool.automaticTitle(chat)).tag(\"\")"),
          "the account menu in the dropdown marks the choice in force, Automatic included")

    let font = NSFont.menuBarFont(ofSize: 0)
    check(NewChatTicker.text(title: nil, account: "Claude") == "New chat · Claude",
          "a conversation with no title yet reads as a new chat, with the account answering it")
    let still = NewChatTicker.Picture("New chat · Claude", font: font)
    check(still.cycle == nil && still.strip == nil && still.image.size.width < NewChatTicker.width,
          "text short enough to fit stands still")
    let long = "Work out which of 391, 397 and 403 are prime · Claude 2"
    let moving = NewChatTicker.Picture(long, font: font)
    check(moving.cycle.map { $0 > NewChatTicker.width } == true && moving.strip != nil
            && moving.image.size.width == NewChatTicker.width,
          "a long title scrolls inside a fixed width, so the items beside it do not move")

    let bar = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/MenuBarController.swift"),
        encoding: .utf8)) ?? ""
    check(bar.contains("if wasShowing, let subject { keepReachable(subject) }")
            && bar.contains("guard let self, self.tickerSubject == subject, self.tickerText != nil, !self.isShowing")
            && bar.contains("let text = settings.showChatTitle && subject != tickerRefused ? words : nil"),
          "text that pushes the item out of a full bar gives way, and stays out for that conversation or choice")
    check(bar.contains("item?.menu = menu\n        button.performClick(nil)\n        item?.menu = nil")
            && !bar.contains("menu.popUp(positioning:"),
          "the right-click menu opens under the item, where macOS puts menu-bar menus")

    func drawn(_ image: NSImage) -> Data {
        let size = image.size
        let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                                      pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        pixels.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return Data(bytes: pixels.bitmapData!, count: pixels.bytesPerRow * pixels.pixelsHigh)
    }
    check(drawn(still.image).contains { $0 != 0 } && !drawn(moving.image).contains { $0 != 0 },
          "text that fits is drawn into the title, and text that moves leaves the title a blank of its width")
    // Measured where the second copy begins, past anything a view would have
    // drawn of a strip seen through 150 points.
    let words = moving.strip?.words
    let wordsDrawn = words.flatMap { layer -> CGImage? in
        let size = layer.bounds.size
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        layer.render(in: context)
        return context.makeImage()
    }
    let secondCopy = NSBitmapImageRep(cgImage: wordsDrawn ?? NSImage(size: NSSize(width: 1, height: 1))
        .cgImage(forProposedRect: nil, context: nil, hints: nil)!)
    let from = Int((words?.bounds.width ?? 0) - (moving.cycle ?? 0) + NewChatTicker.gap)
    check(from > Int(NewChatTicker.width) && (from..<secondCopy.pixelsWide).contains { x in
            (0..<secondCopy.pixelsHigh).contains { secondCopy.colorAt(x: x, y: $0)?.alphaComponent ?? 0 > 0 } }
            && (words?.bounds.width ?? 0) >= (moving.cycle ?? 0) + NewChatTicker.width,
          "the moving text is drawn whole, long enough that no step of a pass shows an empty end")
    let pass = NewChatTicker.pass(cycle: moving.cycle ?? 0)
    check(pass.prefix(NewChatTicker.pause + 1).allSatisfy { $0 == 0 } && pass[NewChatTicker.pause + 1] == NewChatTicker.step
            && zip(pass.dropFirst(NewChatTicker.pause + 1), pass.dropFirst(NewChatTicker.pause + 2))
                .allSatisfy { $1 - $0 == NewChatTicker.step }
            && pass.last! < moving.cycle! && pass.last! + NewChatTicker.step >= moving.cycle!,
          "a pass holds at the start, moves a step a tick, and ends a step short of where it began again")

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 24), styleMask: .borderless,
                          backing: .buffered, defer: true)
    let button = NSButton(frame: NSRect(x: 0, y: 0, width: 360, height: 22))
    button.isBordered = false
    window.contentView?.addSubview(button)
    // An icon makes the line taller than the text, which is the shape the
    // strip once stood a pixel low in.
    let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
        NSColor.systemOrange.setFill()
        rect.fill()
        return true
    }
    let solid = NSImage(size: moving.image.size, flipped: false) { rect in
        NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).setFill()
        rect.fill()
        return true
    }
    let scale = window.backingScaleFactor
    func greenCorner(chats: NSImage? = nil) -> NSPoint? {
        button.attributedTitle = FrontTitle.make(icon: icon, tag: nil, figure: nil, font: font, ticker: solid,
                                                 chats: chats)
        let truth = button.bitmapImageRepForCachingDisplay(in: button.bounds)!
        button.cacheDisplay(in: button.bounds, to: truth)
        // A wide-gamut screen keeps this green with its red near a half.
        return (0..<truth.pixelsHigh).lazy.compactMap { row -> NSPoint? in
            let filled = (0..<truth.pixelsWide).filter { column in
                truth.colorAt(x: column, y: row)?.usingColorSpace(.sRGB).map {
                    $0.greenComponent > 0.7 && $0.redComponent < 0.6 && $0.blueComponent < 0.5 } ?? false
            }
            return filled.count >= Int(moving.image.size.width * scale) - 2
                ? NSPoint(x: CGFloat(filled[0]) / scale, y: CGFloat(row) / scale) : nil
        }.first
    }
    let bubbles = ChatsMark.image(font: font)
    let besideBubbles = greenCorner(chats: bubbles)
    let solidCorner = greenCorner()
    button.attributedTitle = FrontTitle.make(icon: icon, tag: nil, figure: nil, font: font, ticker: moving.image)
    moving.strip.map(button.addSubview)
    MainActor.assumeIsolated { moving.place(in: button) }
    let laid = moving.strip?.frame ?? .zero
    let laidTop = button.isFlipped ? laid.minY : button.bounds.height - laid.maxY
    // A plain button rounds a centred title to whole pixels as it draws
    // itself, which a status item's does not, so the column may be a point out,
    // and at 2x the row a pixel of the screen's.
    let rowSlack = scale > 1 ? 1 / scale : 0
    check(moving.strip?.isHidden == false && laid.size == moving.image.size && solidCorner != nil
            && abs(laid.minX - (solidCorner?.x ?? -9)) <= 1 && abs(laidTop - (solidCorner?.y ?? -9)) <= rowSlack,
          "the moving text lies on the row where AppKit draws a picture of its size, in a title an icon makes taller")
    let frontSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/FrontClaude.swift"), encoding: .utf8)) ?? ""
    check(!frontSource.contains("cacheDisplay(") && !frontSource.contains("marking")
            && frontSource.contains("cell.controlView = nil\n            cell.attributedTitle = marked"),
          "the mark that finds the text's place is drawn by a copy of the title, never by the button on the bar")
    // The same title built again, as every pass builds it: new objects, same pieces.
    let placedAt = moving.strip?.frame
    moving.strip?.frame.origin.x += 40
    button.attributedTitle = FrontTitle.make(icon: icon, tag: nil, figure: nil, font: font, ticker: moving.image)
    MainActor.assumeIsolated { moving.place(in: button) }
    check(moving.strip?.frame.origin.x == (placedAt?.origin.x ?? 0) + 40,
          "a title built again from the same pieces is not measured again")
    button.attributedTitle = FrontTitle.make(icon: icon, tag: nil, figure: Graft.Usage.Headline(percent: 35, isWeekly: false),
                                             font: font, ticker: moving.image)
    MainActor.assumeIsolated { moving.place(in: button) }
    check((moving.strip?.frame.minX ?? 0) > (placedAt?.minX ?? 0) && moving.strip?.frame.origin.x != (placedAt?.origin.x ?? 0) + 40,
          "a figure coming into the title moves the text along with its blank")
    button.attributedTitle = FrontTitle.make(icon: nil, tag: nil, figure: nil, font: font, ticker: still.image)
    MainActor.assumeIsolated { moving.place(in: button) }
    check(moving.strip?.isHidden == true, "moving text whose blank has left the title is not shown")
    button.attributedTitle = FrontTitle.make(icon: icon, tag: nil, figure: nil, font: font, ticker: moving.image,
                                             chats: bubbles)
    MainActor.assumeIsolated { moving.place(in: button) }
    check(moving.strip?.isHidden == false && besideBubbles != nil
            && abs((moving.strip?.frame.minX ?? 0) - (besideBubbles?.x ?? -9)) <= 1,
          "with the conversations' bubbles after it, the moving text still lies on its own blank")

    check(!bar.contains("Timer(") && !bar.contains("setNeedsDisplay") && !bar.contains("advanceTicker"),
          "nothing in Graft wakes while the text moves: no timer, and the button is never asked to draw again")
    check(bar.contains("if subject != tickerSubject { tickerStarted = nil }")
            && bar.contains("NewChatTicker.Picture(text, font: font, started: tickerStarted)"),
          "a new conversation starts its pass from the beginning, and new words for the same one carry on")
    let walk = controllerSource.components(separatedBy: "func lookUpRecords(").last?
        .components(separatedBy: "/// Read again only when the transcript has grown").first ?? ""
    check(walk.contains("Graft.modificationDate(atPath: path)") && !walk.contains("attributesOfItem"),
          "the walk that runs every two seconds dates each record with one lstat")
    let blue = Shortcut.IconPreset.next(besides: [.original])
    check(blue == .blue && Shortcut.IconPreset.next(besides: [.original, .blue, .violet]) == .green,
          "a new Claude takes the first colour nothing has, never Claude's own")
    check(Shortcut.IconPreset.next(besides: [.original] + Shortcut.IconPreset.handedOut
            + Shortcut.IconPreset.handedOut.filter { $0 != .teal }) == .teal,
          "once every colour is in use, the least used comes round again")
    check(!Shortcut.IconPreset.handedOut.contains(.original),
          "Claude's own icon is never handed to another Claude")
    let strip = PoolStrip.image([.original, .blue, .green], lit: 1)
    let even = PoolStrip.image([.original, .blue, .green], lit: nil)
    check(strip != nil && even != nil && strip!.size.width < even!.size.width
            && strip!.size.height == FrontIcon.side,
          "the pool's accounts share one picture, the answering one full size and the others smaller")
    check(PoolStrip.image([.original], lit: 0) == nil,
          "a Claude that draws on nobody keeps its single icon")
    check(bar.contains("if let drawing { icon = drawing.strip }")
            && bar.contains("DispatchQueue.main.async { self?.updateTitle() }"),
          "the menu bar lights the account answering the conversation in front, and follows the relay's passes")
    let poolSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/UsagePoolController.swift"),
        encoding: .utf8)) ?? ""
    check(poolSource.contains("if let claude = claude(sameAccountAs: key) { return preset(of: claude) }")
            && poolSource.contains("stored.iconPreset = accounts[index].iconPreset"),
          "an account that is also a Claude wears that Claude's colour, and a login renewed keeps its colour")
    check(poolSource.contains("entry.isRunning = spent.contains(accountUuid(of: account.id) ?? account.id)"),
          "an account is found among those being spent by the name it is counted under, organisation and all")
    let contentSource = (try? String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources/App/ContentView.swift"),
        encoding: .utf8)) ?? ""
    check(contentSource.contains("shortcut.iconPreset = Shortcut.IconPreset.next(besides: Shared.usagePool.coloursInUse)"),
          "a new Claude is given its colour when it is made, and nothing recolours one that exists")
    check(bar.contains("let symbol = alert ?? (front == nil ? StatusSymbol.idle : nil)")
            && bar.contains("afterImage: button.image != nil"),
          "Graft's own mark gives way to the Claude in front, and comes back for an update or when none is shown")
}

section("The next conversation starts where it was asked to")

do {
    // Whole seconds, so a date that goes through JSON comes back equal.
    let now = Date(timeIntervalSinceReferenceDate: 816_000_000)
    let soon = PoolNext(id: "n1", claude: "main", to: "second", at: now.addingTimeInterval(-30),
                        until: now.addingTimeInterval(570))
    let elsewhere = PoolNext(id: "n2", claude: "second", to: "main", at: now, until: now.addingTimeInterval(600))
    let sharing = UsageSharing(lenders: ["main": ["second"]], next: [soon])
    let settled = UsagePoolController.settled(sharing, taken: ["n1": "s1"])
    check(settled.assignments["s1"] == UsageSharing.Assignment(to: "second", at: soon.at) && settled.next == nil,
          "a choice the relay gave to a conversation becomes that conversation's own, dated when it was made")
    check(UsagePoolController.settled(sharing, taken: ["n0": "s1"]) == sharing,
          "a choice the relay has not given away goes on waiting")

    do {
        var choices = settled
        choices.returnToPreferred = true
        choices.assign("s2", to: "main", now: now)
        let data = try! JSONEncoder().encode(choices)
        choices = try! JSONDecoder().decode(UsageSharing.self, from: data)
        choices.pruneAssignments(known: ["main", "second"], sessions: [], now: now + 172_800)
        check(choices.returnToPreferred == true && choices.assignments["s2"]?.to == "main"
                && choices.assignments["s1"] == nil,
              "a manual choice survives quiet days and a restart; a next-conversation choice still expires")
        choices.assign("s2", to: nil)
        check(choices.assignments.isEmpty, "Automatic clears the conversation's manual choice")
        choices.assign("s2", to: "second", now: now)
        choices.pruneAssignments(known: ["main"], sessions: nil, now: now)
        check(choices.assignments.isEmpty, "removing an account also removes its manual choices")
    }

    let ended = UsagePoolController.ended([soon, elsewhere], in: "main", at: now)
    check(ended?.first?.until == now && ended?.first?.id == soon.id && ended?.last == elsewhere,
          "taking a choice back ends it at once, and only that Claude's")
    check(UsagePoolController.ended([soon, elsewhere], at: now)?.allSatisfy { $0.until == now } == true,
          "sleep ends every choice")
    do {
        let previous = Graft.applicationSupportOverride
        Graft.applicationSupportOverride = root.appending(path: "sleep-choices")
        defer { Graft.applicationSupportOverride = previous }
        let file = UsagePool.settingsFile
        let pending = UsageSharing(lenders: ["main": ["second"], "second": ["main"]], next: [soon, elsewhere])
        check(Graft.writePrivateJSON(pending, to: file), "the two choices are waiting before sleep")
        let sleeping = UsagePoolController()
        try! fm.removeItem(at: file)
        try! fm.createDirectory(at: file, withIntermediateDirectories: true)
        sleeping.expireNextForSleep(at: now)
        check(sleeping.saveProblem != nil && sleeping.next(in: "main", now: now + 5) == nil
                && sleeping.sharing.next == UsagePoolController.ended(pending.next, at: now),
              "a failed write at sleep keeps both identifiers and sends only expired choices on wake")
        check(sleeping.settleNext(taken: [soon.id: "s1"], over: now - 1)
                && sleeping.sharing.assignments["s1"] == settled.assignments["s1"]
                && sleeping.sharing.next?.map(\.id) == [elsewhere.id],
              "a choice taken just before sleep stays with its conversation even while saving fails")
        try! fm.removeItem(at: file)
        check(!sleeping.settleNext(taken: [:], over: nil) && sleeping.saveProblem == nil
                && UsagePoolController().sharing == sleeping.sharing,
              "a later pass saves the assignment and the remaining expiry without changing the relay again")
        check(sleeping.settleNext(taken: [:], over: now + 5) && UsagePoolController().sharing.next == nil,
              "the unused choice goes once a configuration containing its expiry is acknowledged")
    }
    do {
        let previous = Graft.applicationSupportOverride
        Graft.applicationSupportOverride = root.appending(path: "unsaved-assignment")
        defer { Graft.applicationSupportOverride = previous }
        let file = UsagePool.settingsFile
        let relay = PoolState()
        let members = [PoolMember(id: "main", name: "Main", identify: [], borrowsFrom: ["second"]),
                       PoolMember(id: "second", name: "Second", identify: [], token: "second")]
        func configure(_ controller: UsagePoolController, starting session: String? = nil) -> [String: String] {
            let configuration = PoolConfiguration(enabled: true, members: members,
                                                  assignments: controller.sharing.assignments.mapValues(\.to),
                                                  next: controller.choicesForRelay)
            let finished = DispatchSemaphore(value: 0)
            let reply = OSAllocatedUnfairLock(initialState: [String: String]())
            Task.detached {
                await relay.configure(configuration, now: now)
                if let session {
                    _ = await relay.plan(own: "main", session: session, pinned: false, begins: true, now: now)
                }
                let status = await relay.status(binary: "fixture", pid: 1, started: now, now: now)
                reply.withLock { $0 = status.taken ?? [:] }
                finished.signal()
            }
            check(finished.wait(timeout: .now() + 5) == .success, "the relay answers the configuration")
            return reply.withLock { $0 }
        }

        check(Graft.writePrivateJSON(sharing, to: file), "the next conversation has a saved choice")
        let controller = UsagePoolController()
        let taken = configure(controller, starting: "s1")
        try! fm.removeItem(at: file)
        try! fm.createDirectory(at: file, withIntermediateDirectories: true)
        check(taken == [soon.id: "s1"] && controller.settleNext(taken: taken, over: now)
                && controller.saveProblem != nil && controller.sharing == settled
                && controller.choicesForRelay?.first?.until ?? .distantFuture <= now,
              "a failed save sends the consumed ID back expired while keeping the assignment")
        let repeated = configure(controller)
        check(repeated == taken && !controller.settleNext(taken: repeated, over: now),
              "the relay remembers the first conversation without triggering another immediate pass")
        try! fm.removeItem(at: file)
        check(Graft.writePrivateJSON(sharing, to: file), "the previous settings become readable again")
        let restarted = UsagePoolController()
        let recovered = configure(restarted, starting: "s2")
        check(recovered == taken && restarted.settleNext(taken: recovered, over: now)
                && UsagePoolController().sharing == settled && configure(restarted).isEmpty,
              "after a restart the first conversation keeps the choice and saving lets the relay forget it")
    }
    check(UsagePoolController.unspent(ended, over: now) == [elsewhere]
            && UsagePoolController.unspent([soon], over: now) == [soon],
          "an ended choice is let go once the relay has answered a configuration that said so, and a live one is not")

    let lenders = ["main": ["second"]]
    check(UsagePoolController.standing([soon], lenders: lenders, now: now) == [soon],
          "a choice stands while its Claude draws on the account it names")
    check(UsagePoolController.standing([soon], lenders: ["main": ["third"]], now: now) == nil
            && UsagePoolController.standing([soon], lenders: [:], now: now) == nil,
          "and goes once its Claude stops drawing on that account, or on anybody")
    let home = PoolNext(id: "n3", claude: "main", to: "main", at: now, until: now.addingTimeInterval(600))
    check(UsagePoolController.standing([home], lenders: lenders, now: now) == [home],
          "a Claude's own account may be chosen for its next conversation, against the order")
    check(UsagePoolController.standing([soon], lenders: lenders, now: soon.until.addingTimeInterval(86_400)) == nil,
          "a choice over for a day goes even with no relay to say it was not taken")
    check(UsagePoolController.nextWindow == 10 * 60, "a choice waits ten minutes for a conversation to begin")

    let older = Data(#"{"lenders":{"main":["second"]},"assignments":{}}"#.utf8)
    check((try? JSONDecoder().decode(UsageSharing.self, from: older)).map { $0.next == nil } == true,
          "a settings file from before choices for the next conversation still reads")
    let quiet = Data(#"{"binary":"x","pid":1,"started":0,"enabled":true,"configured":true,"members":[],"recent":[],"sessions":[],"openExchanges":0}"#.utf8)
    check((try? JSONDecoder().decode(PoolStatus.self, from: quiet)).map { $0.taken == nil } == true,
          "and a relay from before them is still understood")
    let configuration = PoolConfiguration(enabled: true, members: [], next: [soon, elsewhere])
    check((try? JSONEncoder().encode(configuration)).flatMap { try? JSONDecoder().decode(PoolConfiguration.self, from: $0) }
            == configuration,
          "the choices reach the relay whole")

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ path: String) -> String { (try? String(contentsOf: repo.appending(path: path), encoding: .utf8)) ?? "" }
    let relay = source("Sources/Relay/PoolState.swift")
    check(relay.contains("guard begins, !bound, conversations[session] == nil, launchers[session] == nil,")
            && relay.contains("let choice = next.first(where: { $0.claude == own && $0.until > now && taken[$0.id] == nil }),")
            && relay.contains("?? chosenNext(for: session, own: own, begins: begins, bound: bound, now: now, counted: counted)"),
          "only a new conversation's first request, from the Claude it was chosen for, takes the choice, and only once")
    let pool = source("Sources/App/UsagePoolController.swift")
    check(pool.contains("forName: NSWorkspace.willSleepNotification") && pool.contains("forName: NSWorkspace.didWakeNotification")
            && pool.contains("watchSleep()")
            && pool.contains("next.next = Self.standing(next.next, lenders: next.lenders, now: now)"),
          "a choice ends at sleep, and the relay hears so on waking if not before")
    check(pool.contains("holders: holders, first: first,")
            && pool.contains("returnToPreferred: returnToPreferred, next: waiting,")
            && pool.contains("var configured = status != nil && !keyShut")
            && pool.contains("if self.settleNext(over: delivered) { self.syncAgain = true }")
            && pool.contains("if self.settleNext() { self.sync() }"),
          "every pass hands the relay the choices, and turns the ones it gave away into choices for their conversations")
    let bar = source("Sources/App/MenuBarController.swift")
    check(bar.contains("guard chat != nil || next != nil else { return nil }")
            && bar.contains("addChoices(for: next, to: menu)")
            && bar.contains("let menu = rightClickMenu(), let button = item?.button"),
          "the right click offers the next conversation whether or not one is on screen")
    check(bar.contains("let words = next.map { NewChatTicker.next(pool.name(of: $0.to)) }")
            && bar.contains("let answering = waiting ?? named.flatMap")
            && NewChatTicker.next("Claude 2") == "Next: Claude 2",
          "while a choice waits, the bar names it, lights it and shows its figure in place of the conversation on screen")
    check(bar.contains("let text = settings.showChatTitle && subject != tickerRefused ? words : nil")
            && bar.contains("|| text != tickerText\n")
            && (bar.components(separatedBy: "settings.$showChatTitle").last?.components(separatedBy: ".store(in:").first ?? "")
                .contains("showNewChat()"),
          "turning the title off takes the text out at once, and leaves the right click and the spoken title their conversation")
    let rows = source("Sources/App/SharedUsageSection.swift")
    check(rows.contains("if !chats.isEmpty || next != nil {") && rows.contains("NextChatRow(next: next)"),
          "the dropdown offers the next conversation even with no conversation listed")
    let item = source("Sources/App/ConversationsBar.swift")
    check(item.contains("[pool.claudeKey(for: frontmost.profile), UsagePoolController.commandLineKey, UsagePoolController.piKey]")
            && item.contains("let upcoming = (next ?? offered).filter { source.covers($0.claude) }")
            && item.contains("ForEach(upcoming, id: \\.claude) { NextConversationRow(next: $0) }"),
          "the conversations item offers the next conversation in the Claude in front, on the command line and in Pi, above what it lists")
    let terminal = PoolNext(id: "n4", claude: UsagePoolController.commandLineKey, to: "second", at: now,
                            until: now.addingTimeInterval(600))
    check(UsagePoolController.standing([terminal], lenders: [UsagePoolController.commandLineKey: ["second"]], now: now)
            == [terminal],
          "the command line's next conversation is chosen as a Claude's is, and stands while it draws on that account")
}

// MARK: - Artifacts across accounts

/// A group as Graft read it before roles, to prove an older Graft can still
/// read what this one writes.
struct LegacyGroup: Decodable {
    var id: UUID
    var name: String
    var emails: [String]
}

section("Artifacts")

do {
    let org = "8d22f6d4-6ac4-46cb-840d-3248ad76f2f7"
    check(ArtifactAPI.headers["X-Frame-CP"] == "go",
          "every artifact request carries the header without which the service answers 404")
    check(ArtifactAPI.listPath(rel: "mine", org: org)
            == "/api/frame/artifacts?rel=mine&empty=exclude&limit=48&org=\(org)&sort=last_viewed",
          "a list is asked for exactly as claude.ai's own page asks for it")
    check(ArtifactAPI.listPath(rel: "shared", org: org, after: "a+b=c").hasSuffix("&page_token=a%2Bb%3Dc"),
          "a page token goes back encoded, so one with a plus sign is not read as a space")
    check(ArtifactAPI.permPath("aadd31ed-02a0", org: org) == "/api/frame/perm/aadd31ed-02a0?org=\(org)"
            && ArtifactAPI.invitePath("aadd31ed-02a0", org: org) == "/api/frame/invite/aadd31ed-02a0?org=\(org)",
          "permissions and invitations are keyed by the artifact's UUID under its organization")
    check(String(decoding: ArtifactAPI.inviteBody(email: "a@example.com"), as: UTF8.self)
            == #"{"email":"a@example.com","role":"reader"}"#,
          "an invitation from a group makes the person a viewer, never an editor")
    check(String(decoding: ArtifactAPI.readModeBody(public: true, invited: ["u1"]), as: UTF8.self)
            == #"{"read":{"mode":"public"}}"#,
          "opening an artifact to anyone with the link")
    check(String(decoding: ArtifactAPI.readModeBody(public: false, invited: ["u1"]), as: UTF8.self)
            == #"{"read":{"mode":"users","users":["u1"]}}"#
            && String(decoding: ArtifactAPI.readModeBody(public: false, invited: []), as: UTF8.self)
            == #"{"read":{"mode":"owner"}}"#,
          "closing it again keeps whoever was invited, and is private to the owner when nobody was")

    let account = Data(#"""
        {"uuid":"acc-1","email_address":"me@example.com","memberships":[
          {"organization":{"uuid":"team-org","capabilities":["raven"]}},
          {"organization":{"uuid":"chat-org","capabilities":["chat","claude_pro"]}}]}
        """#.utf8)
    check(ArtifactAPI.identity(from: account)
            == ArtifactAPI.Identity(accountUuid: "acc-1", email: "me@example.com", org: "chat-org",
                                    organizations: [ArtifactOrganization(id: "chat-org",
                                                                         name: L10n.format("Organization %ld", 1))]),
          "an account in a team as well is asked about under the organization that chats")
    let twoTeams = Data(#"""
        {"uuid":"acc-2","email_address":"two@example.com","memberships":[
          {"organization":{"uuid":"api-org","name":"Console","capabilities":["api"]}},
          {"organization":{"uuid":"team-a","name":"Team A","capabilities":["chat","raven"]}},
          {"organization":{"uuid":"team-b","name":"Team B","capabilities":["chat","raven"]}}]}
        """#.utf8)
    let inTwo = ArtifactAPI.identity(from: twoTeams)
    check(inTwo?.org == "team-a"
            && inTwo?.organizations == [ArtifactOrganization(id: "team-a", name: "Team A"),
                                        ArtifactOrganization(id: "team-b", name: "Team B")],
          "one address in two teams is offered both by name, and starts in the first")
    check(ArtifactAPI.identity(from: Data(#"{"error":"unauthorized"}"#.utf8)) == nil,
          "an answer that names no account is no sign-in")

    check(ArtifactAPI.meansSignedOut(401, at: ArtifactAPI.listPath(rel: "mine", org: org))
            && ArtifactAPI.meansSignedOut(403, at: ArtifactAPI.accountPath)
            && !ArtifactAPI.meansSignedOut(403, at: ArtifactAPI.permPath("aadd31ed", org: org))
            && !ArtifactAPI.meansSignedOut(403, at: "/v1/code/sessions?limit=200"),
          "a 401 anywhere is signed out, and a 403 is only from the account page")
    check(ArtifactAPI.needsAccountCheck(403, at: ArtifactAPI.invitePath("aadd31ed", org: org))
            && !ArtifactAPI.needsAccountCheck(403, at: ArtifactAPI.accountPath)
            && !ArtifactAPI.needsAccountCheck(404, at: ArtifactAPI.invitePath("aadd31ed", org: org)),
          "a 403 from anywhere else asks the account page once before it is taken for a sign-out")

    let first = ArtifactAccount(id: UUID(), email: "a@example.com", accountUuid: "acc-a", org: "org-a")
    let second = ArtifactAccount(id: UUID(), email: "b@example.com", accountUuid: "acc-b", org: "org-b")
    let fresh = UUID()
    let again = ArtifactAccounts.signedIn([first, second], store: fresh,
                                          as: ArtifactAPI.Identity(accountUuid: "acc-a", email: "a@example.com",
                                                                   org: "org-a"))
    check(again.accounts.map(\.id) == [fresh, second.id] && again.accounts.first?.accountUuid == "acc-a"
            && again.retired == [first.id],
          "signing in again to a listed account keeps the new store, in the account's place, and lets the dead one go")
    let added = ArtifactAccounts.signedIn([first], store: fresh,
                                          as: ArtifactAPI.Identity(accountUuid: "acc-b", email: "b@example.com",
                                                                   org: "org-b"))
    check(added.accounts.map(\.id) == [first.id, fresh] && added.retired.isEmpty,
          "a sign-in to an account not yet listed adds it and lets nothing go")
    let crossed = ArtifactAccounts.signedIn([first, second], store: fresh,
                                            as: ArtifactAPI.Identity(accountUuid: "acc-b", email: "b@example.com",
                                                                     org: "org-b"), replacing: first.id)
    check(crossed.accounts.map(\.id) == [fresh] && crossed.accounts.first?.accountUuid == "acc-b"
            && crossed.retired == [first.id, second.id],
          "a fresh sign-in as a different listed account replaces both old stores with the one that signed in")
    let same = ArtifactAccounts.signedIn([first, second], store: fresh,
                                         as: ArtifactAPI.Identity(accountUuid: "acc-b", email: "b@example.com",
                                                                  org: "org-b2"), replacing: second.id)
    check(same.accounts.map(\.id) == [first.id, fresh] && same.accounts.last?.org == "org-b2" && same.retired == [second.id],
          "signing in again to an account as itself keeps its place and takes the fresh store")
    let teammate = ArtifactAccounts.signedIn([first, second], store: fresh,
                                            as: ArtifactAPI.Identity(accountUuid: "acc-c", email: "c@example.com",
                                                                     org: "org-a"), replacing: first.id)
    check(teammate.accounts.map(\.id) == [fresh, second.id] && teammate.retired == [first.id]
            && teammate.accounts.first?.previousStore(in: [first, second]) == nil
            && same.accounts.last?.previousStore(in: [first, second]) == nil
            && again.accounts.first?.previousStore(in: [first, second]) == first.id,
          "only the same account in the same organization keeps its earlier project selection")
    check(!crossed.moved && crossed.accounts.first?.previousStore(in: [first, second]) == second.id,
          "signing in as a listed B from A keeps B's projects and selection while B's list reloads")
    check(teammate.moved && same.moved && !added.moved,
          "a change of account or organization without a matching list drops the earlier projects")

    if let inTwo {
        let store = UUID()
        let listed = ArtifactAccounts.signedIn([first], store: store, as: inTwo).accounts
        check(listed.last?.org == "team-a" && listed.last?.organizations?.count == 2
                && listed.last?.organizationName == "Team A" && first.organizationName == nil,
              "an account with a choice of organization says which it is in, and one without says nothing")
        let moved = ArtifactAccounts.choosing("team-b", for: store, in: listed)
        check(moved?.last?.org == "team-b" && moved?.first == first,
              "choosing the other organization moves that account and no other")
        check(ArtifactAccounts.choosing("team-a", for: store, in: listed) == nil
                && ArtifactAccounts.choosing("elsewhere", for: store, in: listed) == nil
                && ArtifactAccounts.choosing("org-b", for: first.id, in: listed) == nil,
              "and nothing moves to where it already is, or to an organization the account is not in")
        let back = ArtifactAccounts.signedIn(moved ?? [], store: UUID(), as: inTwo).accounts
        check(back.last?.org == "team-b", "signing in again keeps the organization that was chosen")
        var left = inTwo
        left.organizations.removeAll { $0.id == "team-b" }
        check(ArtifactAccounts.signedIn(moved ?? [], store: UUID(), as: left).accounts.last?.org == "team-a",
              "until the account no longer belongs to it")
        // Two Claudes on that one address, each in a team of its own.
        let here = [ClaudeHere(name: "Claude", account: "acc-2", organization: "TEAM-A"),
                    ClaudeHere(name: "Claude 2", account: "acc-2", organization: "team-b"),
                    ClaudeHere(name: "Other", account: "acc-a", organization: "elsewhere")]
        check(listed.last.flatMap { ArtifactAccounts.claude(for: $0, among: here) } == "Claude"
                && moved?.last.flatMap { ArtifactAccounts.claude(for: $0, among: here) } == "Claude 2",
              "an account is named after the Claude working in the organization it shows")
        check(moved?.last.flatMap { ArtifactAccounts.claude(for: $0, among: [here[0]]) } == nil
                && moved?.last.flatMap { ArtifactAccounts.claude(for: $0, among: [ClaudeHere(name: "Claude", account: "acc-2")]) } == "Claude",
              "and after none where the only Claude on its address is in the other one, unless nothing says where that Claude is")
        check(ArtifactAccounts.claude(for: first, among: here) == "Other",
              "an account with no choice of organization goes by its Claude as before")
        check(ArtifactAccounts.starting(inTwo, among: [here[1], here[0]]).org == "team-b"
                && ArtifactAccounts.starting(inTwo, among: [here[2]]) == inTwo
                && ArtifactAccounts.starting(inTwo, among: [ClaudeHere(name: "Gone", account: "acc-2", organization: "left")]) == inTwo,
              "a sign-in starts in the organization a Claude here is working in, and in the first listed where none is")
        check(ArtifactAccounts.signedIn(moved ?? [], store: UUID(),
                                        as: ArtifactAccounts.starting(inTwo, among: [here[0]])).accounts.last?.org == "team-b",
              "but an organization somebody chose still outlives signing in again")
        let before = Data(#"[{"id":"\#(store.uuidString)","email":"two@example.com","accountUuid":"acc-2","org":"team-b"}]"#.utf8)
        let kept = try? JSONDecoder().decode([ArtifactAccount].self, from: before)
        check(kept?.first?.org == "team-b" && kept?.first?.organizations == nil,
              "a record kept before organizations were listed still reads, and is asked for them")
    }

    let mine = UUID(), other = UUID()
    let listing = Data(#"""
        {"artifacts":[
          {"kind":"page","id":"a1","rel":"mine","title":"Pool check","audience":"owner",
           "open_url":"https://claude.ai/artifact/N6k75kB4","sort_time":"2026-11-07T10:00:00.000Z",
           "owner_account":"acc-1"},
          {"kind":"page","id":"a2","rel":"mine","title":"","audience":"public",
           "sort_time":"2026-11-08T10:00:00Z"}],
         "next_page_token":"next"}
        """#.utf8)
    let page = ArtifactAPI.page(from: listing, account: mine, org: org)
    check(page?.artifacts.count == 2 && page?.next == "next"
            && page?.artifacts.first?.openURL?.absoluteString == "https://claude.ai/artifact/N6k75kB4",
          "a page of artifacts is read with the link claude.ai gave and the token for the next page")
    check(page?.artifacts.last?.title == "Untitled" && page?.artifacts.last?.access == .anyoneWithLink,
          "an artifact with no title is still listed, and a public one reads as open to anyone with the link")
    check(ArtifactAccess(audience: "users") == .invited && ArtifactAccess(audience: "owner") == .onlyYou
            && ArtifactAccess(audience: "org") == .organization,
          "each audience the service names reads as who can open it")
    check(ArtifactAccess.organization.menuChoice == .organization && ArtifactAccess.onlyYou.menuChoice == .invited
            && ArtifactAccess.invited.menuChoice == .invited
            && ArtifactAccess.anyoneWithLink.menuChoice == .anyoneWithLink,
          "an artifact shared with its organization checks an entry of its own, never the invited one")
    check(!ArtifactAccess.anyoneWithLink.changes(toPublic: true) && !ArtifactAccess.invited.changes(toPublic: false)
            && !ArtifactAccess.onlyYou.changes(toPublic: false)
            && ArtifactAccess.invited.changes(toPublic: true) && ArtifactAccess.anyoneWithLink.changes(toPublic: false)
            && ArtifactAccess.organization.changes(toPublic: false),
          "asking an artifact to be what it already is changes nothing, and leaving the organization is a change")
    check(ArtifactAPI.permissions(from: Data(#"{"read":{"mode":"org"}}"#.utf8))?.mode == "org"
            && ArtifactAPI.permissions(from: Data(#"{"version":"v1"}"#.utf8))?.mode == nil,
          "who can open an artifact is read from its permissions as claude.ai has it now")
    check(ArtifactAPI.page(from: Data("<html>".utf8), account: mine, org: org) == nil,
          "a challenge page in place of a list is not taken for an empty one")
    let noRelation = Data(#"{"artifacts":[{"id":"a1"}]}"#.utf8)
    check(ArtifactAPI.page(from: noRelation, account: mine, org: org, rel: "shared")?.artifacts.first?.isOwn == false
            && ArtifactAPI.page(from: noRelation, account: mine, org: org, rel: "mine")?.artifacts.first?.isOwn == true,
          "an artifact without a relation takes it from the list that answered")

    let owned = Artifact(id: "x", account: mine, org: org, title: "Plan", kind: "page", openURL: nil,
                         audience: "users", rel: "mine", sortTime: Date(timeIntervalSince1970: 10),
                         ownerAccount: "acc-1")
    var sharedCopy = owned
    sharedCopy.account = other
    sharedCopy.rel = "shared"
    var newer = owned
    newer.id = "y"
    newer.sortTime = Date(timeIntervalSince1970: 20)
    let merged = ArtifactAPI.merge([[sharedCopy], [owned, newer]])
    check(merged.map(\.id) == ["y", "x"] && merged.last?.account == mine,
          "an artifact two of your accounts can see is listed once, under the one that owns it, newest first")

    check(GroupAddresses.parse("Ana <ANA@example.com>, bo@example.org; ana@example.com\nnot-an-address\nx@y")
            == ["ana@example.com", "bo@example.org"],
          "addresses pasted from a mail header are read once each, and what is not an address is dropped")

    let groups = [ArtifactGroup(id: UUID(), name: "Design", emails: ["a@example.com"])]
    let savedGroups = ArtifactFiles.save(groups, to: ArtifactFiles.groups)
    if case .read(let back) = ArtifactFiles.readEach(ArtifactGroup.self, from: ArtifactFiles.groups) {
        check(savedGroups && back.values == groups && back.lost == 0
                && ArtifactFiles.groups.path.hasPrefix(Graft.applicationSupport.path),
              "groups are kept in Graft's own folder and read back as they were saved")
    } else {
        check(false, "groups are kept in Graft's own folder and read back as they were saved")
    }

    let filesFolder = root.appending(path: "artifact-files")
    try? fm.createDirectory(at: filesFolder, withIntermediateDirectories: true)
    let absent = filesFolder.appending(path: "absent.json")
    let garbled = filesFolder.appending(path: "artifact-accounts.json")
    try? Data("{not json".utf8).write(to: garbled)
    func isMissing<T>(_ reading: ArtifactFiles.Reading<T>) -> Bool { if case .missing = reading { return true }; return false }
    func isUnreadable<T>(_ reading: ArtifactFiles.Reading<T>) -> Bool { if case .unreadable = reading { return true }; return false }
    check(isMissing(ArtifactFiles.read([ArtifactAccount].self, from: absent))
            && isUnreadable(ArtifactFiles.read([ArtifactAccount].self, from: garbled)),
          "a file that is not there is told apart from one that is there and will not decode")
    let aside = ArtifactFiles.setAside(garbled, at: Date(timeIntervalSince1970: 1_700_000_000))
    check(aside?.lastPathComponent == "artifact-accounts.unreadable-1700000000.json"
            && !fm.fileExists(atPath: garbled.path)
            && (try? Data(contentsOf: aside!)) == Data("{not json".utf8),
          "an unreadable file is moved aside whole, beside where it was, rather than saved over")
    let oneBad = filesFolder.appending(path: "groups.json")
    try? Data(#"""
        [{"id":"6E1F0F55-8C8B-4E64-8F73-6D3A50D3E5B1","name":"Design","emails":["a@example.com"]},
         {"id":"not a uuid","name":"Broken","emails":["b@example.com"]},
         {"id":"7E1F0F55-8C8B-4E64-8F73-6D3A50D3E5B1","name":"Review","emails":[]}]
        """#.utf8).write(to: oneBad)
    if case .read(let found) = ArtifactFiles.readEach(ArtifactGroup.self, from: oneBad) {
        check(found.values.map(\.name) == ["Design", "Review"] && found.lost == 1,
              "one group that will not decode costs that group, not every group in the file")
    } else {
        check(false, "one group that will not decode costs that group, not every group in the file")
    }

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let center = (try? String(contentsOf: repo.appending(path: "Sources/App/ArtifactCenter.swift"),
                              encoding: .utf8)) ?? ""
    func markdownTable(in path: String) -> Substring? {
        guard let source = try? String(contentsOf: repo.appending(path: path), encoding: .utf8),
              let start = source.range(of: "function table(element)"),
              let end = source.range(of: "function blocks(node, out)"), start.lowerBound < end.lowerBound else { return nil }
        return source[start.lowerBound..<end.lowerBound]
    }
    let table = markdownTable(in: "Sources/App/ArtifactExport.swift")
    check(table != nil && table == markdownTable(in: "windows/ClaudeGraft/Artifacts/ArtifactExporter.cs"),
          "Windows exports tables the same way as the Mac layout fixture with hidden cells")
    let app = ((try? FileManager.default.contentsOfDirectory(atPath: repo.appending(path: "Sources/App").path)) ?? [])
        .compactMap { try? String(contentsOf: repo.appending(path: "Sources/App/\($0)"), encoding: .utf8) }
        .joined()
    check(!center.isEmpty && !app.contains("httpCookieStore") && !app.contains("HTTPCookieStorage"),
          "the claude.ai sign-in is never read out of its web store")
    check(center.contains(#"credentials: "same-origin""#) && !center.contains("URLSession"),
          "artifact requests go from claude.ai's own page, never from a request Graft builds itself")
    check(center.contains("WKWebsiteDataStore(forIdentifier: account)")
            && center.contains("WKWebsiteDataStore.remove(forIdentifier: account)"),
          "each account signs in to a store of its own, and signing out deletes it")
    check(!center.contains("Timer") && !center.contains("onReceive"),
          "artifacts are asked for when the list is shown or refreshed, never on a timer")
    check(center.range(of: #"session\?\.close\(\)[\s\S]*await session\?\.released\(\)\s*await ClaudeWebSession\.forget\(id\)"#,
                       options: .regularExpression) != nil
            && center.contains("if closed { throw Failure.signedOut }")
            && center.range(of: #"guard account\(id\) != nil else \{\s*session\.close\(\)"#, options: .regularExpression) != nil,
          "a store is removed only once every page on it has let go, and nothing builds a new one on it meanwhile")
    check(center.range(of: #"release\(\)\s*let done = self\.done\s*Task \{ done\(self, identity\) \}"#,
                       options: .regularExpression) != nil
            && center.range(of: #"if signIn\?\.replacing == id \{\s*signIn\?\.close\(\)"#, options: .regularExpression) != nil,
          "a sign-in window lets go of its pages before its sign-in is acted on, and signing out closes it")
    check(center.contains("let store = UUID()") && center.contains("ClaudeWebSession.configuration(for: store)")
            && center.contains("guard let self, self.signIn === window else { return }")
            && center.contains("done(self, nil)") && center.contains("self.retire(window.store)")
            && center.contains("self.signedIn(window.store, identity, replacing: window.replacing)"),
          "even a second sign-in uses its own store so cancellation leaves the listed login alone")
    check(center.range(of: #"guard saveAccounts\(change.accounts\) else \{\s*retire\(id\)[\s\S]*?return\s*\}[\s\S]*?accounts = change.accounts"#,
                       options: .regularExpression) != nil,
          "a failed account save discards the new sign-in before retiring any listed store")
    check(center.contains("guard answer.status == 200 else { throw Failure.unreachable }")
            && !ArtifactAPI.meansSignedOut(429, at: ArtifactAPI.accountPath)
            && !ArtifactAPI.meansSignedOut(503, at: ArtifactAPI.accountPath),
          "a temporary account page failure leaves the sign-in alone")
    check(!center.contains("try? await WKWebsiteDataStore.remove")
            && center.contains(#"Diagnostics.note("artifacts.store removal failed""#),
          "a store that will not be removed is written down and tried again, never dropped in silence")
    check(center.contains("if accountsWereRead, #available(macOS 14, *)")
            && center.contains("await ClaudeWebSession.storeIdentifiers()"),
          "stores no listed account is under are removed at launch, and only against an accounts file that was read")
    check(center.contains("mayWriteAccounts = Self.setAside(ArtifactFiles.accounts)")
            && center.contains("mayWriteGroups = Self.setAside(ArtifactFiles.groups)")
            && center.contains("guard mayWriteAccounts else { return false }")
            && center.components(separatedBy: "ArtifactFiles.save(list ?? accounts").count == 2,
          "an accounts or groups file that will not read is set aside before anything is saved where it was")
    check(center.contains("observe(\\.url"),
          "a sign-in that ends by moving inside claude.ai's page is noticed, not only one that loads a new page")
    check(center.contains("configuration: configuration") && center.contains("func webViewDidClose"),
          "a provider's sign-in gets a window of its own to answer from, and closing it asks again")

    let scene = (try? String(contentsOf: repo.appending(path: "Sources/App/ClaudeGraftApp.swift"),
                             encoding: .utf8)) ?? ""
    check(scene.contains(".modifier(SmallestWindow())") && !scene.contains("minWidth: 720, minHeight: 460")
            && scene.contains("CGSize(width: 820, height: 560)"),
          "the window cannot be dragged smaller than the 820 by 560 every page is laid out for")
}

section("Artifact roles, actions and exports")

do {
    let org = "8d22f6d4-6ac4-46cb-840d-3248ad76f2f7"
    func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }
    check(text(ArtifactAPI.inviteBody(email: "a@example.com", role: .commenter))
            == #"{"email":"a@example.com","role":"commenter"}"#
            && text(ArtifactAPI.inviteBody(email: "a@example.com", role: .editor))
            == #"{"email":"a@example.com","role":"editor"}"#,
          "a commenter and an editor are invited by the role names claude.ai's invitations use")

    let both = ArtifactAPI.permissions(from: Data(#"""
        {"version":"v7","read":{"mode":"users","users":["u1"]},"commentersEnabled":true,"editorsEnabled":true}
        """#.utf8))
    let none = ArtifactAPI.permissions(from: Data(#"{"version":"v7","read":{"mode":"owner"}}"#.utf8))
    let older = ArtifactAPI.permissions(from: Data(#"{"version":3,"writersEnabled":true}"#.utf8))
    check(both?.commenters == true && both?.editors == true && both?.version == "v7"
            && none?.commenters == false && none?.editors == false && older?.editors == true,
          "an artifact's permissions say whether it takes commenters and editors, and silence offers neither")
    if let both, let none {
        var commentsOnly = none
        commentsOnly.commenters = true
        check(ArtifactRole.editor.offered(by: both) == .editor
                && ArtifactRole.editor.offered(by: commentsOnly) == .commenter
                && ArtifactRole.editor.offered(by: none) == .reader
                && ArtifactRole.commenter.offered(by: none) == .reader
                && ArtifactRole.reader.offered(by: both) == .reader,
              "where an artifact does not take a role, the person gets the most it does take and never more")
    }

    let id = UUID(uuidString: "6E1F0F55-8C8B-4E64-8F73-6D3A50D3E5B1")!
    let old = Data(#"{"emails":["a@example.com","b@example.com"],"id":"6E1F0F55-8C8B-4E64-8F73-6D3A50D3E5B1","name":"Design"}"#.utf8)
    let oldGroup = try? JSONDecoder().decode(ArtifactGroup.self, from: old)
    check(oldGroup?.emails == ["a@example.com", "b@example.com"] && oldGroup?.role(of: "a@example.com") == .reader
            && oldGroup?.commonRole == .reader,
          "a group saved before roles existed reads back with everyone a viewer, as it was shared before")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    check(oldGroup.flatMap { try? encoder.encode($0) }.map(text) == text(old),
          "a group of viewers is written exactly as before roles, so an older Graft reads it unchanged")
    var mixed = ArtifactGroup(id: id, name: "Review", emails: ["a@example.com", "b@example.com", "c@example.com"])
    mixed.setRole(.editor, for: "a@example.com")
    mixed.setRole(.commenter, for: "b@example.com")
    let saved = try? encoder.encode(mixed)
    let back = saved.flatMap { try? JSONDecoder().decode(ArtifactGroup.self, from: $0) }
    check(back == mixed && back?.role(of: "c@example.com") == .reader && back?.commonRole == nil,
          "a mixed group keeps each person's role through a save")
    check(saved.flatMap { try? JSONDecoder().decode(LegacyGroup.self, from: $0) }?.emails == mixed.emails,
          "an older Graft can still read a group with roles, as viewers only")
    var editors = mixed
    editors.setRoleForEveryone(.editor)
    var viewers = mixed
    viewers.setRoleForEveryone(.reader)
    check(editors.commonRole == .editor && viewers.commonRole == .reader && viewers.roles.isEmpty,
          "a group can be made all editors, or all viewers again")
    let unknown = Data(#"{"emails":["a@example.com","b@example.com"],"id":"6E1F0F55-8C8B-4E64-8F73-6D3A50D3E5B1","name":"X","roles":{"a@example.com":"manager","b@example.com":"editor"}}"#.utf8)
    let fromNewer = try? JSONDecoder().decode(ArtifactGroup.self, from: unknown)
    check(fromNewer?.role(of: "a@example.com") == .reader && fromNewer?.role(of: "b@example.com") == .editor,
          "a role this Graft does not know costs that one person their role, not the group")

    check(ArtifactAPI.retitlePath("aadd31ed", org: org) == "/api/frame/retitle/aadd31ed?org=\(org)"
            && text(ArtifactAPI.retitleBody("New \"name\"")) == #"{"title":"New \"name\""}"#
            && ArtifactAPI.duplicatePath("aadd31ed", org: org) == "/api/frame/duplicate/aadd31ed?org=\(org)"
            && ArtifactAPI.artifactPath("aadd31ed", org: org) == "/api/frame/aadd31ed?org=\(org)",
          "renaming, copying, deleting and reading an artifact go to the artifact service's own paths")
    check(ArtifactAPI.reason(from: Data(#"{"reason":"title_invalid"}"#.utf8)) == "title_invalid"
            && ArtifactAPI.reason(from: Data(#"{"error":{"reason":"org_mismatch"}}"#.utf8)) == "org_mismatch",
          "claude.ai's reason for a refusal is read wherever it puts it")

    let row = Data(#"""
        {"artifacts":[
          {"kind":"page","id":"a1","rel":"mine","title":"T","audience":"owner","renamable":true,
           "duplicable":true,"duplicate_available":false},
          {"kind":"page","id":"a2","rel":"shared","title":"U","audience":"users"}]}
        """#.utf8)
    let rows = ArtifactAPI.page(from: row, account: UUID(), org: org)?.artifacts
    check(rows?.first?.renamable == true && rows?.first?.duplicable == true && rows?.first?.duplicateAvailable == false
            && rows?.last?.renamable == false && rows?.last?.duplicable == false,
          "only what the list says claude.ai allows is offered, and a list that says nothing offers nothing")

    let bootstrap = Data(#"""
        {"ver":"v12","assetToken":"a.b.c.1900000000","title":"Plan","files":[
          {"path":"index.html"},{"path":"app.js"},{"path":"img/a b.png"},
          {"path":"../escape.html"},{"path":"/etc/passwd"},{"path":"a//b"}]}
        """#.utf8)
    let files = ArtifactAPI.source(from: bootstrap)
    check(files?.files == ["index.html", "app.js", "img/a b.png"] && files?.version == "v12",
          "an artifact's files are read by the paths it lists, and none that could climb out of the folder")
    check(ArtifactAPI.source(from: Data(#"{"ver":"v1"}"#.utf8)) == nil,
          "an artifact that gives no token to read its files with is not read")
    if let files {
        let url = ArtifactAPI.fileURL("AADD31ED-02A0", source: files, path: "img/a b.png")?.absoluteString
        check(url == "https://aadd31ed-02a0.frame.claudeusercontent.com/_f/v12/_src/img/a%20b.png?__frame_t=a.b.c.1900000000",
              "a file is read from the artifact's own file host, as its viewer reads it")
        check(ArtifactAPI.fileURL("x", source: files, path: "../a") == nil,
              "no file is read from outside the artifact")
    }
    check(ArtifactExportFormat.fileName(for: "Q3 plan: draft/2", format: .markdown, singleFile: true) == "Q3 plan- draft-2.md"
            && ArtifactExportFormat.fileName(for: "  ", format: .pdf, singleFile: true) == "Artifact.pdf"
            && ArtifactExportFormat.fileName(for: "Site", format: .html, singleFile: false) == "Site.zip"
            && ArtifactExportFormat.fileName(for: "Site", format: .word, singleFile: false) == "Site.docx",
          "an export is named after the artifact, and a page of several files goes out zipped")

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ name: String) -> String {
        (try? String(contentsOf: repo.appending(path: "Sources/App/\(name)"), encoding: .utf8)) ?? ""
    }
    let export = source("ArtifactExport.swift")
    let center = source("ArtifactCenter.swift")
    check(export.contains("websiteDataStore = .nonPersistent()") && !export.contains("dataStore(for")
            && export.contains("decidePolicyFor") && center.contains(#"credentials: "omit""#),
          "an export is drawn where no sign-in is, and its files are read with no cookie")
    check(!export.contains("URLSession") && !export.contains("httpCookieStore"),
          "an export reads nothing a page of claude.ai did not hand it")
    check(!center.contains("status == 401 || status == 403")
            && center.contains("if ArtifactAPI.meansSignedOut(status, at: path) { throw Failure.signedOut }")
            && center.range(of: #"catch ClaudeWebSession\.Failure\.signedOut \{[^}]*return\s*\} catch \{\s*refusal = refusal \?\? "unanswered""#,
                            options: .regularExpression) != nil,
          "a refused invitation is counted and the rest still go out; only a sign-out stops them")
    check(center.contains(#"response.headers.get("Content-Length")"#) && center.contains("if (size > limit)")
            && center.contains("download(url, limit: ArtifactAPI.maximumExportBytes - total)"),
          "an export file larger than what is left of the budget is refused in the page, before it is encoded there")
    check(center.contains("func webViewWebContentProcessDidTerminate"),
          "a page whose process died is dropped, so the account is not left answering nothing")
    check(center.contains("if !loading.isEmpty, !closed { startLoading() }")
            && center.contains("guard view === webView else { return }")
            && center.contains("Task.sleep(nanoseconds: Self.loadLimit)"),
          "a page dropped while it loads leaves its waiting requests to the next page, and none waits for good")
    check(center.contains("guard loadGenerations[id] == generation, account(id) != nil else { return }")
            && center.components(separatedBy: "load(id, again: true)").count >= 2,
          "a list a sign-in has since superseded writes nothing over the one that followed it")
    let view = source("ArtifactsView.swift")
    check(view.contains("signInHint") && source("ProjectsView.swift").contains("ArtifactsView.signInHint")
            && center.contains("ArtifactsView.signInHint"),
          "every way into a sign-in says to use an emailed code")
    check(view.contains("Circle()") && view.range(of: #"Circle\(\)[\s\S]*Menu \{"#, options: .regularExpression) != nil,
          "an account's dot is drawn beside its menu, where a borderless menu cannot drop it")
    check(view.contains("get: { current.menuChoice }")
            && view.contains("guard choice != current.menuChoice, choice != .organization else { return }")
            && view.contains(#"Text("Your Organization").tag(ArtifactAccess.organization)"#)
            && center.contains("guard artifact.access.changes(toPublic: isPublic), !busy.contains(key) else { return }")
            && center.contains("!ArtifactAccess(audience: mode).changes(toPublic: isPublic)"),
          "choosing the entry already checked sends nothing, and an organization's access is never dropped unasked")

    let content = source("ContentView.swift")
    let model = source("Model.swift")
    check(content.contains("Shortcut(name: store.uniqueName(), source: .own)"),
          "a new Claude starts with chats of its own")
    check(model.contains("var source: Source = .main")
            && model.contains("decodeIfPresent(Source.self, forKey: .source) ?? .main")
            && content.components(separatedBy: "store.shortcuts.append(").count == 2,
          "a Claude saved before that keeps reading the chats it read, and nothing else makes a new one")
    let saved1 = Data(#"[{"id":"6E1F0F55-8C8B-4E64-8F73-6D3A50D3E5B1","name":"Work","folder":"Claude-Work"}]"#.utf8)
    check((try? JSONDecoder().decode([Shortcut].self, from: saved1))?.first?.source == .main,
          "a saved Claude with no source written down still reads Claude's own chats")
}

// MARK: - Projects and search across accounts

section("Projects and search")

do {
    let org = "11111111-2222-4333-8444-555555555555"
    let mine = UUID()
    let lent = UUID()
    check(ClaudeAPI.projectsPath(org: org, offset: 30)
            == "/api/organizations/\(org)/projects_v2?include_harmony_projects=true&limit=30&offset=30&order_by=latest_chat",
          "projects are asked for as the Projects page asks, thirty at a time")
    check(ClaudeAPI.searchPath(org: org) == "/api/organizations/\(org)/conversation/search/v2"
            && String(decoding: ClaudeAPI.searchBody(query: "pi \"zero\""), as: UTF8.self)
                == #"{"n":25,"query":"pi \"zero\"","target_snippet_size":100}"#,
          "a search is posted with the query, the count and the snippet size the search box sends")
    check(ClaudeAPI.codeSessionsPath() == "/v1/code/sessions?limit=200"
            && ClaudeAPI.codeSessionsPath(after: "a|b=").hasSuffix("&cursor=a%7Cb%3D"),
          "Code sessions are listed two hundred at a time, the cursor carried as given")
    let headers = ClaudeAPI.codeHeaders(org: org)
    check(headers["x-organization-uuid"] == org && headers["anthropic-beta"] == "ccr-byoc-2025-07-29"
            && headers["X-Frame-CP"] == nil,
          "the session list names the organization and its beta, and none of the artifact service's headers")
    check(ClaudeAPI.codeSessionURL("cse_01WY8cUV").absoluteString == "https://claude.ai/code/session_01WY8cUV",
          "a session listed as cse_ opens as session_ under the same name")

    let projectPage = Data("""
        {"data":[
          {"uuid":"p-1","name":"Graft","description":"the app","is_private":true,"is_starred":false,
           "is_starter_project":false,"archived_at":null,"updated_at":"2026-11-07T10:00:00.000Z",
           "creator":{"uuid":"c","full_name":"Aaditya"}},
          {"uuid":"p-2","name":"","is_private":false,"is_starred":true,"is_starter_project":true,
           "archived_at":null,"updated_at":"2026-10-01T10:00:00Z"},
          {"uuid":"p-3","name":"Old","archived_at":"2026-09-01T00:00:00Z"}],
         "pagination":{"total":3,"limit":30,"offset":0,"has_more":true}}
        """.utf8)
    let listed = ClaudeAPI.projects(from: projectPage, account: mine)
    check(listed?.projects.map(\.id) == ["p-1", "p-2"] && listed?.hasMore == true,
          "an archived project is left off, as on the Projects page, and another page is followed")
    check(listed?.projects.last?.name == "Untitled" && listed?.projects.last?.isExample == true
            && listed?.projects.first?.creator == "Aaditya",
          "a project with no name is still listed, and the example project says so")
    check(ClaudeAPI.projects(from: Data("<html>".utf8), account: mine) == nil,
          "a page that is not a project list is refused, not read as an empty one")
    let merged = ClaudeAPI.merge([listed?.projects ?? []])
    check(merged.first?.id == "p-2", "a starred project comes first, as it does on claude.ai")
    check(merged.first?.openURL.absoluteString == "https://claude.ai/project/p-2",
          "a project opens at its own page")

    let searchPage = Data("""
        {"data":[
          {"conversation":{"uuid":"c-2","name":"Camera Pi","updated_at":"2026-11-06T10:00:00Z",
                           "project_uuid":"p-1","is_archived":true,"is_starred":true},
           "matched_snippet":{"text":"a raspberry camera","matches":[{"start":2,"end":11}]},
           "title_matches":[],"semantic_rank":1},
          {"conversation":{"uuid":"c-1","name":"Raspberry Pi Pico","updated_at":"2026-11-07T10:00:00Z",
                           "project_uuid":null,"is_archived":false},
           "matched_snippet":{"text":"","matches":[]},"title_matches":[{"start":0,"end":9}],"semantic_rank":0}],
         "next_page_token":null,"executed_mode":"hybrid"}
        """.utf8)
    let chats = ClaudeAPI.chats(from: searchPage, account: mine) ?? []
    check(chats.count == 2 && chats[0].isArchived && chats[0].isStarred && chats[0].project == "p-1"
            && chats[1].titleMatches == [0..<9] && chats[0].snippetMatches == [2..<11],
          "a found chat keeps its project, its archive and star, and where the query matched")
    check(chats[1].openURL?.absoluteString == "https://claude.ai/chat/c-1", "a chat opens at its own page")

    let sessionPage = Data("""
        {"data":[
          {"id":"cse_here","title":"Fix the graft build","status":"active","environment_kind":"bridge",
           "last_event_at":"2026-11-07T09:00:00Z","config":{"sources":[]}},
          {"id":"cse_cloud","title":"Graft release notes","status":"archived","environment_kind":"anthropic_cloud",
           "updated_at":"2026-11-01T09:00:00Z","config":{"sources":[{"url":"https://github.com/a/claude-graft"}]}},
          {"id":"cse_far","title":"Graft on the mini","status":"active","environment_kind":"bridge"},
          {"id":"cse_carried","title":"Graft carried over","status":"active","environment_kind":"bridge"},
          {"id":"cse_other","title":"Pico camera","status":"active","environment_kind":"bridge"}],
         "next_cursor":"MTc5"}
        """.utf8)
    let sessions = ClaudeAPI.codeSessions(from: sessionPage)
    check(sessions?.next == "MTc5" && sessions?.sessions.count == 5
            && sessions?.sessions[1].inCloud == true && sessions?.sessions[1].isArchived == true
            && sessions?.sessions[1].repository == "https://github.com/a/claude-graft",
          "a session list is read with its cursor, where each ran, and its repository")
    check(ClaudeAPI.codeSessions(from: Data(#"{"data":[{"id":"cse_here"},{}]}"#.utf8)) == nil
            && ClaudeAPI.codeSessions(from: Data(#"{"data":[{"id":""}]}"#.utf8)) == nil
            && ClaudeAPI.codeSessions(from: Data(#"{"data":[],"next_cursor":17}"#.utf8)) == nil
            && ClaudeAPI.codeSessions(from: Data(#"{"data":[],"next_cursor":null}"#.utf8))?.sessions.isEmpty == true,
          "an unreadable session or cursor cannot end a complete list and make a transcript look gone")
    let transcriptHere = URL(fileURLWithPath: "/tmp/here.jsonl")
    let listedAt = Date().addingTimeInterval(60)
    let local = [
        LocalCodeSession(bridgeIds: ["cse_here"], owner: "acct-mine", organization: "org-chat", title: "Fix the graft build",
                         folder: "/Users/Shared/graft", transcript: transcriptHere,
                         lastActive: Date(), folderIsHere: true),
        LocalCodeSession(bridgeIds: ["cse_carried"], owner: "acct-mine", organization: "org-chat", title: "Graft carried over",
                         folder: "/Users/someone-else/graft", transcript: URL(fileURLWithPath: "/tmp/c.jsonl"),
                         lastActive: Date(), folderIsHere: false),
        LocalCodeSession(bridgeIds: ["cse_deleted"], owner: "acct-mine", organization: "org-chat", title: "Graft notes, deleted",
                         folder: "/Users/Shared/graft", transcript: URL(fileURLWithPath: "/tmp/d.jsonl"),
                         lastActive: Date(), folderIsHere: true),
        LocalCodeSession(bridgeIds: ["cse_someone"], owner: "acct-other", organization: "org-chat", title: "Graft, not this account",
                         folder: "/Users/Shared/graft", transcript: URL(fileURLWithPath: "/tmp/o.jsonl"),
                         lastActive: Date(), folderIsHere: true),
    ]
    let remote = sessions?.sessions ?? []
    let hits = ClaudeAPI.codeHits("graft", account: mine, accountUuid: "acct-mine", organization: "org-chat",
                                  remote: remote, complete: true, listedAt: listedAt, local: local)
    func place(_ id: String) -> SearchHit.Place? { hits.first { $0.id == id }?.place }
    check(place("cse_here") == .thisMac && place("cse_cloud") == .cloud && place("cse_far") == .otherMac
            && place("cse_carried") == .otherMac,
          "a Code session is placed on this Mac only when its transcript is here and its folder could be")
    check(hits.first { $0.id == "cse_here" }?.folder == "/Users/Shared/graft"
            && hits.first { $0.id == "cse_here" }?.titleMatches == [8..<13],
          "a session found here carries its folder, and the word that matched its title")
    check(!hits.contains { $0.id == "cse_other" },
          "a session whose title and folder do not hold every word is left out")
    let gone = hits.filter { $0.place == .goneFromClaude }
    check(gone.count == 1 && gone.first?.title == "Graft notes, deleted" && gone.first?.openURL == nil
            && gone.first?.transcript?.path == "/tmp/d.jsonl",
          "a transcript of this account's that claude.ai no longer lists is found, and opens in Finder")
    var continued = local[2]
    continued.carriedOn = true
    let carriedOn = ClaudeAPI.codeHits("graft", account: mine, accountUuid: "acct-mine", organization: "org-chat",
                                       remote: remote, complete: true, listedAt: listedAt,
                                       local: [local[0], local[1], continued, local[3]])
    check(!carriedOn.contains { $0.place == .goneFromClaude },
          "an earlier half of a conversation that goes on is not called gone from claude.ai")
    let partial = ClaudeAPI.codeHits("graft", account: mine, accountUuid: "acct-mine", organization: "org-chat",
                                     remote: remote, complete: false, listedAt: listedAt, local: local)
    check(!partial.contains { $0.place == .goneFromClaude },
          "nothing is called gone from claude.ai when the session list was not read to its end")
    let otherOrg = ClaudeAPI.codeHits("graft", account: mine, accountUuid: "acct-mine", organization: "org-team",
                                      remote: remote, complete: true, listedAt: listedAt, local: local)
    let noOrg = ClaudeAPI.codeHits("graft", account: mine, accountUuid: "acct-mine", organization: nil,
                                   remote: remote, complete: true, listedAt: listedAt, local: local)
    check(!otherOrg.contains { $0.place == .goneFromClaude } && !noOrg.contains { $0.place == .goneFromClaude },
          "a session owned under another organization than the list was read for is not called gone from claude.ai")
    let stale = ClaudeAPI.codeHits("graft", account: mine, accountUuid: "acct-mine", organization: "org-chat",
                                   remote: remote, complete: true, listedAt: Date().addingTimeInterval(-60),
                                   local: local)
    check(!stale.contains { $0.place == .goneFromClaude },
          "a transcript that moved on after its session list was read is not called gone from claude.ai")
    let listRead = Date()
    check(ClaudeAPI.localReadServes(listRead.addingTimeInterval(1), list: listRead, now: listRead, lifetime: 120)
            && !ClaudeAPI.localReadServes(listRead.addingTimeInterval(-1), list: listRead, now: listRead, lifetime: 120)
            && !ClaudeAPI.localReadServes(listRead, list: listRead, now: listRead.addingTimeInterval(121), lifetime: 120),
          "this Mac's transcripts are read again when a session list is newer than them, or they are two minutes old")
    check(ClaudeAPI.codeMatch("mini graft", title: "Graft on the mini", also: []) != nil
            && ClaudeAPI.codeMatch("graft cloud", title: "Graft release notes",
                                   also: ["https://github.com/a/claude-graft"]) == nil,
          "every word must be found, in any order, in the title or the folder")

    let other = ClaudeAPI.chats(from: Data("""
        {"data":[{"conversation":{"uuid":"o-1","name":"Lent pico"},"semantic_rank":0}]}
        """.utf8), account: lent) ?? []
    let order = ClaudeAPI.interleave([chats + hits, other]).map(\.id)
    check(Array(order.prefix(3)) == ["c-1", "o-1", "c-2"],
          "each account's best chat comes before any account's second")
    check(order.dropFirst(3).first == "cse_here" || order.dropFirst(3).allSatisfy { $0.hasPrefix("cse_") || $0.hasPrefix("local:") },
          "Code sessions follow the chats")

    let bold = ClaudeAPI.highlighted("🙂 raspberry", [3..<12, 40..<50])
    let strong = bold.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }
        .map { String(bold[$0.range].characters) }
    check(strong == ["raspberry"],
          "matches are counted in UTF-16 as the page counts them, and one past the end is dropped")

    let now = Date()
    let all = chats + hits
    var filters = SearchFilters()
    check(!all.filter { filters.admits($0, now: now) }.contains { $0.isArchived },
          "a search starts with archived chats and sessions hidden, as claude.ai's box does")
    filters.status = .archived
    check(all.filter { filters.admits($0, now: now) }.map(\.id).sorted() == ["c-2", "cse_cloud"],
          "archived alone shows only what was archived")
    filters = SearchFilters(status: .any, place: .thisMac)
    check(all.filter { filters.admits($0, now: now) }.map(\.id) == ["cse_here"],
          "asking where a session ran leaves chats out")
    filters = SearchFilters(status: .any, place: .goneFromClaude)
    check(all.filter { filters.admits($0, now: now) }.count == 1, "gone from claude.ai can be asked for alone")
    filters = SearchFilters(status: .any, project: .none)
    check(filters.projectIsAvailable(in: []), "No Project stays available when there are no projects")
    check(all.filter { filters.admits($0, now: now) }.map(\.id) == ["c-1"],
          "no project means a chat outside every project, not a Code session")
    filters = SearchFilters(status: .any, project: .project("p-1"))
    let options = listed?.projects ?? []
    check(filters.projectIsAvailable(in: options) && !filters.projectIsAvailable(in: [])
            && !SearchFilters(account: lent, project: .project("p-1")).projectIsAvailable(in: options),
          "a project filter expires when an organization or account change takes it out of the menu")
    check(all.filter { filters.admits($0, now: now) }.map(\.id) == ["c-2"], "one project shows its chats")
    filters = SearchFilters(status: .any, starredOnly: true)
    check(all.filter { filters.admits($0, now: now) }.map(\.id) == ["c-2"], "starred only shows starred chats")
    filters = SearchFilters(kind: .code, status: .any)
    check(all.filter { filters.admits($0, now: now) }.allSatisfy { $0.kind == .code }, "Code sessions alone")
    filters = SearchFilters(status: .any, age: .day)
    let aged = [SearchHit(id: "x", account: mine, kind: .chat, title: "t", snippet: "", snippetMatches: [],
                          titleMatches: [], project: nil, updated: now.addingTimeInterval(-2 * 86_400),
                          isArchived: false, isStarred: false, place: nil, folder: nil, transcript: nil,
                          rank: 0, openURL: nil)]
    check(aged.filter { filters.admits($0, now: now) }.isEmpty, "the past day leaves out a chat two days old")
    filters = SearchFilters(status: .any, account: lent)
    check(([chats, other].joined()).filter { filters.admits($0, now: now) }.map(\.id) == ["o-1"],
          "one account shows only what that account found")
    check(!SearchFilters().isNarrowed && SearchFilters(starredOnly: true).isNarrowed,
          "the filters know when they narrow anything")

    // A sandbox of its own, so the transcripts the sweep checks above are not
    // read here and these are not read there.
    let saved = Graft.claudeProjectsOverride
    Graft.claudeProjectsOverride = root.appending(path: "search-projects")
    _ = makeTranscript(session: "aaaaaaaa-1111-4111-8111-111111111111", bridge: "cse_localone", title: "Graft here")
    let elsewhere = Graft.claudeProjects.appending(path: "-Users-gone-work")
    try! fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try! """
        {"type":"bridge-session","sessionId":"s","bridgeSessionId":"cse_carriedone","lastSequenceNum":0,"ownerAccountUuid":"\(ownerAccount)","ownerOrganizationUuid":"\(ownerOrg)"}
        {"promptId":"p","cwd":"/Users/nobody-who-lives-here-\(UUID().uuidString)/work","type":"user","message":{"role":"user","content":"hi"},"uuid":"u","timestamp":"2026-08-29T17:00:00.000Z"}
        """.write(to: elsewhere.appending(path: "bbbbbbbb-1111-4111-8111-111111111111.jsonl"), atomically: true, encoding: .utf8)
    let read = LocalCodeSessions.read()
    check(read.first { $0.bridgeIds == ["cse_localone"] }.map { $0.folderIsHere && $0.title == "Graft here" } == true,
          "this Mac's transcripts are found by the ids claude.ai lists their sessions under")
    check(read.first { $0.bridgeIds == ["cse_carriedone"] }?.folderIsHere == false,
          "a transcript carried from a home this Mac does not have is known as another Mac's")
    check(read.first { $0.bridgeIds == ["cse_carriedone"] }?.organization == ownerOrg,
          "a transcript here carries the organization it was owned under, as the sweep read it")
    Graft.claudeProjectsOverride = saved

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func source(_ name: String) -> String {
        (try? String(contentsOf: repo.appending(path: "Sources/App/\(name)"), encoding: .utf8)) ?? ""
    }
    let center = source("ProjectCenter.swift")
    let views = source("ProjectsView.swift")
    let model = source("Projects.swift")
    check(!center.isEmpty && !center.contains("Timer") && !center.contains("onReceive")
            && !views.contains("Timer") && !views.contains("onReceive"),
          "projects and searches are asked for when a person asks, never on a timer")
    check(!center.contains("throw ClaudeWebSession.Failure.signedOut\n        } catch {\n            return (found, false)")
            && center.contains("let code = await codeSessions(id, org: org, session: session, generation: generation)"),
          "an account whose Code session list is refused still has its chats searched, and is not signed out for it")
    check(center.contains("let local = await localSessions(readSince: code.read)")
            && center.contains("organization: org, remote: code.sessions, complete: code.complete")
            && center.contains("listedAt: code.read, local: local"),
          "a search sets each account's session list beside a read of this Mac's transcripts made after it")
    check(center.contains("askForProjectsNotYetAsked()") && !center.contains("if projects.isEmpty { refreshProjects() }")
            && center.contains("filter { projectStates[$0] == nil }"),
          "a search asks for projects only from accounts never asked, not from every account whenever none has any")
    check(views.contains(".onSubmit { if !center.searching { center.search(query) } }"),
          "Return held in the search field starts no second search while one is running, as the button starts none")
    check(source("ArtifactExport.swift").contains("try await Task.detached(priority: .userInitiated) {")
            && source("ArtifactExport.swift").contains("try await zip(folder"),
          "a many-file export waits for its archive off the main thread")
    // A note's text as Swift reads its literal: the closing delimiter's
    // indentation off every line, and a line ending in a backslash joined to
    // the next.
    func notes(in text: String) -> [String] {
        text.components(separatedBy: "static let note = L10n.text(\"\"\"\n").dropFirst().compactMap { rest in
            guard let end = rest.range(of: "\"\"\")") else { return nil }
            let lines = rest[..<end.lowerBound].components(separatedBy: "\n")
            let indent = lines.last ?? ""
            return lines.dropLast()
                .map { $0.hasPrefix(indent) ? String($0.dropFirst(indent.count)) : "" }
                .joined(separator: "\n").replacingOccurrences(of: "\\\n", with: "")
        }
    }
    let pageNotes = notes(in: source("ArtifactsView.swift")) + notes(in: views)
    func strings(_ language: String) -> [String: String] {
        let file = repo.appending(path: "Resources/\(language).lproj/Localizable.strings")
        return (try? Data(contentsOf: file)).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: String]
        } ?? [:]
    }
    let russianNotes = strings("ru")
    check(ClaudeListCount.projects(1) == "1 project" && ClaudeListCount.projects(0) == "0 projects"
            && ClaudeListCount.artifacts(1) == "1 artifact" && ClaudeListCount.artifacts(2) == "2 artifacts",
          "the filtered list uses the singular for one project or artifact only")
    check(ClaudeListCount.results(1, of: 1) == "1 result" && ClaudeListCount.results(0, of: 0) == "0 results"
            && ClaudeListCount.results(0, of: 1) == "0 of 1 result" && ClaudeListCount.results(1, of: 2) == "1 of 2 results",
          "a filtered search names the total number of results, not the number still visible")
    check(["%ld project", "%ld artifact", "%ld result", "%1$ld of %2$ld result"].allSatisfy {
        russianNotes[$0] != nil && russianNotes[$0] == russianNotes[$0 + "s"]
    }, "Russian keeps its count labels when just one item is listed")
    check(pageNotes.count == 3 && !source("ArtifactsView.swift").contains("static let note = \"\"\"")
            && !views.contains("static let note = \"\"\""),
          "the Artifacts, Projects and Search Chats notes are each looked up in the catalog")
    check(pageNotes.allSatisfy { note in russianNotes[note].map { $0 != note } ?? false },
          "each of those notes reads in Russian when macOS does")
    check(views.contains(".onSubmit { if !center.searching { center.search(query) } }") && !views.contains("onChange(of: query"),
          "a search goes out on Return or the button, never as the query is typed")
    check(!center.contains("URLSession") && !model.contains("URLSession"),
          "projects and searches go from claude.ai's own page, never from a request Graft builds")
    check(!model.contains(".write(") && !model.contains("saveTranscriptCache"),
          "a search reads the sweep's transcript cache and never writes it")
    check(source("ArtifactCenter.swift").contains(#"path.hasPrefix("/api/frame/") ? ArtifactAPI.headers"#),
          "the artifact service's headers go to the artifact service alone")
    check(center.contains("accounts.$accounts") && center.contains("accounts.$lastSignIn")
            && !views.contains("ArtifactSignInWindow") && !center.contains("ArtifactSignInWindow")
            && views.contains("accounts.signInNewAccount()"),
          "one sign-in serves every pane: an account added or signed out in one is added or gone in all")
    check(source("ArtifactCenter.swift").contains("guard loadGenerations[id] == generation, account(id) != nil else { return }")
            && source("ArtifactCenter.swift").contains("artifacts = ArtifactAPI.merge(accounts.compactMap { lists[$0.id] })")
            && !source("ArtifactCenter.swift").contains("merge(Array(lists.values))")
            && center.contains("guard generation == self.searchGeneration, accounts.account(id) != nil else { continue }")
            && center.contains("results = ClaudeAPI.interleave(accounts.accounts.compactMap { lists[$0.id] })")
            && center.contains("var current: Bool { accounts.account(id) != nil && projectGenerations[id] == generation }")
            && center.contains("guard current else { return }\n            projectLists[id] = found"),
          "an account signed out while its list or search was running does not come back with what it found")
    check(source("ArtifactCenter.swift").components(separatedBy: "lastSignIn = SignIn(account: id, at: Date(), moved: true)").count == 2
            && center.contains("if moved {\n"),
          "an account moved to another organization is announced as moved, and its projects and results are asked for again")
    check(source("ArtifactCenter.swift").components(separatedBy: "lastSignIn = SignIn(account: id, at: Date(), moved: change.moved)").count == 2
            && source("ArtifactCenter.swift").components(separatedBy: "lastSignIn = SignIn(").count == 3
            && source("ArtifactCenter.swift").contains("ArtifactAccounts.signedIn(accounts, store: id, as: identity, replacing: target)")
            && source("ArtifactCenter.swift").contains("for earlier in change.retired { retire(earlier) }"),
          "a sign-in is announced under the store it was made in, whether it adds an account or finds one already there")
}

section("What’s New is shown once, after an update")
do {
    let news = WhatsNew.releases.first { $0.version == "2.3" }
    check(news != nil && WhatsNew.unseen(running: "2.3.0", seen: "2.2.1", usedBefore: true) == news,
          "an update to a release with something new shows it")
    check(WhatsNew.unseen(running: "2.3.0", seen: nil, usedBefore: true) == news,
          "so does an update from a version that kept no record of what it had shown")
    check(WhatsNew.unseen(running: "2.3.0", seen: nil, usedBefore: false) == nil,
          "a first install is shown nothing")
    check(WhatsNew.unseen(running: "2.3.0", seen: "2.3.0", usedBefore: true) == nil,
          "a release already seen is not shown again")
    check(WhatsNew.unseen(running: "2.3.1", seen: "2.3.0", usedBefore: true) == nil,
          "nor by a patch to it")
    check(WhatsNew.unseen(running: "2.3.1", seen: "2.2.1", usedBefore: true) == news,
          "an update that skipped the release itself still shows what it brought")
    check(WhatsNew.unseen(running: "9.9.0", seen: "2.3.0", usedBefore: true) == nil,
          "a release with nothing written for it shows nothing")
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func strings(_ language: String) -> [String: String] {
        let file = repo.appending(path: "Resources/\(language).lproj/Localizable.strings")
        return (try? Data(contentsOf: file)).flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: String]
        } ?? [:]
    }
    let english = strings("en"), russian = strings("ru")
    let lines = WhatsNew.releases.flatMap(\.items).flatMap { [$0.title, $0.detail] }
    check(lines.allSatisfy { line in english[line] == line && russian[line].map { $0 != line } == true },
          "every line of it is in the catalog and reads in Russian when macOS does")
    check(WhatsNew.asksForSupport(running: "2.3.0", asked: nil)
            && WhatsNew.asksForSupport(running: "2.3.0", asked: "2.2"),
          "a donation is asked for once the list of a release has been put away")
    check(!WhatsNew.asksForSupport(running: "2.3.0", asked: "2.3")
            && !WhatsNew.asksForSupport(running: "2.3.1", asked: "2.3"),
          "and not again for that release, however often the list is opened or patched")
    let app = (try? String(contentsOf: repo.appending(path: "Sources/App/ClaudeGraftApp.swift"))) ?? ""
    check(app.contains("Shared.whatsNew.start(usedBefore: lastWindow != nil)")
            && app.contains("&& Shared.whatsNew.showing == nil"),
          "an update with something to show opens the window even where it was left closed")
}

section("A chat two Claudes both carried on becomes two")
do {
    // Two Claudes carrying one chat on from the same point each write a
    // transcript of their own, and one record can point at only one of them.
    try? fm.removeItem(at: Graft.mirrorStateFile)
    let source = makeProfile("Claude-Split-Src", account: "SSRC", org: "SSRCORG")
    let borrower = makeProfile("Claude-Split", account: "SOWN", org: "SOWNORG")
    let srcOrg = source.appending(path: "claude-code-sessions/SSRC/SSRCORG")
    let ownOrg = borrower.appending(path: "claude-code-sessions/SOWN/SOWNORG")
    let name = "local_split.json"
    let shared: [String: Any] = ["sessionId": "local_split", "isArchived": false, "lastActivityAt": 1000,
                                 "lastAssistantUuid": "reply-0", "cliSessionId": "cli-0",
                                 "title": "Plan the trip", "titleSource": "auto"]
    writeChatRecord(shared, ownOrg, name)
    writeChatRecord(shared, srcOrg, name)
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    func chats(_ folder: URL) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter(Graft.isRecordName).sorted()
    }
    func single(_ title: String = "Plan the trip") -> Bool {
        chats(ownOrg) == [name] && chats(srcOrg) == [name]
            && chatRecord(ownOrg, name)["title"] as? String == title
            && chatRecord(srcOrg, name)["title"] as? String == title
    }

    editChatRecord(srcOrg, name) { $0["isArchived"] = true }
    editChatRecord(ownOrg, name) { $0["lastFocusedAt"] = 2000 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(single(), "an archive on one side and a look on the other leave one chat under its own title")
    editChatRecord(ownOrg, name) { $0["isArchived"] = false; $0["resumedAt"] = 2500 }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(single() && chatRecord(srcOrg, name)["isArchived"] as? Bool == false,
          "and so does bringing it back from the archive on the other side")
    editChatRecord(srcOrg, name) { $0["lastActivityAt"] = 3000; $0["lastAssistantUuid"] = "reply-1"; $0["cliSessionId"] = "cli-1" }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(single() && chatRecord(ownOrg, name)["lastAssistantUuid"] as? String == "reply-1",
          "a chat carried on in one Claude reaches the other as it is, with no mark")

    editChatRecord(srcOrg, name) { $0["lastActivityAt"] = 4000; $0["lastAssistantUuid"] = "reply-src"; $0["cliSessionId"] = "cli-src" }
    editChatRecord(ownOrg, name) { $0["lastActivityAt"] = 4100; $0["lastAssistantUuid"] = "reply-own"; $0["cliSessionId"] = "cli-own" }
    Graft.runningClaudesOverride = { [borrower] }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check(chats(ownOrg) == [name] && chats(srcOrg) == [name]
            && chatRecord(ownOrg, name)["lastAssistantUuid"] as? String == "reply-own"
            && chatRecord(srcOrg, name)["lastAssistantUuid"] as? String == "reply-src",
          "a chat both Claudes carried on is left as each has it while either of them is open")
    Graft.runningClaudesOverride = { [] }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    let halves = chats(ownOrg)
    check(halves.count == 2 && chats(srcOrg) == halves, "and once both are closed it is two chats in both profiles")
    let other = halves.first { $0 != name } ?? name
    let srcName = Graft.claudeName(of: source), ownName = Graft.claudeName(of: borrower)
    check([srcOrg, ownOrg].allSatisfy {
            chatRecord($0, name)["lastAssistantUuid"] as? String == "reply-src"
                && chatRecord($0, name)["title"] as? String == "Plan the trip (\(srcName))" },
          "the source's half keeps the chat, titled with the name of the Claude that carried it on")
    check([srcOrg, ownOrg].allSatisfy {
            chatRecord($0, other)["lastAssistantUuid"] as? String == "reply-own"
                && chatRecord($0, other)["cliSessionId"] as? String == "cli-own"
                && chatRecord($0, other)["sessionId"] as? String == String(other.dropLast(5))
                && chatRecord($0, other)["title"] as? String == "Plan the trip (\(ownName))" },
          "and the borrower's half becomes a chat of its own, titled with its Claude's name")
    check([name, other].allSatisfy { chatRecord(ownOrg, $0)["titleSource"] as? String == "user" },
          "both titles are kept as given rather than giving way to Claude's next guess")
    editChatRecord(ownOrg, other) { $0["lastFocusedAt"] = 5000 }
    editChatRecord(srcOrg, other) { $0["isArchived"] = true }
    Graft.mirrorChatFolders(ownOrg, srcOrg)
    check([srcOrg, ownOrg].allSatisfy {
        chatRecord($0, other)["lastFocusedAt"] as? Int == 5000 && chatRecord($0, other)["isArchived"] as? Bool == true
    }, "edits made on both sides immediately after a split survive the next pass")
    check(chats(ownOrg).count == 2 && chatRecord(srcOrg, other)["title"] as? String == "Plan the trip (\(ownName))",
          "and a half shown on one side and archived on the other stays one chat, its title marked once")
    check(Graft.mirrorChatFolders(ownOrg, srcOrg) == 0, "after which a pass has nothing to carry")
    check(Graft.claudeName(of: Graft.mainProfile) == "Claude" && Graft.claudeName(of: borrower) == "Claude-Split",
          "Claude's own profile is called Claude, and a profile with no shortcut by its folder")
    for profile in [source, borrower] { try? fm.removeItem(at: profile) }
}

section("Going back hands an unfiled chat back too")
do {
    // A borrowed unfiled chat carries this profile's own origin, so its bytes
    // never match the source's copy; what decides whether it was borrowed is
    // the conversation, not the alias.
    let main = makeProfile("Claude", account: "AAAA", org: "ORG-A", chats: ["shared"])
    let work = makeProfile("Claude-Work", account: "BBBB", org: "ORG-B", chats: ["mine"])
    let cwd = main.appending(path: "scratch-workspaces/AAAA/ORG-A/scratch-2026-10-03-abcdef")
    try! fm.createDirectory(at: cwd, withIntermediateDirectories: true)
    let record: [String: Any] = ["sessionId": "local_unfiled", "cliSessionId": "transcript",
        "cwd": cwd.path, "originCwd": cwd.path, "title": "Unfiled", "lastActivityAt": 100]
    try! JSONSerialization.data(withJSONObject: record)
        .write(to: main.appending(path: "claude-code-sessions/AAAA/ORG-A/local_unfiled.json"))
    Graft.graft(from: main, into: work)
    check(chatsVisible(to: work).contains("local_unfiled.json"),
          "a profile borrowing an unfiled chat is shown it")
    Graft.ungraft(work)
    check(chatsVisible(to: work) == ["local_mine.json"],
          "and going back hands it back with the rest, though its copy names this profile's own folder")
    check(Graft.exists(main.appending(path: "claude-code-sessions/AAAA/ORG-A/local_unfiled.json")),
          "while the profile it came from keeps it")
    for profile in [main, work] { try? fm.removeItem(at: profile) }
}

section("Scratch conversations keep their local sidebar classification")
do {
    let previous = Graft.applicationSupportOverride
    let isolated = root.appending(path: "scratch-origin-support")
    Graft.applicationSupportOverride = isolated
    defer { Graft.applicationSupportOverride = previous }
    let source = isolated.appending(path: "Claude")
    let borrower = isolated.appending(path: "Claude-Second")
    let one = borrower.appending(path: "claude-code-sessions/OWNACC/OWNORG")
    let other = source.appending(path: "claude-code-sessions/SRCACC/SRCORG")
    try! fm.createDirectory(at: one, withIntermediateDirectories: true)
    try! fm.createDirectory(at: other, withIntermediateDirectories: true)
    let cwd = source.appending(path: "scratch-workspaces/SRCACC/SRCORG/scratch-2026-10-03-abcdef")
    try! fm.createDirectory(at: cwd, withIntermediateDirectories: true)
    try! Data("working files".utf8).write(to: cwd.appending(path: "work.txt"))
    let record: [String: Any] = ["sessionId": "local_scratch", "cliSessionId": "original-transcript",
        "cwd": cwd.path, "originCwd": cwd.path, "title": "Unfiled chat", "lastActivityAt": 100,
        "isArchived": false]
    let name = "local_scratch.json"
    try! JSONSerialization.data(withJSONObject: record).write(to: other.appending(path: name))
    try! Data("{}".utf8).write(to: other.appending(path: "local_keep.json"))
    Graft.mirrorChatFolders(one, other)
    func read(_ folder: URL) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: name))) as! [String: Any]
    }
    let alias = borrower.appending(path: "scratch-workspaces/SRCACC/SRCORG/scratch-2026-10-03-abcdef")
    check(read(one)["originCwd"] as? String == alias.path,
          "an imported unfiled chat is recognized under the receiving profile's scratch root")
    check(read(one)["cwd"] as? String == cwd.path && read(one)["cliSessionId"] as? String == "original-transcript",
          "the working directory and transcript identifier remain unchanged for resuming")
    check(Graft.isSymlink(alias) && Graft.samePath(alias, cwd)
          && (try? String(contentsOf: alias.appending(path: "work.txt"))) == "working files",
          "the local origin points at the original working files without moving them")
    check(Graft.mirrorChatFolders(one, other) == 0 && read(other)["originCwd"] as? String == cwd.path,
          "a second synchronization preserves both profiles' classification without treating it as an edit")
    var changed = read(one)
    changed["title"] = "Renamed on second account"
    changed["isArchived"] = true
    changed["lastActivityAt"] = 200
    try! JSONSerialization.data(withJSONObject: changed).write(to: one.appending(path: name))
    Graft.mirrorChatFolders(one, other)
    check(read(other)["title"] as? String == "Renamed on second account"
          && read(other)["isArchived"] as? Bool == true && read(other)["originCwd"] as? String == cwd.path,
          "renames and archive changes propagate while the source keeps its own scratch origin")
    check(Graft.mirrorChatFolders(one, other) == 0 && read(one)["originCwd"] as? String == alias.path,
          "subsequent launches retain the corrected no-folder classification")
    var archived = read(other)
    archived["isArchived"] = false
    archived["resumedAt"] = 300
    try! JSONSerialization.data(withJSONObject: archived).write(to: other.appending(path: name))
    var glanced = read(one)
    glanced["lastFocusedAt"] = 310
    try! JSONSerialization.data(withJSONObject: glanced).write(to: one.appending(path: name))
    Graft.mirrorChatFolders(one, other)
    check(read(one)["isArchived"] as? Bool == false && read(one)["lastFocusedAt"] as? Int == 310
          && read(other)["isArchived"] as? Bool == false && read(other)["lastFocusedAt"] as? Int == 310
          && read(one)["originCwd"] as? String == alias.path && read(other)["originCwd"] as? String == cwd.path,
          "an unfiled chat both sides changed is merged field by field, each side keeping its own origin")
    check(Graft.mirrorChatFolders(one, other) == 0,
          "and the merged unfiled chat is settled, not merged again on every pass")
    try! fm.removeItem(at: one.appending(path: name))
    Graft.mirrorChatFolders(one, other)
    check(!Graft.exists(other.appending(path: name)),
          "local scratch origins do not prevent an individual deletion from synchronizing")
    let project: [String: Any] = ["sessionId": "local_project", "cwd": "/a/project", "originCwd": "/a/project"]
    let projectData = try! JSONSerialization.data(withJSONObject: project)
    try! projectData.write(to: other.appending(path: "local_project.json"))
    Graft.mirrorChatFolders(one, other)
    check((try! Data(contentsOf: one.appending(path: "local_project.json"))) == projectData,
          "ordinary project records remain byte-for-byte unchanged")
}

section("What the background walks cost in memory, CPU and disk")
do {
    // 2.2.0 kept every record it parsed until the pass ended, and a history of
    // 66,000 records took Graft past 40 GB before macOS killed it.
    // Live heap, not the footprint: freed pages stay in the footprint, and a
    // walk that reuses what the one before it freed shows no growth at all.
    func liveHeap() -> Int? {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        return Int(stats.size_in_use)
    }
    /// What `work` left in memory, measured before the pool around it drains.
    func growth(_ work: () -> Void) -> Int {
        var grown = Int.max
        autoreleasepool {
            let before = liveHeap()
            work()
            if let before, let after = liveHeap() { grown = after - before }
        }
        return grown
    }
    /// The most `work` held at once, sampled from another thread while it ran.
    func peak(_ work: () -> Void) -> Int {
        let start = liveHeap() ?? 0
        let highest = OSAllocatedUnfairLock(initialState: start)
        let stop = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        Thread {
            repeat {
                if let now = liveHeap() { highest.withLock { $0 = max($0, now) } }
            } while stop.wait(timeout: .now() + .milliseconds(1)) == .timedOut
            finished.signal()
        }.start()
        autoreleasepool { work() }
        stop.signal()
        finished.wait()
        return highest.withLock { $0 - start }
    }
    /// The CPU this thread spent on `work`, in seconds.
    func cpu(_ work: () -> Void) -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        work()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e9
    }
    // Not `resourceValues`: a URL keeps the size it first read, and with no
    // run loop turning it never reads again.
    func bytes(_ url: URL) -> Int {
        guard Graft.isDirectory(url) else { return ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0 }
        return ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).reduce(0) { $0 + bytes(url.appending(path: $1)) }
    }
    /// Every file under `url`, by what a write to it changes.
    func writes(_ url: URL) -> [String: String] {
        guard Graft.isDirectory(url) else {
            guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { return [:] }
            let written = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            return [url.path: "\(attributes[.systemFileNumber] ?? 0) \(written)"]
        }
        return ((try? fm.contentsOfDirectory(atPath: url.path)) ?? [])
            .reduce(into: [:]) { found, name in found.merge(writes(url.appending(path: name))) { kept, _ in kept } }
    }
    let previous = Graft.applicationSupportOverride
    let isolated = root.appending(path: "large-history-support")
    Graft.applicationSupportOverride = isolated
    defer { Graft.applicationSupportOverride = previous }
    let one = isolated.appending(path: "Claude-Second/claude-code-sessions/OWNACC/OWNORG")
    let other = isolated.appending(path: "Claude/claude-code-sessions/SRCACC/SRCORG")
    for folder in [one, other] { try! fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    // A hundred long chats of about 200 KB each, and a thousand short ones.
    // Small objects, as real turns are: one long string costs a parse little.
    for index in 0..<100 {
        let turns = (0..<2000).map { ["uuid": "turn-\($0)-of-chat-\(index)", "parentUuid": "turn-\($0 - 1)-of-chat-\(index)", "n": $0] }
        let record: [String: Any] = ["sessionId": "local_\(index)", "cliSessionId": "large-\(index)",
            "cwd": "/a/project", "originCwd": "/a/project", "title": "Chat \(index)",
            "lastActivityAt": 100, "turns": turns]
        try! JSONSerialization.data(withJSONObject: record).write(to: other.appending(path: "local_\(index).json"))
    }
    for index in 0..<1000 {
        let record: [String: Any] = ["sessionId": "local_short-\(index)", "cliSessionId": "short-\(index)",
            "cwd": "/a/project", "originCwd": "/a/project", "title": "Short chat \(index)", "lastActivityAt": 100]
        try! JSONSerialization.data(withJSONObject: record).write(to: other.appending(path: "local_short-\(index).json"))
    }
    let firstPeak = peak { Graft.mirrorChatFolders(one, other) }
    check(firstPeak < 8_000_000,
          "mirroring a large history holds one record at a time, never the whole history")
    check(Graft.mirrorChatFolders(one, other) == 0
            && (try? fm.contentsOfDirectory(atPath: one.path))?.count == 1100,
          "and every record still arrives, settled")

    // The other two walks read every record whole the first time through.
    let firstSweep = peak { _ = Graft.sessionStoreContents() }
    let pool = UsagePoolController()
    let profiles = [("main", isolated.appending(path: "Claude")), ("c2", isolated.appending(path: "Claude-Second"))]
    let firstLook = peak { _ = pool.lookUpRecords([], profiles: profiles) }
    check(firstSweep < 8_000_000, "the first session sweep over it holds one record at a time too")
    check(firstLook < 8_000_000, "and so does the menu bar's first look through it")

    // A leak too slow for one pass to show adds up over a day of them: the
    // walks below run every two seconds, at every launch and after every quit,
    // each as a queue's work item of its own.
    func repeated(_ walk: () -> Void) -> Int { growth { for _ in 0..<30 { autoreleasepool(invoking: walk) } } }
    let quietPasses = repeated { Graft.mirrorChatFolders(one, other) }
    let sweeps = repeated { _ = Graft.sessionStoreContents() }
    let looks = repeated { _ = pool.lookUpRecords([], profiles: profiles) }
    check(quietPasses < 2_000_000, "thirty quiet passes over it hold no more memory than one")
    check(sweeps < 2_000_000, "nor do thirty session sweeps")
    check(looks < 2_000_000, "nor thirty looks from the menu bar")

    // Disk: a pass that moves nothing writes nothing, and a history deleted
    // everywhere leaves no state behind it.
    let written = [one, other, isolated.appending(path: "ClaudeGraft")]
    let before = written.map(writes)
    for _ in 0..<10 { Graft.mirrorChatFolders(one, other) }
    check(written.map(writes) == before && before.allSatisfy { !$0.isEmpty },
          "quiet passes write nothing: not a record, not the mirror's state, not a log line")
    let state = [isolated.appending(path: "ClaudeGraft/mirrored-chats.json"), Graft.mirrorFieldsFolder]
    for folder in [one, other] {
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try? fm.removeItem(at: folder.appending(path: name))
        }
    }
    Graft.mirrorChatFolders(one, other)
    check(bytes(state[0]) < 4096 && bytes(state[1]) == 0,
          "and a history deleted from both sides leaves no baseline or fields behind")
    let logLine = String(repeating: "x", count: 2000)
    for _ in 0..<(Diagnostics.sizeLimit / 2000 + 200) { Diagnostics.note("storage.fill", ["padding": logLine]) }
    let logs = bytes(Diagnostics.file) + bytes(Diagnostics.file.deletingLastPathComponent().appending(path: "diagnostics.log.1"))
    check(logs <= 2 * Diagnostics.sizeLimit + 4096 && logs > Diagnostics.sizeLimit,
          "the diagnostics log keeps one older generation and never grows past it")

    // CPU: a quiet pass reads and hashes each record and parses none of them.
    // Long lists of numbers cost far more to parse than to read.
    let cpuOne = isolated.appending(path: "Claude-Numbers/claude-code-sessions/OWNACC/OWNORG")
    let cpuOther = isolated.appending(path: "Claude-Counted/claude-code-sessions/SRCACC/SRCORG")
    for folder in [cpuOne, cpuOther] { try! fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    for index in 0..<40 {
        let record: [String: Any] = ["sessionId": "local_n\(index)", "cwd": "/a/project", "originCwd": "/a/project",
                                     "title": "Numbers \(index)", "numbers": Array(0..<30_000)]
        try! JSONSerialization.data(withJSONObject: record).write(to: cpuOther.appending(path: "local_n\(index).json"))
    }
    Graft.mirrorChatFolders(cpuOne, cpuOther)
    let files = [cpuOne, cpuOther].flatMap { folder in
        ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).map { folder.appending(path: $0) }
    }
    let reading = cpu { for file in files { _ = Graft.digest((try? Data(contentsOf: file)) ?? Data()) } }
    var moved = -1
    let quiet = cpu { moved = Graft.mirrorChatFolders(cpuOne, cpuOther) }
    check(files.count == 80 && moved == 0 && quiet < reading * 2 + 0.02,
          "a quiet pass costs about what reading its records does, never a parse of each")
    try? fm.removeItem(at: isolated)
}

section("Project order follows the most recently reordered account")
do {
    func value(_ order: [String], _ time: Int) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: ["value": order, "tabId": "", "timestamp": time]), as: UTF8.self)
    }
    func presets(_ list: [(String, String, String)]) -> String {
        let items = list.map { ["id": $0.0, "name": $0.1, "target": ["kind": "local", "cwd": $0.2]] }
        return String(decoding: try! JSONSerialization.data(withJSONObject: ["state": ["presets": items], "version": 0]), as: UTF8.self)
    }
    func order(_ text: String?) -> [String]? {
        text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["value"] as? [String]
    }
    func time(_ text: String?) -> Double? {
        (text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["timestamp"] as? NSNumber)?.doubleValue
    }
    let presetsA = presets([("a-nas", "NAS", "/Volumes/NAS"), ("a-cv", "CV", "/cv"), ("a-only", "Only A", "/only-a")])
    let presetsB = presets([("b-cv", "CV", "/cv"), ("b-nas", "NAS", "/Volumes/NAS"), ("b-other", "Renamed", "/only-a-renamed")])
    let newer = [SidebarSync.ProjectInput(path: "/A", order: value(["/b", "preset::a-cv", "/a", "preset::a-nas", "preset::a-only"], 200), presets: presetsA),
                 SidebarSync.ProjectInput(path: "/B", order: value(["/a", "/b", "preset::b-nas"], 100), presets: presetsB)]
    let plan = SidebarSync.planProjectOrders(newer)
    check(plan["/A"] == nil && order(plan["/B"]) == ["/b", "preset::b-cv", "/a", "preset::b-nas"],
          "the newer order reaches the other account with its saved environments matched by name and folder")
    check(time(plan["/B"]) == 200, "the copied order keeps the time it was made, so the next pass has nothing to do")
    let settled = [newer[0], SidebarSync.ProjectInput(path: "/B", order: plan["/B"], presets: presetsB)]
    check(SidebarSync.planProjectOrders(settled).isEmpty, "two accounts already in step are left alone in both directions")
    let tie = [SidebarSync.ProjectInput(path: "/A", order: value(["/a", "/b"], 300), presets: presetsA),
               SidebarSync.ProjectInput(path: "/B", order: value(["/b", "/a"], 300), presets: presetsB)]
    check(SidebarSync.planProjectOrders(tie).isEmpty, "orders saved at the same moment do not take turns overwriting each other")
    let missing = [SidebarSync.ProjectInput(path: "/A", order: value(["/a", "/b"], 50), presets: presetsA),
                   SidebarSync.ProjectInput(path: "/B", order: nil, presets: nil)]
    check(order(SidebarSync.planProjectOrders(missing)["/B"]) == ["/a", "/b"],
          "an account that never stored an order receives one, keeping folders and repositories as they are")
    check(SidebarSync.planProjectOrders([SidebarSync.ProjectInput(path: "/A", order: nil, presets: nil),
                                         SidebarSync.ProjectInput(path: "/B", order: "not json", presets: nil)]).isEmpty,
          "nothing is written when no account has a readable order")
    let ownEntries = [SidebarSync.ProjectInput(path: "/A", order: value(["/b", "/a"], 400), presets: presetsA),
                      SidebarSync.ProjectInput(path: "/B", order: value(["preset::b-other", "/a", "/only-b", "/b"], 10), presets: presetsB)]
    check(order(SidebarSync.planProjectOrders(ownEntries)["/B"]) == ["/b", "/a", "preset::b-other", "/only-b"],
          "entries only the receiving account lists are kept after the copied order")
    let huge = [SidebarSync.ProjectInput(path: "/A", order: #"{"value":["/a"],"tabId":"","timestamp":1e19}"#, presets: nil),
                SidebarSync.ProjectInput(path: "/B", order: value(["/b"], 5), presets: nil)]
    check(order(SidebarSync.planProjectOrders(huge)["/B"]) == ["/a", "/b"],
          "a stored time too large for a whole number is copied as it is rather than stopping the pass")
    let displayed = SidebarSync.effectiveProjectOrder(value(["/stored"], 700), desktop: ["/shown", "/also"])
    check(order(displayed) == ["/shown", "/also"] && time(displayed) == 700,
          "the order Claude displays from its preferences file replaces the stored copy, keeping its time")
    check(order(SidebarSync.effectiveProjectOrder(nil, desktop: ["/only"])) == ["/only"]
          && SidebarSync.effectiveProjectOrder(value(["/kept"], 1), desktop: nil) == value(["/kept"], 1),
          "a missing preferences entry or stored copy leaves the other as it is")
    let projectScript = SidebarStorage.script
    check(projectScript.contains("const written = preferencesText(text, root);")
            && projectScript.contains("atomicWrite(file, written, mode);")
            && projectScript.contains("return {file, text, mode, written};")
            && projectScript.contains("if (writing && profile.prefs) item.prefs = writeProjectPreference(profile.path, profile.prefs);"),
          "the displayed order goes into the desktop settings file through the helper, keeping its layout and permissions")
    check(SidebarSync.translateProjectOrder(["preset::shared-id", "/x", "/x"], from: [], to: [["id": "shared-id"]]) == ["preset::shared-id", "/x"],
          "an environment both accounts share by identifier is kept and duplicates are dropped")
}

section("Dictation")

do {
    var hold = DictationGesture()
    check(hold.press(at: 0) == [.begin],
          "a press opens the microphone at once, since people speak as they press")
    check(hold.passed(0.1).isEmpty && hold.deadline == DictationGesture.tap,
          "and nothing is sent while it could still be the start of a shortcut")
    check(hold.passed(0.3) == [.commit], "a press held past a tap is dictation")
    check(hold.press(at: 1).isEmpty, "a second report of the same press starts nothing")
    check(hold.release(at: 4) == [.finish] && hold.state == .idle,
          "letting go ends the recording, and the words are typed")

    var quick = DictationGesture()
    _ = quick.press(at: 0)
    check(quick.release(at: 0.5) == [.commit, .finish],
          "a hold let go before the clock looked at it is still a hold")

    var twice = DictationGesture()
    _ = twice.press(at: 0)
    check(twice.release(at: 0.1).isEmpty && twice.state == .tapped(at: 0.1),
          "a tap waits to see whether a second one follows")
    check(twice.press(at: 0.3) == [.commit, .lock] && twice.isHandsFree,
          "a second tap keeps the recording going with no key held")
    check(twice.release(at: 2).isEmpty && twice.state == .locked,
          "however long that second tap is held")
    check(twice.otherKey(escape: false).isEmpty && twice.clicked().isEmpty,
          "typing or clicking while it records hands-free is no reason to stop")
    check(twice.press(at: 30) == [.finish], "the next press ends a hands-free recording")
    check(twice.release(at: 30.1).isEmpty && twice.state == .idle, "and its release starts nothing")

    var stray = DictationGesture()
    _ = stray.press(at: 0)
    _ = stray.release(at: 0.1)
    check(stray.passed(0.3).isEmpty, "a single tap is given time for its second")
    check(stray.passed(0.6) == [.cancel(.strayTap)] && stray.state == .idle,
          "and thrown away when none came")

    var late = DictationGesture()
    _ = late.press(at: 0)
    _ = late.release(at: 0.1)
    check(late.press(at: 2) == [.cancel(.strayTap), .begin] && late.state == .pressed(since: 2),
          "a tap long after another is a new press, not the second half of a double")

    var chord = DictationGesture()
    _ = chord.press(at: 0)
    check(chord.otherKey(escape: false) == [.cancel(.chord)] && chord.state == .spent,
          "another key under the held one is a shortcut being typed, not speech")
    check(chord.release(at: 1).isEmpty && chord.state == .idle,
          "and letting go of that shortcut types nothing")

    var clickedEarly = DictationGesture()
    _ = clickedEarly.press(at: 0)
    check(clickedEarly.clicked() == [.cancel(.chord)] && clickedEarly.state == .spent,
          "a click before the press has outlasted a tap is a modifier-click, not speech")
    var pointing = DictationGesture()
    _ = pointing.press(at: 0)
    _ = pointing.passed(0.3)
    check(pointing.clicked().isEmpty && pointing.state == .held,
          "once somebody is speaking, a click leaves the held recording going")
    check(pointing.release(at: 5) == [.finish], "and letting go still types what was said")

    var escaped = DictationGesture()
    _ = escaped.press(at: 0)
    _ = escaped.release(at: 0.1)
    _ = escaped.press(at: 0.2)
    _ = escaped.release(at: 0.3)
    check(escaped.otherKey(escape: true) == [.cancel(.escape)] && escaped.state == .idle,
          "Escape discards a hands-free recording")

    var cut = DictationGesture()
    _ = cut.press(at: 0)
    _ = cut.passed(0.3)
    cut.ended()
    check(cut.state == .spent && cut.keyIsExpectedDown && cut.release(at: 601).isEmpty && cut.state == .idle,
          "a recording stopped at its limit is not ended a second time by the release")
    var left = DictationGesture()
    _ = left.press(at: 0)
    _ = left.release(at: 0.1)
    _ = left.press(at: 0.2)
    _ = left.release(at: 0.3)
    left.ended()
    check(left.state == .idle && left.press(at: 700) == [.begin],
          "a hands-free recording that ended by itself leaves the key ready for the next one")

    check([DictationEnd.asked, .tooLong, .wentQuiet, .microphoneLost, .guarded].allSatisfy(\.keepsWords)
            && [DictationEnd.chord, .escape, .strayTap, .away, .switchedOff].allSatisfy { !$0.keepsWords },
          "what was said is typed unless the person took the press back or went away")
    check(!DictationEnd.escape.keepsHistory
            && [DictationEnd.chord, .strayTap, .away, .switchedOff, .asked, .microphoneLost].allSatisfy(\.keepsHistory),
          "what was heard stays in the history however the recording ended, unless Escape threw it away")

    check(DictationLimits.end(elapsed: 599, quietFor: 0, handsFree: false) == nil
            && DictationLimits.end(elapsed: 600, quietFor: 0, handsFree: false) == .tooLong
            && DictationLimits.end(elapsed: 600, quietFor: 0, handsFree: true) == .tooLong,
          "a recording ends at ten minutes however it was started")
    check(DictationLimits.end(elapsed: 100, quietFor: 60, handsFree: false) == nil
            && DictationLimits.end(elapsed: 100, quietFor: 44, handsFree: true) == nil
            && DictationLimits.end(elapsed: 100, quietFor: 45, handsFree: true) == .wentQuiet,
          "silence ends a hands-free recording and never a held one")
    check(DictationLimits.secondsLeft(elapsed: 500) == nil && DictationLimits.secondsLeft(elapsed: 575.5) == 25
            && DictationLimits.secondsLeft(elapsed: 700) == 0,
          "the last half minute is counted down")
    check(DictationLimits.backlog == 480_000, "fifteen seconds of sound are kept while the connection opens")

    var loud = Data()
    for index in 0..<1600 { withUnsafeBytes(of: Int16(index % 2 == 0 ? 16_384 : -16_384).littleEndian) { loud.append(contentsOf: $0) } }
    check(DictationSound.level(of: Data(count: 3200)) == -120 && DictationSound.level(of: Data()) == -120,
          "silence and no sound at all both read as the quietest there is")
    check(abs(DictationSound.level(of: loud) + 6.02) < 0.1, "half of full scale is six decibels below it")
    var quiet = DictationQuiet(startedAt: 0)
    quiet.heard(level: -60, at: 10)
    check(quiet.lasted(until: 20) == 20, "a room's hum is not a voice")
    quiet.heard(level: -20, at: 15)
    check(quiet.lasted(until: 20) == 5, "and quiet is counted from the last thing loud enough to be one")

    let request = DictationWire.request(token: " secret-login\n", language: "ru")
    let asked = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
    func item(_ name: String) -> String? { asked?.queryItems?.first { $0.name == name }?.value }
    check(request.url?.host == "api.anthropic.com" && request.url?.scheme == "wss",
          "what is said goes to Anthropic, over an encrypted connection")
    check(request.timeoutInterval > DictationLimits.longest,
          "a service that says nothing while it listens is not taken for one that has gone")
    check(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-login"
            && request.url?.absoluteString.contains("secret") == false,
          "the borrowed login rides in a header and never in the address")
    check(item("encoding") == "linear16" && item("sample_rate") == "16000" && item("channels") == "1"
            && item("language") == "ru",
          "the service is told the sound is sixteen-bit, 16 kHz, one channel, and in which language")
    check(asked?.queryItems?.contains { $0.name.contains("conversation") || $0.name.contains("organization") } == false,
          "and nothing ties a recording to a chat")
    check(DictationWire.language(preferred: ["ru-RU", "en"]) == "ru"
            && DictationWire.language(preferred: ["zh-Hans-CN"]) == "zh"
            && DictationWire.language(preferred: []) == "en"
            && DictationWire.language(preferred: ["x"]) == "en",
          "the language is the Mac's first, bare, and English when that cannot be read")

    check(DictationWire.frame(#"{"type": "TranscriptText", "data": "The quick brown fox."}"#) == .final("The quick brown fox.")
            && DictationWire.frame(#"{"type":"TranscriptInterim","data":"the qui"}"#) == .interim("the qui")
            && DictationWire.frame(#"{"type": "TranscriptEndpoint"}"#) == .endpoint,
          "settled words, a guess still forming and the end of an utterance are told apart")
    let refusal = #"{"type":"error","error":{"type":"permission_error","message":"Invalid authorization","details":{"error_visibility":"user_facing","error_code":"account_session_invalid"}},"request_id":"req_1"}"#
    check(DictationWire.frame(refusal) == .failure(message: "Invalid authorization", code: "account_session_invalid"),
          "a refused login is read as one, with the reason the service gave")
    check(DictationWire.frame(#"{"type":"TranscriptError","error_code":"overloaded"}"#)
            == .failure(message: nil, code: "overloaded")
            && DictationWire.frame("not json") == .other && DictationWire.frame(#"{"type":"Surprise"}"#) == .other,
          "an error mid-recording is a failure, and anything unrecognised is passed over")

    var heard = DictationTranscript()
    heard.take(.interim("the quick"))
    check(heard.spoken == "the quick" && heard.settled.isEmpty, "a guess is shown while it forms")
    heard.take(.final("The quick brown fox."))
    check(heard.spoken == "The quick brown fox.", "and its correction takes the guess's place")
    heard.take(.endpoint)
    heard.take(.interim("jumps"))
    heard.take(.final("  Jumps\nover.  "))
    check(heard.spoken == "The quick brown fox. Jumps over.",
          "utterances are joined in order on one line, since a line break typed into a chat sends it")
    heard.take(.endpoint)
    heard.take(.final("The quick brown fox. Jumps over. The end."))
    check(heard.spoken == "The quick brown fox. Jumps over. The end.",
          "a service that repeats everything so far is not typed twice")
    heard.take(.final("   "))
    check(heard.spoken.hasSuffix("The end."), "and an empty correction leaves what was heard")
    var short = DictationTranscript()
    short.take(.final("No"))
    short.take(.endpoint)
    short.take(.final("Nothing else"))
    check(short.spoken == "No Nothing else",
          "an utterance that only begins with the letters of the last one is not taken for a repeat of it")
    var revised = DictationTranscript()
    revised.take(.final("Their going home."))
    revised.take(.final("They're going home."))
    check(revised.spoken == "They're going home.", "a second correction of the same utterance replaces the first")
    var unsettled = DictationTranscript()
    unsettled.take(.final("First."))
    unsettled.take(.interim("sec"))
    check(unsettled.spoken == "First. sec",
          "a guess after a correction begins the next utterance, and the corrected one is kept")
    var unfinished = DictationTranscript()
    unfinished.take(.interim("only a guess"))
    check(unfinished.spoken == "only a guess", "words the service never got to correct are still typed")
    check(unsettled.guesses == 1 && unsettled.corrections == 1 && unfinished.guesses == 1 && unfinished.corrections == 0,
          "guesses and corrections are counted apart, for a log that may not hold the words")
    check(DictationWire.request(token: "t", language: "en").url?.query?.contains("forward_interims=typed") == true,
          "the service is asked for its guesses as they form, which is what the pill shows")

    check(DictationText.insertion("hello", before: "word", afterOwn: false) == " hello"
            && DictationText.insertion("hello", before: "word ", afterOwn: false) == "hello"
            && DictationText.insertion("hello", before: "", afterOwn: true) == "hello"
            && DictationText.insertion("hello", before: "(", afterOwn: false) == "hello",
          "a space goes in front only where the words would run into what is there")
    check(DictationText.insertion(", then", before: "word", afterOwn: true) == ", then",
          "never before punctuation that closes what came before")
    check(DictationText.insertion("hello", before: nil, afterOwn: true) == " hello"
            && DictationText.insertion("hello", before: nil, afterOwn: false) == "hello",
          "and in an app that says nothing, only after dictation's own last words")
    let long = String(repeating: "a", count: 45)
    check(DictationText.strokes(long).map(\.count) == [20, 20, 5], "words are typed twenty units to a press")
    let faces = String(repeating: "😀", count: 11) + "\u{E9}"
    let strokes = DictationText.strokes(faces)
    check(strokes.map(\.count) == [20, 3] && Array(faces.utf16) == strokes.flatMap { $0 },
          "no character is cut in half between two presses, and none is lost")
    check(DictationText.strokes("").isEmpty, "nothing said types nothing")

    check(DictationKey.key(code: 62) == .rightControl && DictationKey.key(code: 61) == .rightOption
            && DictationKey.key(code: 0) == .rightCommand,
          "a key nobody offers reads as Right Command, never as one that types")
    check(Set(DictationKey.all.map(\.code)).count == DictationKey.all.count && DictationKey.all.first == .rightCommand,
          "every offered key is a different key, Right Command first")
    check(DictationKey.rightCommand.isDown(flags: 0x100010) && !DictationKey.rightCommand.isDown(flags: 0x100008),
          "the left Command is not the right one")
    check(DictationKey.rightControl.isDown(flags: 0x42000) && !DictationKey.rightControl.isDown(flags: 0x40001),
          "the left Control is not the right one")

    let fresh = UserDefaults(suiteName: "graft-dictation-\(UUID().uuidString)")!
    check(!AppSettings(defaults: fresh).dictationEnabled && AppSettings(defaults: fresh).dictationKey == 54,
          "dictation is off until somebody turns it on, and its key is Right Command")
    check(!AppSettings(defaults: fresh).dictationCopies, "nothing is copied to the clipboard until that is asked for")
    check(AppSettings(defaults: fresh).dictationHistory == 0, "no history is kept until somebody asks for one")
    fresh.set(4, forKey: "dictationKey")
    check(AppSettings(defaults: fresh).dictationKey == 54, "a stored key that types is not taken")

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    func read(_ path: String) -> String {
        (try? String(contentsOf: repo.appending(path: path), encoding: .utf8)) ?? ""
    }
    let parts = ["Dictation", "DictationStream", "DictationMicrophone", "DictationTyping", "DictationController"]
        .map { read("Sources/App/\($0).swift") }
    check(parts.allSatisfy { !$0.isEmpty }, "dictation's source is there to be read")
    check(parts[1].contains("session: URLSession = UsageAPI.session") && !parts.joined().contains("URLSession("),
          "the login it borrows goes out through the session that writes nothing down")
    check(parts.allSatisfy { part in
              !["write(to", "FileHandle", "AVAudioFile", "FileManager", "UserDefaults"].contains { part.contains($0) } },
          "nothing said, heard or written down is kept on disk by what records, sends or types it")
    let keeping = read("Sources/App/DictationHistory.swift")
    check(!keeping.isEmpty && !["AVAudio", "pcm", "samples", "Diagnostics"].contains { keeping.contains($0) }
            && parts[4].contains("self.keepInHistory(recording, place.isPassword ? nil : words)"),
          "the history holds words alone, never sound, and nothing said at a password field")
    let store = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "graft-history-\(UUID().uuidString).json")
    let history = DictationHistory(file: store)
    history.add("never kept", keeping: 0)
    check(history.entries.isEmpty && !FileManager.default.fileExists(atPath: store.path),
          "with history off nothing is kept, and no file is made")
    for word in ["one", "two", "three"] { history.add(word, keeping: 2) }
    check(history.entries.map(\.words) == ["three", "two"], "the history keeps the newest, as many as were asked for")
    let mode = (try? FileManager.default.attributesOfItem(atPath: store.path)[.posixPermissions] as? Int) ?? 0
    check(DictationHistory(file: store).entries.map(\.words) == ["three", "two"] && mode == 0o600,
          "it is read back on the next launch, from a file only its owner can read")
    history.remove(history.entries[0].id)
    check(history.entries.map(\.words) == ["two"], "one entry can be taken out")
    history.keep(0)
    check(history.entries.isEmpty && !FileManager.default.fileExists(atPath: store.path),
          "turned off, what was kept is deleted and the file with it")

    let cutOff = history.begin()
    history.keepUnfinished("half a thought", for: cutOff, keeping: 10)
    check(history.entries.isEmpty, "a recording under way is not listed while it runs")
    check(DictationHistory(file: store).entries.map(\.words) == ["half a thought"],
          "but what it heard is found by the next launch, as a crash or a forced quit would leave it")
    check(DictationHistory(file: store).entries.map(\.id) == [cutOff.id], "and found once, not at every launch")
    let reloaded = DictationHistory(file: store)
    let whole = reloaded.begin()
    reloaded.keepUnfinished("the quick", for: whole, keeping: 10)
    reloaded.keepUnfinished("the quick brown fox", for: whole, keeping: 10)
    reloaded.finish(whole, words: "The quick brown fox.", keeping: 10)
    check(DictationHistory(file: store).entries.map(\.words) == ["The quick brown fox.", "half a thought"],
          "a recording that ends is kept once, as the service corrected it, and its guesses are gone")
    let firstKept = reloaded.entries[0].at
    reloaded.add("Said after.", keeping: 10, id: UUID())
    reloaded.finish(whole, words: "The quick brown fox jumps.", keeping: 10, at: firstKept.addingTimeInterval(60))
    check(reloaded.entries.map(\.words) == ["Said after.", "The quick brown fox jumps.", "half a thought"]
            && reloaded.entries[1].at == firstKept,
          "corrected later, a recording's entry is replaced where it stands and keeps its time, never doubled")
    let secret = reloaded.begin()
    reloaded.keepUnfinished("open sesame", for: secret, keeping: 10)
    reloaded.finish(secret, words: nil, keeping: 10)
    check(DictationHistory(file: store).entries.count == 3,
          "and one that may not be kept leaves nothing behind for a launch to find")
    reloaded.remove(whole.id)
    reloaded.finish(whole, words: "A late correction.", keeping: 10)
    check(DictationHistory(file: store).entries.map(\.words) == ["Said after.", "half a thought"],
          "a correction cannot bring back an entry the person removed")
    let delayed = reloaded.begin()
    reloaded.finish(delayed, words: "", keeping: 10)
    reloaded.finish(delayed, words: "First words arrived late.", keeping: 10)
    check(reloaded.entries.first?.id == delayed.id, "a correction can be the first words heard")
    let active = reloaded.begin()
    reloaded.keepUnfinished("still going", for: active, keeping: 10)
    reloaded.keep(0)
    check(DictationHistory(file: store).entries.isEmpty && !FileManager.default.fileExists(atPath: store.path),
          "turned off, a recording under way goes with the rest")
    reloaded.keepUnfinished("more words", for: active, keeping: 10)
    reloaded.finish(active, words: "Finished later.", keeping: 10)
    reloaded.finish(delayed, words: "A correction.", keeping: 10)
    check(DictationHistory(file: store).entries.isEmpty,
          "clearing history also excludes recordings and corrections still in flight")
    reloaded.keepUnfinished("never kept", for: reloaded.begin(), keeping: 0)
    check(DictationHistory(file: store).entries.isEmpty && !FileManager.default.fileExists(atPath: store.path),
          "and with history off nothing of one is written down")
    let blocked = root.appending(path: "blocked-history.json")
    let retry = DictationHistory(file: blocked)
    let interrupted = retry.begin()
    retry.keepUnfinished("still recoverable", for: interrupted, keeping: 10)
    try! fm.createDirectory(at: blocked, withIntermediateDirectories: false)
    retry.finish(interrupted, words: "A correction.", keeping: 10)
    _ = DictationHistory(file: blocked)
    try! fm.removeItem(at: blocked)
    check(DictationHistory(file: blocked).entries.first?.words == "still recoverable",
          "a failed save at finish or at launch leaves the unfinished words for another try")
    check(parts.joined().components(separatedBy: "\n").filter { $0.contains("Diagnostics.note") }
            .allSatisfy { !$0.contains("words") && !$0.contains("text") && !$0.contains("token") },
          "and neither the words nor the login reach the diagnostics log")
    check(parts[4].components(separatedBy: "DictationTyping.askForTrust()").count == 2
            && parts[4].contains("private func switched(on: Bool)"),
          "macOS is asked for Accessibility from the switch alone, where somebody is there to read it")
    check(parts[4].contains("perform(gesture.clicked())") && !parts[4].contains(".scrollWheel"),
          "a scroll is never watched and a click is asked of the gesture, so a mouse moved while somebody speaks ends nothing")
    check(parts[4].components(separatedBy: "putAway(recording, keepingHistory: reason.keepsHistory)").count == 3
            && parts[4].contains("guard self.recording === recording || recording.isPutAway else { return }")
            && parts[4].contains("keepInHistory(recording, recording.transcript.spoken)"),
          "a recording cut short is still written down to its end, so the history keeps the corrections and not the guesses")
    check(parts[4].contains("guard keepingHistory, !recording.metPassword, (settings?.dictationHistory ?? 0) > 0 else {")
            && parts[4].contains("guard let stream = recording.stream, stream.isOpen else {")
            && parts[1].contains("private(set) var isOpen"),
          "with history off it is dropped at once, and sound not yet sent never leaves after the pill has gone")
    check(parts[4].contains("words: recording.metPassword ? nil : words")
            && parts[4].contains("if !recording.metPassword, DictationTyping.keyboardIsGuarded {"),
          "nothing of a recording a password field had the keyboard for is kept, wherever its words went")
    check(parts[4].contains("Shared.dictationHistory.keepUnfinished(words, for: recording.history"),
          "and one under way is written down as it goes")
    check(parts[3].contains("if key.isModifier {\n            return key.isDown(flags:"),
          "a held modifier is read from the flags, since the key table says it is up")
    check(parts[4].components(separatedBy: "DictationMicrophone.askPermission").count == 3
            && parts[4].contains("if NSApp.isActive { DictationMicrophone.askPermission"),
          "the microphone is asked for from the switch or with Graft in front, never from a press of the key")
    check(parts[4].contains("app != NSWorkspace.shared.frontmostApplication?.processIdentifier")
            && parts[3].contains("frontmostApplication?.processIdentifier == app, !keyboardIsGuarded")
            && parts[3].contains("event.postToPid(app)"),
          "words written down after the person moved to another app are not typed into it")
    check(parts[4].contains("pending.typing.cancel()") && parts[4].contains("self.delivering === recording")
            && parts[3].contains("guard !progress.isCancelled,"),
          "a dictation taken back while the key is still down reaches neither the keyboard nor the clipboard")
    check(parts[3].contains("event.flags = []") && !parts[3].contains("NSPasteboard.general.string("),
          "typed words carry no held modifier, and the clipboard is never read")
    check(read("Resources/Info.plist").contains("<key>NSMicrophoneUsageDescription</key>"),
          "the bundle says why it wants the microphone, without which macOS ends the app that asks")
    let app = read("Sources/App/ClaudeGraftApp.swift")
    let page = read("Sources/App/DictationView.swift")
    check(page.contains("DictationControl()") && !app.contains("DictationControl()")
            && app.contains("Shared.dictation.start(settings: Shared.settings)"),
          "dictation's own page carries the switch and the key, and the launch starts listening for it")
    check(page.contains("$settings.dictationCopies")
            && parts[4].contains("if typed, copies { DictationTyping.copy(words) }"),
          "words that were typed go to the clipboard too only where that was asked for")
    let window = read("Sources/App/ContentView.swift")
    check(window.contains(".tag(Self.claudesID)") && window.contains("if listsClaudes { claudeList } else { pageList }"),
          "among the pages every Claude is behind one row, which opens a list of them")
    check(["dictationID", "settingsID", "guideID"].allSatisfy { window.contains("tag: Self.\($0)") }
            && window.contains("SettingsView(asPage: true)"),
          "dictation, the settings and the guide each have a page the sidebar leads to")
}

section("Claude Code tokens, by account")
do {
    func answer(_ id: String, request: String, output: Int, model: String = "claude-opus-5-5",
                at: String = "2026-11-28T10:00:00.000Z", entrypoint: String = "claude-desktop",
                input: Int = 10, written1h: Int = 0, written5m: Int = 0, read: Int = 0,
                speed: String = "standard") -> String {
        let usage: [String: Any] = [
            "input_tokens": input, "output_tokens": output,
            "cache_creation_input_tokens": written1h + written5m, "cache_read_input_tokens": read,
            "cache_creation": ["ephemeral_1h_input_tokens": written1h, "ephemeral_5m_input_tokens": written5m],
            "speed": speed,
        ]
        let line: [String: Any] = [
            "type": "assistant", "timestamp": at, "requestId": request, "entrypoint": entrypoint,
            "uuid": UUID().uuidString,
            "message": ["id": id, "model": model, "role": "assistant",
                        "content": [["type": "text", "text": "Done."]], "usage": usage],
        ]
        return String(data: try! JSONSerialization.data(withJSONObject: line), encoding: .utf8)!
    }
    let precise = ISO8601DateFormatter()
    precise.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let stamps = ["2026-11-28T10:00:00.000Z", "2024-02-29T23:59:59.999Z", "2000-03-01T00:00:00.001Z",
                  "1970-01-01T00:00:00.000Z", "2099-12-31T12:34:56.789Z"]
    check(stamps.allSatisfy { abs(TokenTranscript.date(from: $0)!.timeIntervalSince(precise.date(from: $0)!)) < 0.000_5 },
          "a transcript's timestamp read by hand is the moment the formatter reads")
    check(TokenTranscript.date(from: "2026-11-28T10:00:00Z") == ISO8601DateFormatter().date(from: "2026-11-28T10:00:00Z")
          && TokenTranscript.date(from: "2026-11-28T10:00:00.000+05:30") != nil
          && TokenTranscript.date(from: "yesterday") == nil,
          "a timestamp written any other way is left to the formatter")
    let projects = root.appending(path: "token-projects")
    let project = projects.appending(path: "-Users-someone-work")
    try! fm.createDirectory(at: project.appending(path: "s-main/subagents"), withIntermediateDirectories: true)
    let finishing = answer("msg_c", request: "req_c", output: 77)
    let quoted = #"{"type":"user","timestamp":"2026-11-28T10:00:01.000Z","toolUseResult":{"usage":{"input_tokens":5,"output_tokens":900}}}"#
    let main = [
        answer("msg_a", request: "req_a", output: 6),
        answer("msg_a", request: "req_a", output: 6),
        answer("msg_a", request: "req_a", output: 1220),
        quoted,
        answer("msg_s", request: "req_s", output: 40, model: "<synthetic>"),
        answer("msg_b", request: "req_b", output: 300, written1h: 1000, read: 5000),
    ].joined(separator: "\n") + "\n" + finishing.dropLast(4)
    try! main.write(to: project.appending(path: "s-main.jsonl"), atomically: true, encoding: .utf8)
    try! (answer("msg_d", request: "req_d", output: 50, model: "claude-haiku-5-5") + "\n")
        .write(to: project.appending(path: "s-main/subagents/agent-1.jsonl"), atomically: true, encoding: .utf8)
    // A fork copies its conversation so far, answers and all.
    try! ([answer("msg_b", request: "req_b", output: 300, written1h: 1000, read: 5000),
           answer("msg_e", request: "req_e", output: 10, entrypoint: "cli")].joined(separator: "\n") + "\n")
        .write(to: project.appending(path: "s-fork.jsonl"), atomically: true, encoding: .utf8)

    let cache = root.appending(path: "token-cache/token-usage.json")
    let ledger = TokenLedger(projects: projects, cacheFile: cache)
    ledger.refresh()
    func byKey(_ answers: [TokenAnswer]) -> [String: TokenAnswer] {
        var found: [String: TokenAnswer] = [:]
        for (id, request) in [("msg_a", "req_a"), ("msg_b", "req_b"), ("msg_c", "req_c"),
                              ("msg_d", "req_d"), ("msg_e", "req_e"), ("msg_s", "req_s")] {
            found[id] = answers.first { $0.entry.key == TokenTranscript.hash("\(id):\(request)") }
        }
        return found
    }
    var found = byKey(ledger.answers())
    check(found["msg_a"]?.entry.counts.output == 1220,
          "an answer written once per content block counts once, at the output its last copy reports")
    check(ledger.answers().count == 4, "a fork's copy of an answer is not counted a second time")
    check(found["msg_s"] == nil, "Claude Code's stand-in for an answer that never came is not counted")
    check(!ledger.answers().contains { $0.entry.counts.output == 900 },
          "a tool's result that quotes a usage figure is not taken for an answer")
    check(found["msg_c"] == nil, "a line still being written is left for the next reading")
    check(found["msg_d"]?.session == "s-main", "a subagent's tokens belong to the session that started it")
    check(found["msg_b"]?.entry.counts.cacheWrite1h == 1000 && found["msg_b"]?.entry.counts.cacheRead == 5000,
          "cache writes and reads are kept apart, an hour's writes from five minutes'")
    check(found["msg_e"]?.entrypoint == "cli" && found["msg_b"]?.entrypoint == "claude-desktop",
          "each answer says what wrote it, a fork's copies included")
    check(found["msg_b"]?.session == "s-main", "a fork's copy of an answer stays with the transcript it was written in")

    try! (main + String(finishing.suffix(4)) + "\n")
        .write(to: project.appending(path: "s-main.jsonl"), atomically: true, encoding: .utf8)
    ledger.refresh()
    found = byKey(ledger.answers())
    check(found["msg_c"]?.entry.counts.output == 77 && found["msg_a"]?.entry.counts.output == 1220,
          "once the line is finished it is read, and what was read before is not read twice")

    let again = TokenLedger(projects: projects, cacheFile: cache)
    check(again.refresh() == false, "a second launch reads nothing that has not changed since")
    func sorted(_ answers: [TokenAnswer]) -> [TokenAnswer] { answers.sorted { $0.entry.key < $1.entry.key } }
    let reread = sorted(again.answers()), first = sorted(ledger.answers())
    check(reread.map(\.session) == first.map(\.session) && reread.map(\.entry.counts) == first.map(\.entry.counts)
            && reread.map(\.entry.model) == first.map(\.entry.model)
            && zip(reread, first).allSatisfy { abs($0.entry.at.timeIntervalSince($1.entry.at)) < 0.002 },
          "and what it kept reads back as the same answers")
    try! fm.removeItem(at: project.appending(path: "s-fork.jsonl"))
    again.refresh()
    check(byKey(again.answers())["msg_e"] == nil && byKey(again.answers())["msg_b"] != nil,
          "a deleted transcript takes its answers with it, and leaves the ones another holds")

    let rewritten = project.appending(path: "rewritten.jsonl")
    let earlier = answer("msg_old", request: "request", output: 14) + "\n"
    let later = earlier.replacingOccurrences(of: "msg_old", with: "msg_new")
    try! earlier.write(to: rewritten, atomically: false, encoding: .utf8)
    again.refresh()
    try! later.write(to: rewritten, atomically: false, encoding: .utf8)
    try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: rewritten.path)
    again.refresh()
    let rewrittenKeys = again.answers().filter { $0.session == "rewritten" }.map(\.entry.key)
    check(rewrittenKeys == [TokenTranscript.hash("msg_new:request")],
          "a transcript rewritten at the same size replaces the answers from the previous reading")

    check(TokenPricing.canonical("claude-haiku-4-5-20251001") == "haiku-4-5"
            && TokenPricing.canonical("us.anthropic.claude-sonnet-4-5-20250929-v1:0") == "sonnet-4-5"
            && TokenPricing.canonical("claude-3-5-haiku-20241022") == "haiku-3-5"
            && TokenPricing.canonical("claude-sonnet-4-6[1m]") == "sonnet-4-6"
            && TokenPricing.canonical("glm-5.3") == nil,
          "a model is priced by family and version, whatever dates, regions or providers its name carries")
    check(TokenPricing.displayName("claude-opus-5-5") == "Opus 5.5" && TokenPricing.displayName("kimi-k3") == "kimi-k3",
          "a model is shown by its family and version, and another provider's by its own name")
    func entry(_ model: String, _ counts: TokenCounts, fast: Bool = false) -> TokenEntry {
        TokenEntry(key: 0, at: Date(), model: model, counts: counts, fast: fast)
    }
    let million = 1_000_000
    func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.000_1 } ?? false }
    check(near(TokenPricing.cost(of: entry("claude-opus-5-5", TokenCounts(input: million, output: million))), 24),
          "a million tokens in and out of Opus 5.5 cost what the API charges for them")
    check(near(TokenPricing.cost(of: entry("claude-opus-5-6", TokenCounts(input: million, output: million, cacheRead: million))), 24.2)
            && near(TokenPricing.cost(of: entry("claude-opus-5-6", TokenCounts(output: million), fast: true)), 40)
            && near(TokenPricing.cost(of: entry("claude-sonnet-5-6", TokenCounts(input: million, output: million, cacheRead: million))), 12.1),
          "Opus 5.6 and Sonnet 5.6 cost what 5.5 did, fast mode included")
    check(near(TokenPricing.cost(of: entry("claude-opus-5-5", TokenCounts(cacheWrite5m: million))), 5)
            && near(TokenPricing.cost(of: entry("claude-opus-5-5", TokenCounts(cacheWrite1h: million))), 8)
            && near(TokenPricing.cost(of: entry("claude-opus-5-5", TokenCounts(cacheRead: million))), 0.2),
          "five-minute writes cost a quarter more than input, hour-long ones double, and reads their own rate")
    check(near(TokenPricing.cost(of: entry("claude-opus-5-5", TokenCounts(output: million), fast: true)), 40),
          "fast mode costs twice as much")
    check(near(TokenPricing.cost(of: entry("claude-haiku-5-5", TokenCounts(input: 200_000))), 0.1),
          "Haiku 5.5 costs more once its prompt passes 100K tokens")
    check(TokenPricing.cost(of: entry("glm-5.3", TokenCounts(input: million))) == nil,
          "another provider's model is not given a price")

    let record = makeProfile("Claude-Tokens", account: "TOKACCT", org: "TOKORG")
        .appending(path: "claude-code-sessions/TOKACCT/TOKORG/local_tokens.json")
    try! JSONSerialization.data(withJSONObject: ["cliSessionId": "s-recorded", "priorCliSessionIds": ["s-earlier"]])
        .write(to: record)
    let personal = Allowance(account: "TokAcct", organization: "TokOrg")
    let single = Set(Allowance.names(["desktop": personal]).values)
    let records = TokenAttribution.readRecords(among: single)
    check(records["s-recorded"] == "tokacct" && records["s-earlier"] == "tokacct"
            && TokenAttribution.name(account: "TOKACCT", organization: "TokOrg", among: single) == "tokacct",
          "the sidebar record, its earlier sessions and a terminal share one account despite different casing")
    let team = Allowance(account: "tokacct", organization: "Team")
    let organizations = Set(Allowance.names(["desktop": personal, "terminal": team]).values)
    let scoped = TokenAttribution.readRecords(among: organizations)
    check(scoped["s-recorded"] == "tokacct/tokorg" && scoped["s-earlier"] == "tokacct/tokorg"
            && TokenAttribution.name(account: "TOKACCT", organization: "TEAM", among: organizations) == "tokacct/team",
          "a login in two organizations puts recorded and terminal answers under the same allowances as the relay")
    let attribution = TokenAttribution(holders: ["s-shared": "LENDER"],
                                       records: ["s-shared": "TOKACCT", "s-recorded": "TOKACCT", "s-3p": "TOKACCT"],
                                       login: "LOGIN")
    check(attribution.account(of: "s-shared", entrypoint: "claude-desktop") == .account("LENDER"),
          "a conversation shared usage answered goes under the account that answered it")
    check(attribution.account(of: "s-recorded", entrypoint: "claude-desktop") == .account("TOKACCT"),
          "otherwise under its Claude's account")
    check(attribution.account(of: "s-terminal", entrypoint: "cli") == .account("LOGIN"),
          "Claude Code in a terminal goes under the account it is signed in to")
    check(attribution.account(of: "s-lost", entrypoint: "claude-desktop") == .unknown,
          "a Claude's session nothing places is not guessed at")
    check(attribution.account(of: "s-3p", entrypoint: "claude-desktop-3p") == .otherProvider,
          "a Claude set up for another provider is nobody's account")

    let now = Date()
    let day = 86_400.0
    func dated(_ ago: Double, _ model: String, _ output: Int) -> TokenEntry {
        TokenEntry(key: TokenTranscript.hash("\(ago)\(model)"), at: now.addingTimeInterval(-ago * day),
                   model: model, counts: TokenCounts(output: output))
    }
    let answers = [
        TokenAnswer(session: "s-shared", entrypoint: "claude-desktop", entry: dated(0, "claude-opus-5-5", million)),
        TokenAnswer(session: "s-recorded", entrypoint: "claude-desktop", entry: dated(1, "claude-sonnet-5-5", million)),
        TokenAnswer(session: "s-recorded", entrypoint: "claude-desktop", entry: dated(20, "claude-opus-5-5", million)),
        TokenAnswer(session: "s-3p", entrypoint: "claude-desktop-3p", entry: dated(1, "glm-5.3", 500)),
    ]
    let week = TokenReport.make(answers, since: now.addingTimeInterval(-7 * day), attribution: attribution)
    check(week.total.answers == 3 && near(week.total.cost, 30) && week.total.unpriced == 500,
          "a period counts only its own answers, and what has no price is counted but not priced")
    check(week.accounts.map(\.account) == [.account("LENDER"), .account("TOKACCT"), .otherProvider],
          "accounts are listed by what they would have cost")
    check(week.models.first?.model == "Opus 5.5" && week.sessions == 3,
          "models are listed by name, and sessions counted once each")
    check(Set(week.days.map(\.day)).count == 2, "each day stands on its own")
    let ever = TokenReport.make(answers, since: nil, attribution: attribution)
    check(ever.total.answers == 4 && near(ever.accounts.first { $0.account == .account("TOKACCT") }?.totals.cost, 30),
          "all time counts everything")

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let view = (try? String(contentsOf: repo.appending(path: "Sources/App/TokenUsageView.swift"), encoding: .utf8)) ?? ""
    let content = (try? String(contentsOf: repo.appending(path: "Sources/App/ContentView.swift"), encoding: .utf8)) ?? ""
    check(view.contains("queue.async") && !view.contains("Timer") && !view.contains("onReceive")
            && view.components(separatedBy: "center.refresh(pool: pool)").count == 3,
          "transcripts are read off the main thread, when the page is shown or refreshed and never on a timer")
    check(content.contains("tag: Self.analyticsID") && content.contains("TokenUsageView(center:"),
          "the sidebar leads to the analytics")
}

print("\n\(checks - failures)/\(checks) checks passed")
if failures > 0 {
    print("\(failures) FAILED")
    exit(1)
}
