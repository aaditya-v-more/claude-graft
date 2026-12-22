import AppKit
import Combine
import Foundation

/// One extra Claude Desktop shortcut: a name, a profile folder of its own, and
/// where its Claude Code chats come from.
struct Shortcut: Codable, Identifiable, Hashable {
    enum IconPreset: String, Codable, CaseIterable, Identifiable {
        case original
        case blue
        case violet
        case green
        case red
        case pink
        case teal
        case graphite
        case work
        case personal
        case code
        case research

        var id: Self { self }

        /// The order colours are handed out in. Claude's own icon is the main
        /// profile's, so it is never handed out; plain colours go before the
        /// badged ones, which repeat a colour and differ only by the badge.
        static let handedOut: [IconPreset] = [.blue, .violet, .green, .red, .pink, .teal, .graphite,
                                              .work, .personal, .code, .research]

        /// The first colour nothing has yet. One Claude that looked like
        /// another in the Dock and the menu bar was what made two of them
        /// indistinguishable, so a colour is shared only when a person picks
        /// it, or once every one is in use and the least used comes round.
        static func next(besides taken: [IconPreset]) -> IconPreset {
            let used = Set(taken)
            if let free = handedOut.first(where: { !used.contains($0) }) { return free }
            let count = { (preset: IconPreset) in taken.filter { $0 == preset }.count }
            return handedOut.min { count($0) < count($1) } ?? .blue
        }

        var title: String {
            switch self {
            case .original: return L10n.text("Original")
            case .blue: return L10n.text("Blue")
            case .violet: return L10n.text("Violet")
            case .green: return L10n.text("Green")
            case .red: return L10n.text("Red")
            case .pink: return L10n.text("Pink")
            case .teal: return L10n.text("Teal")
            case .graphite: return L10n.text("Graphite")
            case .work: return L10n.text("Work")
            case .personal: return L10n.text("Personal")
            case .code: return L10n.text("Code")
            case .research: return L10n.text("Research")
            }
        }

        private var style: (hueAngle: Double?, saturation: Double, accent: NSColor) {
            switch self {
            case .original:
                return (nil, 1, NSColor(srgbRed: 0.85, green: 0.36, blue: 0.24, alpha: 1))
            case .red: return (-0.45, 1, .systemRed)
            case .pink, .research: return (-0.95, 1, .systemPink)
            case .blue, .work: return (-2.8, 1, .systemBlue)
            case .violet, .personal: return (-1.75, 1, .systemPurple)
            case .teal: return (2.8, 1, .systemTeal)
            case .green, .code: return (2.25, 1, .systemGreen)
            case .graphite: return (nil, 0, .systemGray)
            }
        }

        var hueAngle: Double? { style.hueAngle }
        var saturation: Double { style.saturation }
        var accentColor: NSColor { style.accent }

        var badgeSymbol: String? {
            switch self {
            case .work: return "briefcase.fill"
            case .personal: return "person.fill"
            case .code: return "terminal.fill"
            case .research: return "magnifyingglass"
            case .original, .blue, .violet, .green, .red, .pink, .teal, .graphite:
                return nil
            }
        }
    }

    enum Source: Codable, Hashable {
        case own
        case main
        case shortcut(UUID)
    }

    var id = UUID()
    var name: String
    var folder: String
    var profileBase: ProfileBase?
    var source: Source = .main
    var iconPreset: IconPreset = .original
    /// Name the bundle was last installed under, so a rename can clean up.
    var installedName: String?
    /// The account this shortcut has been told to stop asking about when it
    /// is opened. It silences the question, not the offer: the window goes on
    /// showing what another profile is holding, so somebody who said not now
    /// can still bring the chats over later. Optional because it is decoded
    /// from lists written before it existed, and keyed by account because
    /// signing the profile into a different one is a new question.
    var stopAskingChatsFor: String?
    init(name: String, folder: String? = nil, source: Source = .main,
         iconPreset: IconPreset = .original) {
        self.name = name
        self.folder = folder ?? Shortcut.folderName(for: name)
        self.source = source
        self.iconPreset = iconPreset
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, folder, profileBase, source, iconPreset, installedName
        case stopAskingChatsFor
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        folder = try values.decode(String.self, forKey: .folder)
        profileBase = try values.decodeIfPresent(ProfileBase.self, forKey: .profileBase)
        if let base = profileBase, base.owner != id || Graft.validateFolder(folder) != nil
            || !base.path.hasPrefix("/") || base.path.contains("\0") {
            throw DecodingError.dataCorruptedError(forKey: .profileBase, in: values,
                                                    debugDescription: "Invalid custom profile location")
        }
        source = try values.decodeIfPresent(Source.self, forKey: .source) ?? .main
        iconPreset = try values.decodeIfPresent(IconPreset.self, forKey: .iconPreset) ?? .original
        installedName = try values.decodeIfPresent(String.self, forKey: .installedName)
        stopAskingChatsFor = try values.decodeIfPresent(String.self, forKey: .stopAskingChatsFor)
    }

    /// "Work Account" -> "Claude-Work-Account", "Claude 2" -> "Claude-2".
    static func folderName(for name: String) -> String {
        var words = name
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if words.first?.lowercased() == "claude" { words.removeFirst() }
        let cleaned = words.joined(separator: "-")
        return "Claude-" + (cleaned.isEmpty ? "Profile" : cleaned)
    }

    var profileDir: URL { (profileBase?.url ?? Graft.applicationSupport).appending(path: folder) }

    /// An unplugged or replaced custom folder is not an empty profile.
    var availableProfile: URL? {
        if let base = profileBase, base.owner != id || !base.owns(profileDir) { return nil }
        return profileDir
    }
}

extension Graft {
    static func writePrivateJSON<Value: Encodable>(_ value: Value, to file: URL, sortedKeys: Bool = false) -> Bool {
        let encoder = JSONEncoder()
        if sortedKeys { encoder.outputFormatting = .sortedKeys }
        guard let data = try? encoder.encode(value) else { return false }
        return writePrivateData(data, to: file)
    }

    static func writePrivateData(_ data: Data, to file: URL) -> Bool {
        let folder = file.deletingLastPathComponent()
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                     attributes: [.posixPermissions: 0o700])
        // Both the temporary file and its replacement can contain private text or a sealed login.
        let staged = folder.appending(path: ".\(file.lastPathComponent)-\(UUID().uuidString).tmp")
        defer { try? manager.removeItem(at: staged) }
        guard manager.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { return false }
        return rename(staged.path, file.path) == 0
    }

    static func unreadableList(_ file: URL) -> String {
        L10n.format("Graft could not read %@. Restore the file and reopen Graft to edit this list.", file.lastPathComponent)
    }
}

final class ShortcutStore: ObservableObject {
    @Published private(set) var savedShortcuts: [Shortcut] = []
    private(set) var loadProblem: String?
    let saveFailed = PassthroughSubject<String, Never>()

    var shortcuts: [Shortcut] {
        get { savedShortcuts }
        set {
            let problem = withListLock {
                guard write(newValue) else { return saveProblem }
                savedShortcuts = newValue
                return nil
            }
            if let problem { saveFailed.send(problem) }
        }
    }

    private let file: URL = Graft.shortcutsFile
    private let removeProfile: (URL) throws -> Void

    init(removeProfile: @escaping (URL) throws -> Void = Graft.fm.removeItem(at:)) {
        self.removeProfile = removeProfile
        guard let decoded = Graft.readState(at: file, empty: [Shortcut]()),
              Set(decoded.map(\.id)).count == decoded.count else {
            loadProblem = Graft.unreadableList(file)
            return
        }
        savedShortcuts = decoded
    }

    private var saveProblem: String {
        L10n.format("Graft could not save %@. Check the folder and try again.", file.lastPathComponent)
    }

    // Edits need to exclude a deletion, but typing a name need not wait for a chat sweep.
    private func withListLock(_ edit: () -> String?) -> String? {
        if let loadProblem { return loadProblem }
        let folder = file.deletingLastPathComponent()
        try? Graft.fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(folder.appending(path: "shortcuts.lock").path,
                             O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return saveProblem }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return Graft.StateLockError.unavailable.localizedDescription }
        defer { flock(fd, LOCK_UN) }
        guard !Graft.isSymlink(file), let current = Graft.readState(at: file, empty: [Shortcut]())
        else { return Graft.unreadableList(file) }
        guard current == savedShortcuts else {
            return L10n.text("The shortcut list changed. Reopen Graft before editing it.")
        }
        return edit()
    }

    private func write(_ list: [Shortcut]) -> Bool {
        // Launchers read this during edits. Keep the replacement atomic and a discarded edit byte-for-byte identical.
        !Graft.isSymlink(file) && Graft.writePrivateJSON(list, to: file, sortedKeys: true)
    }

    /// Shortcuts already asked about the chats another profile holds for
    /// them, while this run of the app has been up. Deliberately not saved:
    /// answering for good is a button of its own, and this only stops a second
    /// press of Open asking a second time.
    var askedAboutChats: Set<UUID> = []

    func shortcut(_ id: UUID) -> Shortcut? { shortcuts.first { $0.id == id } }

    func recordInstallation(_ target: Shortcut, among original: [Shortcut], publish: () throws -> Void) throws {
        let problem = withListLock {
            guard let index = shortcuts.firstIndex(where: { $0.id == target.id }),
                  installationStillCurrent(target, current: shortcuts[index], original: original) else {
                return L10n.text("The shortcut list changed. Reopen Graft before editing it.")
            }
            var next = shortcuts
            next[index].name = target.name
            next[index].folder = target.folder
            next[index].profileBase = target.profileBase
            next[index].installedName = target.name
            do { try publish() } catch { return error.localizedDescription }
            guard write(next) else { return saveProblem }
            savedShortcuts = next
            return nil
        }
        if let problem { throw Installer.InstallError.writeFailed(problem) }
    }

    // Signing can outlast a chat prompt or a change to a different shortcut.
    private func installationStillCurrent(_ target: Shortcut, current: Shortcut, original: [Shortcut]) -> Bool {
        guard var before = original.first(where: { $0.id == target.id }) else { return false }
        before.stopAskingChatsFor = current.stopAskingChatsFor
        guard before == current else { return false }
        if case let .shortcut(id) = target.source,
           original.first(where: { $0.id == id })?.profileDir != shortcut(id)?.profileDir { return false }
        let previous = Dictionary(original.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for other in shortcuts where other.id != target.id {
            let old = previous[other.id]
            if old?.profileDir != other.profileDir,
               Graft.isNamed(other.folder, target.folder) || Graft.isNamed(other.folder, current.folder)
                || Graft.samePath(other.profileDir, target.profileDir) || Graft.samePath(other.profileDir, current.profileDir) {
                return false
            }
            if old?.name != other.name, Graft.isNamed(other.name, target.name) { return false }
            if let name = other.installedName, old?.installedName != name,
               Graft.isNamed(name, target.name) || current.installedName.map({ Graft.isNamed(name, $0) }) == true {
                return false
            }
        }
        return true
    }

    /// What to call a profile on screen. Claude's own has no shortcut standing
    /// for it, and a folder name is not what anybody calls either of them.
    func name(ofProfile profile: URL) -> String {
        if Graft.samePath(profile, Graft.mainProfile) { return "Claude" }
        return shortcuts.first { Graft.samePath($0.profileDir, profile) }?.name
            ?? profile.lastPathComponent
    }

    /// Removes the shortcut and the app it installed. The profile folder — a
    /// login and a chat history — only goes when explicitly asked for, and
    /// never while another shortcut still points at it.
    /// Returns a message when the profile could not be removed.
    @discardableResult
    func delete(_ id: UUID, deletingProfile: Bool = false) -> String? {
        do {
            return try Graft.withDeletionLocks(includingProfile: deletingProfile) {
                withListLock { deleteUnderLocks(id, deletingProfile: deletingProfile) }
            }
        } catch { return error.localizedDescription }
    }

    private func deleteUnderLocks(_ id: UUID, deletingProfile: Bool) -> String? {
        guard let shortcut = shortcut(id) else { return nil }
        guard Graft.readableMirrorState() != nil else { return Graft.StateLockError.unreadableMirrors.localizedDescription }

        // As the disk compares them, which ignores case: `Claude-Work` and
        // `claude-work` are one profile, and deleting either one's would take
        // the other's.
        let sharedWithAnother = shortcuts.contains {
            $0.id != id && (Graft.isNamed($0.folder, shortcut.folder)
                            || Graft.samePath($0.profileDir, shortcut.profileDir))
        }

        let invalidFolder = Graft.validateFolder(shortcut.folder)
        let removingFolder = deletingProfile && !sharedWithAnother
        if removingFolder && shortcut.profileBase != nil {
            return Graft.ProfileError.outsideApplicationSupport.localizedDescription
        }
        if removingFolder, let invalidFolder { return invalidFolder }
        let retiringMirrors = !sharedWithAnother && invalidFolder == nil
        var next = shortcuts.filter { $0.id != id }
        for index in next.indices where next[index].source == .shortcut(id) {
            next[index].source = .own
        }
        // A failed list write must stop before deletion. A refused deletion needs the exact old list back.
        let backup = file.deletingLastPathComponent().appending(path: ".shortcuts-\(UUID().uuidString).bak")
        if retiringMirrors {
            do { try Graft.fm.copyItem(at: file, to: backup) }
            catch { return saveProblem }
        }
        guard write(next) else {
            if retiringMirrors { try? Graft.fm.removeItem(at: backup) }
            return saveProblem
        }
        if retiringMirrors {
            do {
                if removingFolder {
                    try Graft.deleteProfileUnderLocks(shortcut.profileDir, removing: removeProfile)
                } else {
                    // The person kept the copies, not permission to keep syncing them.
                    try Graft.forgetMirrors(of: shortcut.profileDir)
                }
            } catch {
                guard !Graft.isSymlink(file), Graft.exists(file),
                      Graft.readState(at: file, empty: [Shortcut]()) == next else {
                    loadProblem = L10n.format("The shortcut list changed during removal. Review the current list and its backup at %@ before reopening Graft.", backup.path)
                    return loadProblem
                }
                if rename(backup.path, file.path) != 0 {
                    loadProblem = L10n.format("Restore %@ as shortcuts.json and reopen Graft before changing profiles.", backup.path)
                    return loadProblem
                }
                if case Graft.StateLockError.restoreMirrors = error { loadProblem = error.localizedDescription }
                return error.localizedDescription
            }
            try? Graft.fm.removeItem(at: backup)
        }

        Installer.uninstall(shortcut, among: shortcuts)
        savedShortcuts = next
        return deletingProfile && sharedWithAnother
            ? L10n.text("The profile folder was kept: another shortcut still uses it.") : nil
    }

    /// Why a delete must not start at all. Deleting the profile of a Claude
    /// that is open used to remove the shortcut and then refuse the folder,
    /// leaving a login and a history that nothing in Graft could reach again.
    func deletionRefusal(of shortcut: Shortcut, deletingProfile: Bool, isOpen: Bool) -> String? {
        let sharedWithAnother = shortcuts.contains {
            $0.id != shortcut.id && (Graft.isNamed($0.folder, shortcut.folder)
                                     || Graft.samePath($0.profileDir, shortcut.profileDir))
        }
        guard deletingProfile, isOpen, !sharedWithAnother else { return nil }
        return L10n.format("“%@” is still open, so nothing was deleted. Quit it, then delete it again.",
                           shortcut.name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Never created, and holding no data: safe to drop without asking. A
    /// folder another shortcut has holds that one's data, not this one's. The
    /// bundle is looked for last, since finding none means reading every app
    /// in Applications.
    func isDraft(_ shortcut: Shortcut) -> Bool {
        shortcut.installedName == nil
            && (!FileManager.default.fileExists(atPath: shortcut.profileDir.path)
                || shortcuts.contains { $0.id != shortcut.id && Graft.isNamed($0.folder, shortcut.folder) })
            && Installer.installedBundle(for: shortcut, among: shortcuts) == nil
    }

    /// Where a shortcut actually reads its chats from, following one hop.
    func sourceDir(for shortcut: Shortcut) -> URL? {
        switch shortcut.source {
        case .own: return nil
        case .main: return Graft.mainProfile
        case .shortcut(let id): return self.shortcut(id)?.profileDir
        }
    }

    /// The profile whose chat store a shortcut ends up reading, following the
    /// chain of sources to its end.
    func chatRoot(for shortcut: Shortcut) -> URL {
        var seen: Set<UUID> = []
        var current = shortcut
        while true {
            switch current.source {
            case .own:
                return current.profileDir
            case .main:
                return Graft.mainProfile
            case .shortcut(let id):
                guard seen.insert(current.id).inserted, let next = self.shortcut(id) else {
                    return current.profileDir
                }
                current = next
            }
        }
    }

    /// Everything else reading the same chat store, as name-and-profile pairs.
    /// Whether any of them is open is a separate, slower question best asked
    /// off the main thread.
    ///
    /// Nil asks on behalf of Claude's own profile, which has no shortcut to
    /// stand for it and was therefore the one profile that could never find out
    /// who else was on its chats — the case the question gets asked about most,
    /// since every shortcut grafted from main reads exactly those files.
    func chatStoreNeighbours(of shortcut: Shortcut?) -> [(name: String, profile: URL)] {
        let root = shortcut.map(chatRoot(for:)) ?? Graft.mainProfile
        var found: [(name: String, profile: URL)] = []
        if shortcut != nil, Graft.samePath(root, Graft.mainProfile) {
            found.append((name: "Claude", profile: Graft.mainProfile))
        }
        for other in shortcuts where other.id != shortcut?.id {
            guard Graft.samePath(chatRoot(for: other), root) else { continue }
            found.append((name: other.name, profile: other.profileDir))
        }
        return found
    }

    func label(for source: Shortcut.Source) -> String {
        switch source {
        case .own: return L10n.text("Its own chats")
        case .main: return L10n.text("Main Claude")
        case .shortcut(let id): return shortcut(id)?.name ?? L10n.text("Removed shortcut")
        }
    }

    /// Sources that will not form a loop back to `shortcut`.
    func availableSources(for shortcut: Shortcut) -> [Shortcut.Source] {
        var options: [Shortcut.Source] = [.own, .main]
        for other in shortcuts where other.id != shortcut.id {
            if !leadsBack(from: other.id, to: shortcut.id) {
                options.append(.shortcut(other.id))
            }
        }
        return options
    }

    private func leadsBack(from start: UUID, to target: UUID, depth: Int = 0) -> Bool {
        guard depth < shortcuts.count + 1, let node = shortcut(start) else { return false }
        if case .shortcut(let next) = node.source {
            return next == target || leadsBack(from: next, to: target, depth: depth + 1)
        }
        return false
    }

    /// Numbering starts at two, since the stock app is the first one.
    ///
    /// The folder decides it as much as the name. A shortcut keeps its folder
    /// when it is renamed, so "Claude 2" renamed left Claude-2 behind a name
    /// nobody held: the next new shortcut was offered that name, took that
    /// folder, and opened already signed in to the renamed one's account, and
    /// deleting it and adding another only offered the same name again. A
    /// folder still on disk from a shortcut that is gone is passed over too,
    /// since it holds whoever was signed in there last.
    ///
    /// Nor a name another shortcut was created as: its app is still called
    /// that after a rename, and Create would be refused it.
    func uniqueName(base: String = "Claude") -> String {
        func taken(_ name: String) -> Bool {
            shortcuts.contains { $0.name == name || $0.installedName.map { Graft.isNamed($0, name) } == true }
                || !folderIsFree(Shortcut.folderName(for: name))
        }
        var n = 2
        var candidate = "\(base) \(n)"
        while taken(candidate) {
            n += 1
            candidate = "\(base) \(n)"
        }
        return candidate
    }

    /// Whether a folder can go to a new shortcut without signing it in to
    /// somebody: no other shortcut has it, and no profile is on disk there.
    func folderIsFree(_ folder: String, for id: UUID? = nil) -> Bool {
        !shortcuts.contains { $0.id != id && Graft.isNamed($0.folder, folder) }
            && !Graft.exists(Graft.applicationSupport.appending(path: folder))
    }

    /// The folder a name gives a shortcut not yet created: `Shortcut.folderName`,
    /// or, when that one is not free, the first free one numbered after it.
    ///
    /// An empty name gives Claude-Profile, and a Mac that already has one has
    /// somebody signed in there. Backspacing "Claude 2" passes through an empty
    /// name, so taking that folder by name put a new shortcut on the other
    /// account: its figures, its Start Session, its app. Typing a folder by
    /// hand still adopts it.
    func suggestedFolder(for name: String, of id: UUID) -> String {
        let base = Shortcut.folderName(for: name)
        guard !folderIsFree(base, for: id) else { return base }
        var n = 2
        while !folderIsFree("\(base)-\(n)", for: id) { n += 1 }
        return "\(base)-\(n)"
    }
}
