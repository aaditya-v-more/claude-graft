import AppKit
import Foundation

/// Uses the localization chosen by macOS for this app. English source text is
/// also the fallback, so an unsupported system language stays readable.
enum L10n {
    static func text(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: Locale.current, arguments: arguments)
    }
}

/// Describes one grafted Claude Desktop profile: where its data lives, and
/// which other profile — if any — it borrows its Claude Code chats from.
struct GraftConfig: Codable, Equatable {
    /// Absolute path of the `--user-data-dir` this shortcut launches with.
    var profileDir: String
    /// Absolute path of the profile to inherit from. `nil` keeps chats separate.
    ///
    /// A profile borrowing another's chats always gets its own copy of them.
    /// Bundles written by earlier versions carry a `mirrorChats` key saying
    /// whether they wanted one; decoding ignores what it does not know, so an
    /// old bundle migrates the next time its launcher runs and no bundle has
    /// to be rewritten for it to happen.
    var sourceDir: String?

    // A shortcut launched from the Dock reads its own copy, which can predate the editor's checks.
    var validForShortcut: Bool { validForInstallation(pending: nil) }

    func validForInstallation(pending: ProfileBase?) -> Bool {
        func profile(_ path: String, canBeMain: Bool) -> URL? {
            guard path.hasPrefix("/"), !path.contains("\0"),
                  !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
            let url = URL(fileURLWithPath: path)
            let standard = Graft.isStandardProfile(url)
            guard standard || (canBeMain ? nil : pending)?.owns(url) == true || Graft.customBase(for: url) != nil,
                  !Graft.isSymlink(url),
                  Graft.validateFolder(url.lastPathComponent) == nil
                    || (standard && canBeMain && Graft.isNamed(url.lastPathComponent, "Claude"))
            else { return nil }
            return url
        }
        guard let own = profile(profileDir, canBeMain: false) else { return false }
        guard let sourceDir, !sourceDir.isEmpty else { return true }
        guard let source = profile(sourceDir, canBeMain: true) else { return false }
        return !Graft.samePath(own, source)
    }

    // The shortcut can be edited or removed while its launcher waits for another pass.
    func isCurrent(at file: URL) -> Bool {
        guard validForShortcut, let data = try? Data(contentsOf: file) else { return false }
        return (try? JSONDecoder().decode(Self.self, from: data)) == self
    }
}

enum Graft {
    static let fm = FileManager.default

    /// Redirected by the test suite so nothing it does can reach real profiles.
    static var applicationSupportOverride: URL?

    static var applicationSupport: URL {
        applicationSupportOverride
            ?? fm.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
    }

    /// The profile the stock Claude.app uses when launched normally.
    static var mainProfile: URL { applicationSupport.appending(path: "Claude") }

    /// Claude Desktop, wherever it was installed. /Applications is the normal
    /// place; a per-user install is the only other one worth looking in.
    static var claudeApp: URL {
        let user = fm.homeDirectoryForCurrentUser.appending(path: "Applications/Claude.app")
        let system = URL(fileURLWithPath: "/Applications/Claude.app")
        if !fm.fileExists(atPath: system.path), fm.fileExists(atPath: user.path) { return user }
        return system
    }

    /// The base is chosen separately. A folder name can never redirect a graft or a delete.
    static func validateFolder(_ folder: String) -> String? {
        let trimmed = folder.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return L10n.text("The profile folder needs a name.") }
        if trimmed.contains("/") || trimmed.contains(":") {
            return L10n.text("The profile folder must be a single folder name, not a path.")
        }
        if trimmed.hasPrefix(".") || folder.rangeOfCharacter(from: .controlCharacters) != nil {
            return L10n.format("“%@” is not a usable folder name.", trimmed)
        }
        // Ignoring case, because the disk does: `claude` is the same folder as
        // `Claude` on a Mac's usual volume, and a shortcut on it was the main
        // Claude under another name, while one on `claudegraft` put a profile
        // inside Graft's own folder, which deleting that profile then removed.
        if isNamed(trimmed, "Claude") {
            return L10n.text("That is Claude's own profile folder. Pick another name.")
        }
        if isNamed(trimmed, graftFolderName) {
            return L10n.text("That folder belongs to Claude Graft itself. Pick another name.")
        }
        return nil
    }

    static let graftFolderName = "ClaudeGraft"

    /// Where Graft keeps its own state, beside the profiles.
    static var graftFolder: URL { applicationSupport.appending(path: graftFolderName) }

    /// Two folder names the disk would take for one.
    static func isNamed(_ folder: String, _ name: String) -> Bool {
        folder.caseInsensitiveCompare(name) == .orderedSame
    }

    /// Files a second profile can share wholesale. Everything absent from this
    /// list is either credential material, per-organization cache, or a store
    /// two running instances cannot both hold open. See README.
    static let sharedItems = [
        "Claude Extensions",
        "Claude Extensions Settings",
        "extensions-installations.json",
        "window-state.json",
        "git-worktrees.json",
        "claude-ssh-remote",
        "ssh_configs.json",
    ]

    /// Chat history lives in these two, keyed by <accountUuid>/<orgUuid> —
    /// except where a store spells those two shorter, which `counterpartDirectory`
    /// is the rule for.
    static let chatStores = ["claude-code-sessions", "local-agent-mode-sessions"]

    /// Sits beside the account directories in a chat store without being one.
    /// It is keyed by organization, so a walk that took it for an account
    /// reported its organization folders as chat stores of their own.
    static let nonAccountStoreItems: Set<String> = ["skills-plugin"]

    /// Keys copied out of config.json. The rest of that file is this profile's
    /// own credentials, so it is never linked.
    static let appearanceKeys = ["userThemeMode", "locale"]

    // MARK: - Filesystem helpers

    static func isSymlink(_ url: URL) -> Bool {
        (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    static func exists(_ url: URL) -> Bool {
        fm.fileExists(atPath: url.path) || isSymlink(url)
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Suffix for anything a profile owned before it was grafted.
    static let stashSuffix = ".graft-own"

    /// Hidden sibling, so the app never mistakes a stashed organization folder
    /// for a real one when it scans the store.
    static func stashURL(for url: URL) -> URL {
        url.deletingLastPathComponent()
            .appending(path: "." + url.lastPathComponent + stashSuffix)
    }

    /// `<store>/<account>/<org>` is three components, which is how far above an
    /// organization folder this app can have put something away.
    static let chatStoreDepth = 3

    /// Whether this app has stashed a folder, or any folder it sits inside.
    ///
    /// There are two shapes and `stashedCounterpart` has always known both: a
    /// cross-account graft stashes the organization folder itself, and two
    /// profiles on one account stash the whole store above it, leaving the same
    /// folder one level further down. Everything that asked only about the
    /// sibling saw a store put away whole as a profile that had never held
    /// anything — and filed a whole history into the empty folder standing in
    /// its place, unarchived, with the real one orphaned beside it.
    static func isStashedAway(_ folder: URL) -> Bool {
        var here = folder.standardizedFileURL
        for _ in 0..<chatStoreDepth {
            if exists(stashURL(for: here)) { return true }
            here = here.deletingLastPathComponent()
        }
        return false
    }

    /// Move a profile's own file or folder aside rather than destroying it.
    ///
    /// A stash already sitting beside the link does not mean the item is a
    /// redundant copy of the shared one. Claude writes config.json by renaming
    /// a temporary file over it, and a rename replaces a symlink with a
    /// regular file, so the profile quietly goes back to writing its own copy
    /// while the stash still holds the pre-graft state. A chat directory
    /// Claude recreates when it cannot follow the link does the same. Deleting
    /// in that case threw away every chat written since the graft.
    private static func stash(_ url: URL) {
        guard exists(url), !isSymlink(url) else { return }
        let stashed = stashURL(for: url)
        if exists(stashed) { absorb(stashed, into: url) }
        // Anything absorb could not move is still in there and is still this
        // profile's; leave both alone rather than write over one of them.
        guard !exists(stashed) else {
            Diagnostics.note("stash.blocked", [
                "folder": url.path,
                "because": "a stash is already there and could not be folded back in",
            ])
            return
        }
        Diagnostics.note("stash", ["folder": url.path, "held": entries(of: url)])
        try? fm.moveItem(at: url, to: stashed)
    }

    /// How much is in a folder, for the log alone. A count is what makes a
    /// stash line worth reading a week later.
    private static func entries(of url: URL) -> Int {
        ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).count
    }

    /// Fold a stash back into the copy the profile is using now, so that one
    /// item holds everything it owns. A name that appears in both is the same
    /// chat, or the same file written twice, and the live copy is the version
    /// the profile went on using.
    private static func absorb(_ stashed: URL, into live: URL) {
        guard isDirectory(stashed), isDirectory(live),
              !isSymlink(stashed), !isSymlink(live)
        else {
            // Two files: the profile overwrote the stashed one itself, so the
            // live copy supersedes it. Anything else is a directory against a
            // file, which is not a pair this can reason about either way round,
            // and is left alone rather than guessed at.
            if !isDirectory(stashed), !isDirectory(live) { try? fm.removeItem(at: stashed) }
            return
        }

        for name in (try? fm.contentsOfDirectory(atPath: stashed.path)) ?? [] {
            let from = stashed.appending(path: name)
            let to = live.appending(path: name)
            if exists(to) {
                absorb(from, into: to)
            } else {
                try? fm.moveItem(at: from, to: to)
            }
        }
        // An empty shell left behind would read as a stash again on the next
        // launch. Anything still in there failed to move and stays.
        if ((try? fm.contentsOfDirectory(atPath: stashed.path)) ?? [""]).isEmpty {
            try? fm.removeItem(at: stashed)
        }
    }

    /// Put back what this profile owns: the state it had before the graft, and
    /// anything it has written since the link stopped being followed. Bailing
    /// out because something already sits at the link is what left stashes
    /// orphaned, and an orphaned stash is what armed the next graft to delete.
    private static func unstash(_ link: URL) {
        if isSymlink(link) { try? fm.removeItem(at: link) }
        let stashed = stashURL(for: link)
        guard exists(stashed) else { return }
        let held = entries(of: stashed)
        guard !exists(link) else {
            Diagnostics.note("unstash.absorb",
                             ["folder": link.path, "returning": held, "onto": entries(of: link)])
            return absorb(stashed, into: link)
        }
        Diagnostics.note("unstash", ["folder": link.path, "returning": held])
        try? fm.moveItem(at: stashed, to: link)
    }

    /// Point `link` at `target`, preserving anything already there.
    @discardableResult
    static func relink(target: URL, at link: URL) -> Bool {
        guard exists(target) else { return false }
        // Linking something to itself would stash the real thing away and leave
        // a symlink pointing at its own empty name.
        guard !samePath(target, link) else { return false }
        if isSymlink(link) {
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == target.path { return true }
            try? fm.removeItem(at: link)
        } else if exists(link) {
            stash(link)
        }
        try? fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)
            return true
        } catch {
            return false
        }
    }

    /// Most recently touched child directory, used to resolve the active
    /// organization inside an account directory.
    ///
    /// A directory, and the test is not decoration. Claude writes
    /// `<org>.profile-origin.json` as a plain file beside the organization
    /// folders and writes it as the organization is created, so for a moment it
    /// is the newest thing there — and handing that name back as an
    /// organization stashed the profile's own copy of the file and built a
    /// directory where it had been.
    static func newestChild(of dir: URL) -> String? {
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return nil }
        return names
            .filter { !$0.hasPrefix(".") && !$0.hasSuffix(stashSuffix) }
            .filter { isDirectory(dir.appending(path: $0)) }
            .map { (name: $0, date: modified(dir.appending(path: $0))) }
            .sorted { $0.date > $1.date }
            .first?.name
    }

    /// The directory `parent` keeps `name`'s contents in.
    ///
    /// `<accountUuid>/<orgUuid>` is the shape, except where it is not. A
    /// profile in local mode was measured naming both halves by their first
    /// eight characters — `local-agent-mode-sessions/ed417e0f/00000000` against
    /// `claude-code-sessions/ed417e0f-5edd-…/00000000-0000-…`, the same account
    /// and the same organization in the same profile. Asking such a store for
    /// the full uuid finds nothing at all, and a graft that read that as an
    /// empty store put the borrowing profile's whole history away.
    ///
    /// A shortened name is taken only when one of the two is a prefix of the
    /// other, the shorter is at least eight characters, and it is the only
    /// directory there that fits. Nothing here may put one account's chats into
    /// another's folder, which is the mistake `readableConfigJSON` exists to
    /// prevent; ambiguity gives back nil and the caller falls back to the name
    /// it was given.
    static func counterpartDirectory(in parent: URL, for name: String) -> String? {
        if isDirectory(parent.appending(path: name)) { return name }
        let candidates = ((try? fm.contentsOfDirectory(atPath: parent.path)) ?? [])
            .filter { !$0.hasPrefix(".") && !$0.hasSuffix(stashSuffix) }
            .filter { min($0.count, name.count) >= 8 && ($0.hasPrefix(name) || name.hasPrefix($0)) }
            .filter { isDirectory(parent.appending(path: $0)) }
        return candidates.count == 1 ? candidates.first : nil
    }

    static func modified(_ url: URL) -> Date {
        (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
    }

    // MARK: - Profile identity

    static func configJSON(of profile: URL) -> [String: Any] {
        readableConfigJSON(of: profile) ?? [:]
    }

    /// The same, except that a file which is there and will not parse comes
    /// back as nil rather than as an empty config. Claude writes this file by
    /// renaming a temporary over it, so a read landing mid-rename sees a
    /// truncated one; a profile that has simply never been signed in has no
    /// file at all. Anything that would write the config back, or decide where
    /// a profile's chats go, has to tell those two apart.
    static func readableConfigJSON(of profile: URL) -> [String: Any]? {
        let url = profile.appending(path: "config.json")
        guard let data = try? Data(contentsOf: url) else {
            return exists(url) ? nil : [:]
        }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// The account this profile is currently signed into.
    static func account(of profile: URL) -> String? {
        configJSON(of: profile)["lastKnownAccountUuid"] as? String
    }

    // MARK: - Session records

    /// Where the command line files one transcript per session, under one
    /// directory per working directory. Redirected by the test suite, like
    /// `applicationSupportOverride`.
    static var claudeProjectsOverride: URL?

    static var claudeProjects: URL {
        claudeProjectsOverride
            ?? fm.homeDirectoryForCurrentUser.appending(path: ".claude/projects")
    }

    /// What a transcript says about the session it holds. A record is what
    /// lists a session; the transcript is the session. Everything a sidebar
    /// can show comes out of the record, so every field of one has to be
    /// pulled out of the other.
    ///
    /// Codable because the sweep writes down the facts behind every record
    /// it files, which is how a later pass tells a record still its own from
    /// one Claude has rewritten — and because a pass that had to read two
    /// hundred megabytes of transcript to learn them should only ever do
    /// that once.
    struct SessionFacts: Codable, Equatable {
        var cliSessionId: String
        var bridgeIds: [String]
        var ownerAccount: String
        var ownerOrganization: String
        var title: String
        var cwd: String
        /// Milliseconds since the epoch, which is what the records carry.
        var createdAt: Double
        var lastActivityAt: Double
        var model: String
        var effort: String
        var permissionMode: String
        /// One per distinct prompt, which is as close to "turns" as a
        /// transcript gets. Claude's own records count only the turns that
        /// finished, and disagree with this by the prompts still in flight;
        /// the number is a badge, not a boundary.
        var prompts: Int
        var branches: [String]
    }

    /// Hands every `"key":"value"` pair in one line to `take`, in the order
    /// they are written.
    ///
    /// One pass rather than a search for each field. A transcript runs to
    /// megabytes and there are a dozen fields worth having, so searching it
    /// once per field made finding them the slow part of a sweep — measured
    /// at twelve seconds over two hundred megabytes, against one for this.
    /// Bytes rather than characters for the same reason: nothing read here
    /// needs to know what a grapheme is.
    ///
    /// Strings are walked the way JSON writes them, backslash escapes and
    /// all. A value that ends early takes the rest of the line with it, so a
    /// quote pasted into a conversation would otherwise turn its content
    /// into keys.
    private static func pairs(in bytes: [UInt8], from lower: Int, to upper: Int,
                              take: (ArraySlice<UInt8>, ArraySlice<UInt8>) -> Void) {
        let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\"), colon = UInt8(ascii: ":")

        /// The index of the closing quote of the string opening at `i`, or
        /// nil if the line runs out inside it.
        func closingQuote(from i: Int) -> Int? {
            var j = i + 1
            while j < upper {
                if bytes[j] == backslash { j += 2; continue }
                if bytes[j] == quote { return j }
                j += 1
            }
            return nil
        }

        var i = lower
        while i < upper {
            guard bytes[i] == quote else { i += 1; continue }
            guard let keyEnd = closingQuote(from: i) else { return }
            // A string with a colon after it is a key. Anything else is a
            // value, and what is inside a value is none of this scan's
            // business — skipping it whole is what keeps pasted text out.
            guard keyEnd + 2 < upper, bytes[keyEnd + 1] == colon, bytes[keyEnd + 2] == quote
            else { i = keyEnd + 1; continue }
            guard let valueEnd = closingQuote(from: keyEnd + 2) else { return }
            take(bytes[(i + 1)..<keyEnd], bytes[(keyEnd + 3)..<valueEnd])
            i = valueEnd + 1
        }
    }

    /// A pair's value as a string. The escaped case goes back through the
    /// JSON reader rather than being unpicked by hand, because a title is
    /// the one field here a person writes, and `é` in a sidebar is
    /// worse than the cost of parsing six bytes.
    private static func text(_ value: ArraySlice<UInt8>) -> String {
        let backslash = UInt8(ascii: "\\")
        guard value.contains(backslash) else { return String(decoding: value, as: UTF8.self) }
        var quoted = [UInt8(ascii: "\"")]
        quoted.append(contentsOf: value)
        quoted.append(UInt8(ascii: "\""))
        return (try? JSONSerialization.jsonObject(with: Data(quoted),
                                                  options: [.fragmentsAllowed])) as? String
            ?? String(decoding: value, as: UTF8.self)
    }

    private static func matches(_ key: ArraySlice<UInt8>, _ name: StaticString) -> Bool {
        guard key.count == name.utf8CodeUnitCount else { return false }
        var i = key.startIndex
        for offset in 0..<name.utf8CodeUnitCount {
            if key[i] != name.utf8Start[offset] { return false }
            i += 1
        }
        return true
    }

    private static let fractionalISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let wholeSecondISO = ISO8601DateFormatter()

    /// `"2026-08-29T17:32:48.893Z"` as milliseconds since the epoch. Every
    /// stamp transcripts have been seen carrying was fractional, but a whole
    /// one is still a stamp.
    private static func epochMilliseconds(_ stamp: String) -> Double? {
        guard let date = fractionalISO.date(from: stamp) ?? wholeSecondISO.date(from: stamp)
        else { return nil }
        return (date.timeIntervalSince1970 * 1000).rounded()
    }

    /// Reads one transcript and pulls out what a record needs. Nil when no
    /// bridge line is in it: that is a session the terminal ran on its own,
    /// which was never going to be in a sidebar, so nothing is missing.
    ///
    /// The first value a key takes on a line is that line's, which holds for
    /// every field read here but one. `type` does not: an answer is written
    /// `{"parentUuid":…,"message":{…,"type":"message",…},"type":"assistant"}`,
    /// so the first `type` on the line belongs to the message nested inside
    /// it and the line's own comes last. A marker line — a bridge, a title —
    /// opens with its own `type` and is read by that; an answer is recognised
    /// by carrying `assistant` anywhere, which is the only rule the shape
    /// above leaves standing.
    static func sessionFacts(inTranscriptAt url: URL, cliSessionId: String) -> SessionFacts? {
        readTranscript(at: url, cliSessionId: cliSessionId).facts
    }

    /// What a person typed, one fingerprint per prompt, in the order typed.
    ///
    /// Not the turns: a tool's output comes back as a `user` line too, and so
    /// does the note Claude adds about a command that ran, and neither is
    /// something anybody said. A prompt is a `user` line with a `promptId`
    /// that answers no tool and is not marked `isMeta`, and its words are the
    /// message content when that is a string, or its first text block when
    /// the prompt came with an image. Whitespace is folded so a prompt pasted
    /// again with a trailing newline is still the same prompt.
    ///
    /// Fingerprints rather than the text: these are kept on disk beside every
    /// transcript, and a pasted log is no business of a cache.
    static func promptsTyped(inTranscriptAt url: URL) -> [String] {
        readTranscript(at: url, cliSessionId: url.deletingPathExtension().lastPathComponent).trace.prompts
    }

    /// What a session asked and what it answered, in the shape `resumedCopies`
    /// compares. Kept beside every transcript in the cache, so it holds
    /// fingerprints and sizes rather than anything anybody wrote.
    struct ConversationTrace: Codable, Equatable {
        /// What a person typed, in order. See `promptsTyped`.
        var prompts: [String] = []
        /// How much the opening prompt says, whitespace folded. A "hi" opens
        /// a hundred unrelated chats and identifies none of them.
        var openingSize = 0
        /// Every answer that produced something, by its line's own id, with
        /// how much it produced: the bytes of its text, and `editWeight` for
        /// a file it changed. A resumed copy carries the lines of the history
        /// it copied under their original ids, so what a session did that
        /// another did not is exactly the ids the other lacks.
        var work: [String: Int] = [:]

        /// An edit is work however short its explanation, so one outweighs
        /// any allowance for passing remarks.
        static let editWeight = 1_000_000
    }

    /// FNV-1a over the words with their whitespace folded. Stable across
    /// processes, which Swift's own hasher is not, and the cache outlives
    /// every process that writes it.
    static func promptFingerprint(_ words: String) -> String? {
        let bytes = Array(words.utf8)
        return promptFingerprint(bytes[...])
    }

    static func promptFingerprint(_ value: ArraySlice<UInt8>) -> String? {
        fingerprint(value)?.print
    }

    /// The same, over a value still as JSON wrote it. Decoding first is what
    /// a prompt's words would otherwise cost, and it was measured making a
    /// cold pass two thirds slower: a compaction summary or a pasted log is
    /// a prompt too. One writer escapes one text one way, so the escaped
    /// bytes identify it as well as the words do; only the whitespace
    /// escapes are folded, since those are what a re-paste changes.
    private static func fingerprint(_ value: ArraySlice<UInt8>) -> (print: String, size: Int)? {
        let backslash = UInt8(ascii: "\\")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        var wrote = false, gap = false, size = 0
        func mix(_ byte: UInt8) {
            if gap && wrote { hash ^= UInt64(UInt8(ascii: " ")); hash = hash &* 0x0000_0100_0000_01b3; size += 1 }
            gap = false
            wrote = true
            size += 1
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        var i = value.startIndex
        while i < value.endIndex {
            let byte = value[i]
            if byte == backslash, i + 1 < value.endIndex {
                let next = value[i + 1]
                if next == UInt8(ascii: "n") || next == UInt8(ascii: "t") || next == UInt8(ascii: "r") {
                    gap = true
                } else {
                    mix(byte)
                    mix(next)
                }
                i += 2
                continue
            }
            if byte == 0x20 || byte == 0x0a || byte == 0x09 || byte == 0x0d { gap = true } else { mix(byte) }
            i += 1
        }
        return wrote ? (String(hash, radix: 16), size) : nil
    }

    /// Stopping a turn leaves a `user` line behind with a prompt id and no
    /// mark of its own, worded `[Request interrupted by user]` or `… for tool
    /// use]`. Nobody typed it, and a copy that differs from the conversation
    /// it came from only by having been stopped is still a copy.
    private static func startsWith(_ value: ArraySlice<UInt8>, _ prefix: StaticString) -> Bool {
        let count = prefix.utf8CodeUnitCount
        guard value.count >= count else { return false }
        var i = value.startIndex
        for offset in 0..<count {
            if value[i] != prefix.utf8Start[offset] { return false }
            i += 1
        }
        return true
    }

    private static func line(_ bytes: [UInt8], from lower: Int, to upper: Int,
                             contains needle: StaticString) -> Bool {
        let count = needle.utf8CodeUnitCount
        guard upper - lower >= count else { return false }
        var i = lower
        while i + count <= upper {
            var j = 0
            while j < count, bytes[i + j] == needle.utf8Start[j] { j += 1 }
            if j == count { return true }
            i += 1
        }
        return false
    }

    static func readTranscript(at url: URL, cliSessionId: String) -> (facts: SessionFacts?, trace: ConversationTrace) {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return (nil, ConversationTrace()) }
        let bytes = [UInt8](data)
        let newline = UInt8(ascii: "\n")

        var bridgeIds: [String] = []
        var ownerAccount = "", ownerOrganization = ""
        var title: String?
        var firstStamp: String?
        var lastStamp: String?
        // A session that got no answer back leaves no line carrying these,
        // so they hold the last values the transcript ever mentioned rather
        // than an honest read; the record still needs something in them.
        // The permission mode is the one a session continued in Claude starts
        // from, so a transcript that names none falls back to the mode that
        // grants least rather than to one nobody chose.
        var model = "claude-sonnet-5", effort = "medium", permissionMode = "default", cwd = ""
        var promptIds: Set<String> = []
        var trace = ConversationTrace()
        var branches: [String] = []

        var lineStart = 0
        while lineStart < bytes.count {
            var lineEnd = lineStart
            while lineEnd < bytes.count, bytes[lineEnd] != newline { lineEnd += 1 }
            defer { lineStart = lineEnd + 1 }
            guard lineEnd > lineStart else { continue }

            var type: String?
            var assistant = false
            var stamp: String?, lineCwd: String?, mode: String?, branch: String?
            var promptId: String?, lineModel: String?, lineEffort: String?
            var bridgeId: String?, account: String?, organization: String?, customTitle: String?
            var content: ArraySlice<UInt8>?, textBlock: ArraySlice<UInt8>?, answersTool = false
            // An answer's `type` comes last on its line, after the text it
            // carries, so what it produced is counted on every line and only
            // kept once the line turns out to have been an answer.
            var lineId: ArraySlice<UInt8>?, produced = 0, edited = false

            pairs(in: bytes, from: lineStart, to: lineEnd) { key, value in
                func first(_ slot: inout String?) { if slot == nil { slot = text(value) } }
                if matches(key, "type") {
                    first(&type)
                    if matches(value, "assistant") { assistant = true }
                }
                else if matches(key, "timestamp") { first(&stamp) }
                else if matches(key, "cwd") { first(&lineCwd) }
                else if matches(key, "permissionMode") { first(&mode) }
                else if matches(key, "gitBranch") { first(&branch) }
                else if matches(key, "promptId") { first(&promptId) }
                else if matches(key, "model") { first(&lineModel) }
                else if matches(key, "effort") { first(&lineEffort) }
                else if matches(key, "bridgeSessionId") { first(&bridgeId) }
                else if matches(key, "ownerAccountUuid") { first(&account) }
                else if matches(key, "ownerOrganizationUuid") { first(&organization) }
                else if matches(key, "customTitle") { first(&customTitle) }
                // Only on a prompt's own line, and only once each: an answer
                // carries megabytes of text in these keys, and decoding it
                // all is what would make a pass slow again.
                else if matches(key, "content") { if type == "user", !answersTool, content == nil { content = value } }
                else if matches(key, "text") {
                    produced += value.count
                    if type == "user", !answersTool, textBlock == nil { textBlock = value }
                }
                else if matches(key, "tool_use_id") { answersTool = true }
                // The line's own id is its last: a tool's input nested in an
                // answer comes before it and may carry one of its own.
                else if matches(key, "uuid") { lineId = value }
                else if matches(key, "name") {
                    if matches(value, "Edit") || matches(value, "Write") || matches(value, "MultiEdit")
                        || matches(value, "NotebookEdit") { edited = true }
                }
            }

            if type == "bridge-session" {
                if let bridgeId, !bridgeIds.contains(bridgeId) { bridgeIds.append(bridgeId) }
                if ownerAccount.isEmpty {
                    ownerAccount = account ?? ""
                    ownerOrganization = organization ?? ""
                }
                continue
            }
            if type == "custom-title" {
                // The last one wins: a session re-named keeps the newer name.
                title = customTitle ?? title
                continue
            }
            if let stamp {
                if firstStamp == nil { firstStamp = stamp }
                lastStamp = stamp
            }
            if assistant {
                if let lineModel { model = lineModel }
                if let lineEffort { effort = lineEffort }
            }
            if let lineCwd { cwd = lineCwd }
            if let mode { permissionMode = mode }
            if let branch, !branches.contains(branch) { branches.append(branch) }
            if let promptId { promptIds.insert(promptId) }
            if type == "user", promptId != nil, !answersTool,
               !line(bytes, from: lineStart, to: lineEnd, contains: "\"isMeta\":true"),
               let words = content ?? textBlock, !startsWith(words, "[Request interrupted by user"),
               let typed = fingerprint(words) {
                if trace.prompts.isEmpty { trace.openingSize = typed.size }
                trace.prompts.append(typed.print)
            }
            // An overloaded or failed request is written as an answer too, and
            // produced nothing anybody would go back for.
            if assistant, let lineId, produced > 0 || edited,
               !line(bytes, from: lineStart, to: lineEnd, contains: "\"isApiErrorMessage\":true"),
               let id = fingerprint(lineId)?.print {
                trace.work[id, default: 0] += produced + (edited ? ConversationTrace.editWeight : 0)
            }
        }

        guard !bridgeIds.isEmpty,
              let first = firstStamp, let last = lastStamp,
              let created = epochMilliseconds(first), let active = epochMilliseconds(last),
              !ownerAccount.isEmpty, !ownerOrganization.isEmpty
        else { return (nil, trace) }

        return (SessionFacts(cliSessionId: cliSessionId,
                            bridgeIds: bridgeIds,
                            ownerAccount: ownerAccount,
                            ownerOrganization: ownerOrganization,
                            title: title ?? "New session",
                            cwd: cwd,
                            createdAt: created,
                            lastActivityAt: active,
                            model: model,
                            effort: effort,
                            permissionMode: permissionMode,
                            prompts: promptIds.count,
                            branches: branches), trace)
    }

    /// The record that puts a session back in a sidebar, shaped like the
    /// ones Claude Desktop writes for the sessions it owns.
    ///
    /// The bridge id is the one thing renamed on the way: the transcript
    /// calls it `cse_…`, the record calls the same id `session_…` — measured
    /// against a session that had both written down. The name is fixed by
    /// the session too, `local_<cliSessionId>`, so a later pass can only
    /// ever find the record where this one put it, and the marker a delete
    /// leaves behind names the session by the same id.
    static func sessionRecord(for facts: SessionFacts) -> [String: Any] {
        var record: [String: Any] = [
            "sessionId": "local_\(facts.cliSessionId)",
            "cliSessionId": facts.cliSessionId,
            "cwd": facts.cwd,
            "originCwd": facts.cwd,
            "lastFocusedAt": facts.lastActivityAt,
            "createdAt": facts.createdAt,
            "lastActivityAt": facts.lastActivityAt,
            "model": facts.model,
            "effort": facts.effort,
            "isArchived": false,
            "title": facts.title,
            "titleSource": "auto",
            "permissionMode": facts.permissionMode,
            // A record written by the desktop carries its MCP server config
            // here. Nothing the transcript holds can recover that, and an
            // empty list is what a session sees when none is configured.
            "remoteMcpServersConfig": [String](),
            // No `chromePermissionMode`. It is a choice made per session and
            // nothing in a transcript says what it was; a record without one
            // takes the person's own setting, which is how Claude itself
            // rewrites most of them. Every record filed before this said to
            // skip every browser permission check.
            "completedTurns": facts.prompts,
            "lastSpawnRootDetected": false,
            "bridgeSessionIds": facts.bridgeIds.map {
                $0.hasPrefix("cse_") ? "session_" + $0.dropFirst(4) : $0
            },
            "remoteControlAutoEligible": true,
            "alwaysAllowedReasons": [String](),
            "sessionPermissionUpdates": [String](),
            "classifierSummaryEnabled": true,
            "reportFindingsCard": true,
            "spawnSeed": [String: Any](),
        ]
        if !facts.branches.isEmpty { record["writtenBranches"] = facts.branches }
        return record
    }

    /// Parsed records, keyed by file and re-read only when the file changes.
    /// A sweep of several stores walks hundreds of these every time, and each
    /// one is small; reading them all is what the budget is for, not the
    /// parsing.
    private static var recordCache: [String: (stamp: Date, size: Int, sessions: RecordSessions)] = [:]
    private static let recordCacheLock = NSLock()

    /// Drop what a walk did not find. Claude re-files a session under a new
    /// record name as it goes, so a cache keyed by path grows by one entry
    /// every time it does — and the menu bar app runs for weeks and walks the
    /// stores on every dropdown. A launcher would never notice; the app that
    /// is always running is the one that pays.
    private static func forgetRecordsOutsideOf(_ walked: Set<String>) {
        recordCacheLock.lock()
        defer { recordCacheLock.unlock() }
        recordCache = recordCache.filter { walked.contains($0.key) }
    }

    /// One transcript's parse, remembered against the file it came from.
    struct CachedTranscript: Codable {
        var modified: Double
        var size: Int
        var facts: SessionFacts?
        /// Optional so a cache written before traces were kept still loads;
        /// an entry without one is read again, once, rather than trusted.
        var trace: ConversationTrace?
        /// Which reading of a transcript made this entry. A transcript that
        /// names no permission mode was once read as `auto`, and an entry
        /// from then would go on saying so for as long as the file sat still.
        var reading: Int?
    }

    static let transcriptReadingVersion = 2

    /// Parsed transcripts, kept on disk rather than only in memory.
    ///
    /// A shortcut files records on its way to opening Claude, and a launcher
    /// is a process that exits the moment it has handed over — so a cache
    /// that lived only in memory would be cold every single time, and cold
    /// is two hundred megabytes of transcript standing between a double
    /// click and a window. On disk it is paid once, by whoever pays it
    /// first.
    private static var transcriptCache: [String: CachedTranscript] = [:]
    private static var transcriptCacheLoaded = false
    private static var transcriptCacheDirty = false
    private static let transcriptCacheLock = NSLock()

    static var transcriptCacheFile: URL {
        applicationSupport.appending(path: "ClaudeGraft/transcript-cache.json")
    }

    private static func loadTranscriptCache() {
        guard !transcriptCacheLoaded else { return }
        transcriptCacheLoaded = true
        guard let data = try? Data(contentsOf: transcriptCacheFile),
              let cache = try? JSONDecoder().decode([String: CachedTranscript].self, from: data)
        else { return }
        transcriptCache = cache
    }

    /// Writes the cache back, keeping only what this pass looked at, and
    /// folding in anything another process learned meanwhile. Two Grafts can
    /// be walking this at once — a launcher opening a shortcut while the menu
    /// bar app runs a pass of its own — and the worst a lost entry costs is
    /// one transcript parsed twice.
    private static func saveTranscriptCache(visited: Set<String>) {
        transcriptCacheLock.lock()
        defer { transcriptCacheLock.unlock() }
        guard transcriptCacheDirty else { return }
        transcriptCacheDirty = false
        transcriptCache = transcriptCache.filter { visited.contains($0.key) }
        var merged = transcriptCache
        if let data = try? Data(contentsOf: transcriptCacheFile),
           let onDisk = try? JSONDecoder().decode([String: CachedTranscript].self, from: data) {
            for (path, entry) in onDisk where merged[path] == nil && visited.contains(path) {
                merged[path] = entry
            }
        }
        guard let data = try? JSONEncoder().encode(merged) else { return }
        try? fm.createDirectory(at: transcriptCacheFile.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        try? data.write(to: transcriptCacheFile, options: .atomic)
    }

    /// Every directory under Application Support holding a chat store —
    /// including profiles this app was never told about, because the
    /// question a sweep asks is whether any Claude anywhere is listing the
    /// session, and a record in a profile outside every shortcut still means
    /// one is.
    ///
    /// Sorted, because a walk of them decides which of two mirrored copies of
    /// one record gets written down as the place it lives, and a report read
    /// after the fact is worth nothing if that flips between passes.
    static func sessionStoreProfiles() -> [URL] {
        let names = (try? fm.contentsOfDirectory(atPath: applicationSupport.path)) ?? []
        let standard = names
            .filter { !$0.hasPrefix(".") }
            .sorted()
            .map { applicationSupport.appending(path: $0) }
        return (standard + registeredProfiles(customOnly: true))
            .filter { isDirectory($0.appending(path: "claude-code-sessions")) }
    }

    static var shortcutsFile: URL {
        applicationSupport.appending(path: "ClaudeGraft/shortcuts.json")
    }

    /// The folder of every shortcut this app has made, read out of the list
    /// the window keeps.
    ///
    /// A launcher knows its own profile, its source and nothing else, so the
    /// sweep it runs needs telling where the rest of this app's profiles are
    /// — and that list is the only thing on the machine that says which of
    /// the Claude profiles sitting in Application Support are this app's
    /// doing. It is read rather than decoded into `Shortcut`, which lives in
    /// the app and never reaches a launcher.
    static func shortcutProfiles() -> [URL] {
        registeredProfiles()
    }

    /// The profiles a sweep may write a record into: whatever the caller
    /// named, Claude's own, and the ones this app made.
    ///
    /// Every profile with a chat store is worth *reading* — the question a
    /// sweep asks is whether any Claude anywhere is already listing the
    /// session, and a record in a profile outside every shortcut still means
    /// one is. Writing is a different question with a different answer. A
    /// Claude profile this app did not make belongs to whatever did make it:
    /// filing into it puts chats in somebody else's sidebar, under names of
    /// this app's choosing, in a store nothing here is keeping straight. The
    /// two lists were one list, so the account that owned a session was
    /// enough to have records written into a profile this app had never
    /// heard of.
    ///
    /// The caller's own list comes first, and it is first for the same reason
    /// it exists: with one account on two profiles, the one about to build a
    /// sidebar is the one that named itself.
    static func recordFilingProfiles(named: [URL]) -> [URL] {
        var seen: Set<String> = []
        return (named + [mainProfile] + shortcutProfiles()).filter {
            seen.insert($0.resolvingSymlinksInPath().path).inserted
        }
    }

    /// What one walk of the chat stores found.
    /// The sessions that are only an earlier copy of a conversation another
    /// session carries on, and are therefore never filed.
    ///
    /// Editing a prompt or resuming a conversation in the desktop starts a
    /// new command line session. Sometimes that session copies the history
    /// before it and asks the edited prompt again; sometimes it is a fresh
    /// session where the same opening prompt was typed again and then left.
    /// Either way the earlier one stays on disk with no record, and the
    /// record that would have named it in `priorCliSessionIds` was never
    /// written if the profile was grafted when it happened — so the sweep
    /// filed it, and the same conversation turned up in a sidebar five and
    /// six times under one title.
    ///
    /// A session is a copy of another of the same account, organisation and
    /// folder when three things hold.
    ///
    /// They open with the same prompt, and it says something. A retry and a
    /// resume both start where the original did; a chat that opened with "hi"
    /// shares that with a hundred others, and the first version of this rule
    /// put three unrelated greetings out of sight on the strength of it.
    ///
    /// Every prompt typed in it was typed in the other, which holds more, or
    /// holds the same and was active later. Prompts rather than titles, which
    /// collide on their own.
    ///
    /// And it did nothing the other did not. Asking the same questions is not
    /// the same conversation when the answers differ: one copy turned out to
    /// hold the only finished draft of a PR comment, its counterpart having
    /// been overloaded at that turn, and another held the original
    /// implementation that its counterpart only found and built on. Answers
    /// are compared by line id, which a resumed copy keeps for every line it
    /// copied, so the work a session did of its own is precisely what the
    /// other has no id for. A file edited there is never a copy; a few
    /// sentences of its own — "let me look at the files", a turn cut off — are
    /// what a stopped attempt leaves behind and are allowed for.
    ///
    /// A fork is the one exception, and only its record can say so. Forking a
    /// chat — a side question, or a session handed off with this one's history
    /// — copies every line, still stamped with the original's id, and then asks
    /// something more, so from transcripts alone the original reads exactly as
    /// a resumed copy of its fork, and two of this machine's originals did. But
    /// a fork is a second conversation somebody asked for, and Claude gives it
    /// a record of its own naming the source in `forkedFromSessionId`, which a
    /// resume never does: a resume keeps its record and moves the old session
    /// into `priorCliSessionIds`. Neither half of a pair in `forks` is ever a
    /// copy of the other.
    ///
    /// Measured against this machine's 302 sessions and read through one by
    /// one. The 28 found to be copies did at most 173 bytes of answering of
    /// their own and edited nothing; the two that were not did 2,573 bytes and
    /// four edits, and 9,097 bytes. The allowance sits between the two.
    ///
    /// Only filing asks this. A record already on disk, whoever wrote it, is
    /// left where it is: a copy filed before this rule existed is one to
    /// archive by hand, not one for a pass to take out of a sidebar.
    static let openingAtLeast = 20
    static let ownWorkAllowance = 500

    static func resumedCopies(_ sessions: [(facts: SessionFacts, trace: ConversationTrace)],
                              forks: [String: String] = [:]) -> Set<String> {
        var groups: [String: [(facts: SessionFacts, trace: ConversationTrace, asked: Set<String>)]] = [:]
        for session in sessions where session.trace.openingSize >= openingAtLeast {
            let key = [session.facts.ownerAccount, session.facts.ownerOrganization, session.facts.cwd,
                       session.trace.prompts[0]].joined(separator: "\u{0}")
            groups[key, default: []].append((session.facts, session.trace, Set(session.trace.prompts)))
        }
        var copies: Set<String> = []
        for group in groups.values where group.count > 1 {
            for copy in group {
                let carriedOn = group.contains { other in
                    guard other.facts.cliSessionId != copy.facts.cliSessionId,
                          forks[copy.facts.cliSessionId] != other.facts.cliSessionId,
                          forks[other.facts.cliSessionId] != copy.facts.cliSessionId,
                          copy.asked.isSubset(of: other.asked) else { return false }
                    let ownWork = copy.trace.work.reduce(0) { sum, answer in
                        other.trace.work[answer.key] == nil ? sum + answer.value : sum
                    }
                    guard ownWork <= ownWorkAllowance else { return false }
                    if other.asked.count > copy.asked.count { return true }
                    return (other.facts.lastActivityAt, other.facts.cliSessionId)
                        > (copy.facts.lastActivityAt, copy.facts.cliSessionId)
                }
                if carriedOn { copies.insert(copy.facts.cliSessionId) }
            }
        }
        return copies
    }

    struct StoreContents {
        /// The session a record describes, against the organisation directory
        /// the record sits in. The directory rather than the file name,
        /// because knowing where a record was is what makes its absence
        /// later mean something.
        var records: [String: String] = [:]
        /// The moment of every deletion marker, against the name it carries.
        /// Named rather than counted because a marker naming a session this
        /// machine has a transcript for is read outright, and only the rest are
        /// left to be guessed at by when they were written.
        var deletions: [String: Double] = [:]
        /// What every deletion marker is named after. A record this app filed
        /// is named for its session, so the marker Claude leaves when one is
        /// deleted names the session too — which is the one identity a
        /// deletion can be read by rather than inferred.
        var deleted: Set<String> = []
        /// Every organisation directory this walk actually managed to read.
        /// A directory missing from here was not looked in, which is a
        /// different thing from being looked in and found empty.
        var stores: Set<String> = []
        /// Every session a record says it has carried on from. Claude gives a
        /// conversation a new command line session as it goes, and the
        /// transcript of the old one stays on disk, whole, with no record
        /// naming it — which is exactly what a session that closed without a
        /// record looks like from here.
        var superseded: Set<String> = []
        /// The session every record holds, against the record's own name,
        /// which is the only name a fork's record gives its source.
        var sessionsByRecord: [String: String] = [:]
        /// Every session a record says was forked, against the name of the
        /// record it was forked from.
        var forkedFrom: [String: String] = [:]

        /// The forks whose source record this walk found, both halves as
        /// sessions.
        var forks: [String: String] {
            forkedFrom.compactMapValues { sessionsByRecord[$0] }
        }
    }

    /// Everything the chat stores on the machine hold, in one walk.
    /// Organization directories grafted by hand resolve through to where they
    /// really sit, so a store two profiles share is only read once and a
    /// record filed through a link counts the same as one filed beside it.
    static func sessionStoreContents() -> StoreContents {
        var contents = StoreContents()
        var visitedStores: Set<String> = []
        var walked: Set<String> = []

        for profile in sessionStoreProfiles() {
            let store = profile.appending(path: "claude-code-sessions")
            guard let accounts = try? fm.contentsOfDirectory(atPath: store.path) else { continue }
            for account in accounts.sorted()
            where !account.hasPrefix(".") && !account.hasSuffix(stashSuffix)
                && !nonAccountStoreItems.contains(account) {
                let accountDir = store.appending(path: account)
                guard let orgs = try? fm.contentsOfDirectory(atPath: accountDir.path) else { continue }
                for org in orgs.sorted()
                where !org.hasPrefix(".") && !org.hasSuffix(stashSuffix) {
                    let orgDir = accountDir.appending(path: org)
                    guard let names = try? fm.contentsOfDirectory(atPath: orgDir.path) else { continue }
                    let resolved = orgDir.resolvingSymlinksInPath().path
                    guard visitedStores.insert(resolved).inserted else { continue }
                    var wholeRead = true
                    for name in names.sorted() {
                        let file = orgDir.appending(path: name).resolvingSymlinksInPath()
                        walked.insert(file.path)
                        if name.hasPrefix("local_"), name.hasSuffix(".json") {
                            let sessions = sessions(ofRecordAt: file)
                            // A torn record can hide the very session a second pass would withdraw.
                            if sessions.cliSessionId == nil { wholeRead = false }
                            // The first store to hold it keeps it. A mirrored
                            // record sits in two, and letting the last one win
                            // left the place a session was filed changing from
                            // pass to pass in the one file written to be read
                            // afterwards.
                            if let session = sessions.cliSessionId,
                               contents.records[session] == nil {
                                contents.records[session] = resolved
                            }
                            contents.superseded.formUnion(sessions.prior)
                            if let session = sessions.cliSessionId {
                                contents.sessionsByRecord[String(name.dropLast(".json".count))] = session
                                if let source = sessions.forkedFrom { contents.forkedFrom[session] = source }
                            }
                        } else if name.hasPrefix("deleted_") {
                            let marker = String(name.dropFirst("deleted_".count))
                            contents.deleted.insert(marker)
                            if let text = try? String(contentsOf: file, encoding: .utf8),
                               let when = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                contents.deletions[marker] = when
                            }
                        }
                    }
                    if wholeRead { contents.stores.insert(resolved) }
                }
            }
        }
        forgetRecordsOutsideOf(walked)
        return contents
    }

    /// Which command line sessions one record speaks for.
    struct RecordSessions: Equatable {
        /// The session it holds now.
        var cliSessionId: String?
        /// The sessions it grew out of. A conversation carried on past a
        /// compaction, or resumed, gets a new command line session and the
        /// record keeps the old ids here.
        var prior: [String] = []
        /// The record it was forked from, by name. A fork gets a record of its
        /// own, where a resume keeps the one it had.
        var forkedFrom: String?
    }

    static func sessions(ofRecordAt url: URL) -> RecordSessions {
        let attributes = try? fm.attributesOfItem(atPath: url.path)
        let stamp = attributes?[.modificationDate] as? Date ?? .distantPast
        let size = (attributes?[.size] as? Int) ?? 0

        recordCacheLock.lock()
        if let cached = recordCache[url.path], cached.stamp == stamp, cached.size == size {
            recordCacheLock.unlock()
            return cached.sessions
        }
        recordCacheLock.unlock()

        // The first walk reads every record on the machine whole, and on a
        // utility queue nothing else drains the parse before the walk ends.
        let sessions = autoreleasepool { () -> RecordSessions in
            let record = (try? Data(contentsOf: url))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return RecordSessions(cliSessionId: record?["cliSessionId"] as? String,
                                  prior: (record?["priorCliSessionIds"] as? [String]) ?? [],
                                  forkedFrom: record?["forkedFromSessionId"] as? String)
        }

        // A failed read can recover without a change of size or timestamp.
        if sessions.cliSessionId != nil {
            recordCacheLock.lock()
            recordCache[url.path] = (stamp, size, sessions)
            recordCacheLock.unlock()
        }
        return sessions
    }

    /// What a sweep remembers between passes: where every record it has seen
    /// was sitting, so one that is gone from a store this pass did read is
    /// known to have been deleted by hand rather than merely out of sight;
    /// every session withdrawn that way, so none of them is ever brought
    /// back; and the facts behind every record it filed itself, so a record
    /// still holding those exact bytes is known to be one of ours to keep
    /// current.
    struct SessionRecordState: Codable, Equatable {
        var records: [String: String] = [:]
        var withdrawn: [String] = []
        var authored: [String: SessionFacts] = [:]
        /// Records missing on the last pass and not yet missing on a second.
        var vanished: [String] = []
        /// Every fork seen while both its records stood, against the session
        /// it came from. Remembered because the pass that needs it is the one
        /// where neither record stands any more.
        var forks: [String: String] = [:]

        init(records: [String: String] = [:],
             withdrawn: [String] = [],
             authored: [String: SessionFacts] = [:],
             vanished: [String] = [],
             forks: [String: String] = [:]) {
            self.records = records
            self.withdrawn = withdrawn
            self.authored = authored
            self.vanished = vanished
            self.forks = forks
        }

        /// Every key is optional on the way in: a state file from a version
        /// before one of them existed loads with the rest, claiming nothing
        /// it does not say.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Older versions omit new fields. An explicit null would silently forget them.
            func value<T: Decodable>(_ key: CodingKeys, or empty: T) throws -> T {
                guard container.contains(key) else { return empty }
                return try container.decode(T.self, forKey: key)
            }
            records = try value(.records, or: [:])
            withdrawn = try value(.withdrawn, or: [])
            authored = try value(.authored, or: [:])
            vanished = try value(.vanished, or: [])
            forks = try value(.forks, or: [:])
        }
    }

    static var sessionRecordStateFile: URL {
        applicationSupport.appending(path: "ClaudeGraft/session-records.json")
    }

    // Only a missing file starts a new history. A failed read must leave withdrawals and pairs intact.
    static func readState<State: Decodable>(at file: URL, empty: State) -> State? {
        var info = stat()
        if lstat(file.path, &info) != 0, errno == ENOENT { return empty }
        do {
            return try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        } catch {
            Diagnostics.note("state.unreadable", ["file": file.lastPathComponent])
            return nil
        }
    }

    static func readableSessionRecordState() -> SessionRecordState? {
        readState(at: sessionRecordStateFile, empty: SessionRecordState())
    }

    static func saveSessionRecordState(_ state: SessionRecordState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? fm.createDirectory(at: sessionRecordStateFile.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        try? data.write(to: sessionRecordStateFile, options: .atomic)
    }

    /// What a pass makes of one transcript.
    enum SessionFiling: Equatable {
        case file
        /// Claude wrote its own record, or an earlier pass wrote this one.
        case alreadyRecorded
        /// Deleted in a sidebar once, and not to be brought back.
        case withdrawn
        /// Written too recently to be sure Claude will not write the record
        /// itself — the owner's own window always does, within moments.
        case tooRecent
        /// No profile on this machine holds the owner's account, so there is
        /// nowhere the record would be read. Asked again next pass, because
        /// accounts move between profiles.
        case noOwnerProfile
        /// Run from a terminal, or by a Claude without a bridge: never in a
        /// sidebar, so nothing is missing.
        case notADesktopSession
        /// Worked in on another Mac, whose transcripts were carried here. Asked
        /// again next pass, because a drive that is not mounted yet will be.
        case folderElsewhere
    }

    /// Whether the folder a session worked in could be on this Mac at all.
    ///
    /// Transcripts carried over from another Mac name its home folder, and a
    /// record filed for one is a chat that cannot be opened: Claude tries to
    /// start it, finds no folder and leaves it in the sidebar unusable, beside
    /// the real copy of the same project under this Mac's own path. Fourteen
    /// came in that way from `/Users/aaditya`, which never existed here.
    ///
    /// The question is asked of the home folder or the drive, never of the
    /// folder itself. A worktree cleaned up after its chat closed is gone
    /// while its project is not, and that chat is this Mac's history, still
    /// read in the sidebar; only a home or a volume that is not here at all
    /// says the session happened somewhere else.
    static func sessionFolderIsHere(_ cwd: String) -> Bool {
        let parts = URL(fileURLWithPath: cwd).standardizedFileURL.pathComponents
        guard cwd.hasPrefix("/"), parts.count > 1 else { return true }
        let depth = ["Users", "Volumes"].contains(parts[1]) ? 3 : 2
        let place = NSString.path(withComponents: Array(parts.prefix(depth)))
        var isDirectory: ObjCBool = false
        return fm.fileExists(atPath: place, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Whether a transcript still needs a record written for it.
    static func sessionFiling(facts: SessionFacts?,
                              recorded: Set<String>,
                              withdrawn: Set<String>,
                              deletions: [Double],
                              lastWrite: Date,
                              ownerProfile: URL?,
                              ownerIsRunning: Bool = true,
                              folderIsHere: Bool = true,
                              now: Date,
                              quietWindow: TimeInterval) -> SessionFiling {
        guard let facts else { return .notADesktopSession }
        guard folderIsHere else { return .folderElsewhere }
        guard !recorded.contains(facts.cliSessionId) else { return .alreadyRecorded }
        guard !withdrawn.contains(facts.cliSessionId) else { return .withdrawn }

        // A marker naming a record Claude wrote names it by an id no transcript
        // carries, so the only trace of which session went is timing: the one
        // that had just gone quiet is the one that was on screen when the
        // delete was pressed. A session still being written grows past the
        // window and files later, so this can only hold back one whose final
        // line fell inside it.
        //
        // Only those markers reach here. `deletions` used to carry every marker
        // on the machine, including the ones this app can read outright by
        // name, and they accumulate and are never pruned — so one deletion went
        // on suppressing whatever else had happened to go quiet in the minute
        // before it, for as long as the marker existed. The caller keeps back
        // any marker naming a session it has a transcript for; those are read
        // by name below, which needs no guessing at all.
        if deletions.contains(where: { facts.lastActivityAt > $0 - 60_000 && facts.lastActivityAt <= $0 }) {
            return .withdrawn
        }

        // The wait is for one thing only: the Claude signed into the owner's
        // account writing the record itself, which it does within a second of
        // a session opening. No such Claude running is nobody about to write
        // it, and waiting then is waiting for something that is not coming —
        // which is what made closing a chat and reaching straight for the
        // other profile the one move guaranteed to miss it, every time, since
        // a sidebar is built once at launch and that launch is the press.
        if ownerIsRunning {
            guard now.timeIntervalSince(lastWrite) >= quietWindow else { return .tooRecent }
        }
        guard ownerProfile != nil else { return .noOwnerProfile }
        return .file
    }

    /// What a pass does with a record that already exists on disk.
    enum SessionUpdate: Equatable {
        /// Nothing to do: the record is not one this app wrote, or it already
        /// says what the transcript says.
        case leave
        /// The transcript has moved past the record, which still holds what
        /// this app last wrote — so the record is brought up to date.
        case refresh
        /// Something else has rewritten the record — Claude's own hand,
        /// always richer than a parsed transcript — and this app never
        /// touches it again.
        case takenOver
    }

    /// Whether a record this app filed gets rewritten as its transcript moves
    /// on. A record only stays this app's while it holds byte for byte what
    /// the last pass wrote there: Claude Desktop rewrites the records of the
    /// sessions it takes over — measured coming down over a filed record
    /// within seconds of the session being opened in the owner's window —
    /// and flattening one of those back into a parsed version would throw
    /// away everything a transcript cannot recover.
    ///
    /// A record still in the shape an earlier version filed is this app's as
    /// surely as one in today's, and is rewritten whether or not its transcript
    /// moved: that shape skipped every browser permission check, and leaving it
    /// until the session happened to move again would leave it there for good.
    static func sessionUpdateDecision(authored: SessionFacts?,
                                      facts: SessionFacts,
                                      diskMatchesAuthored: Bool,
                                      diskInOlderShape: Bool = false) -> SessionUpdate {
        guard let authored else { return .leave }
        if diskInOlderShape { return .refresh }
        guard authored != facts else { return .leave }
        return diskMatchesAuthored ? .refresh : .takenOver
    }

    /// Whether a record may be written into an organisation folder.
    ///
    /// A folder this pass could not read is not a folder with nothing in it.
    /// It is stashed behind a graft, or waiting on a permission, or gone for
    /// the moment while Claude renames something over it — and from outside,
    /// every session it holds looks like a session nobody ever filed. Writing
    /// those records again gives the profile a second copy of a history it
    /// already has, and a record written fresh says `isArchived: false`, so a
    /// chat put out of sight by hand comes back into the sidebar. Reported as
    /// archived conversations unarchiving themselves, and reproduced by
    /// stashing one organization folder and running a single pass: four
    /// sessions refiled, the folder rebuilt over the top of the stash, and
    /// the archived one back with its flag cleared.
    ///
    /// A folder that is simply not there yet is a different thing and is
    /// filed into, since that is how a profile gets its first record — unless
    /// this app stashed it itself, which is the one absence it can recognise.
    ///
    /// The absence has to be asked about all the way up. A cross-account graft
    /// stashes the organization folder and leaves a sibling beside it; two
    /// profiles on one account stash the whole store, and then there is no
    /// sibling to find because there is no folder left to stand next to. Asking
    /// only about the sibling caught the first shape and waved the second one
    /// through, so a same-account graft was followed by the sweep rebuilding
    /// `<account>/<org>` inside the emptied store and filing the whole history
    /// into it — every chat a second time, none of them archived, and the real
    /// store orphaned in the stash. `isStashedAway` is both shapes.
    static func mayFileRecords(inOrganisation dir: URL, storesRead: Set<String>) -> Bool {
        guard exists(dir) else { return !isStashedAway(dir) }
        return storesRead.contains(dir.resolvingSymlinksInPath().path)
    }

    /// The profile a session's owner account lives on now. Accounts move
    /// between profiles — a migration, a sign-in — so it is asked for
    /// rather than assumed; the profile holding the account is where the
    /// record belongs, and where every profile grafted onto it reads.
    static func ownerProfile(for facts: SessionFacts, among profiles: [URL]) -> URL? {
        var seen: Set<String> = []
        for profile in profiles {
            guard seen.insert(profile.resolvingSymlinksInPath().path).inserted else { continue }
            if account(of: profile) == facts.ownerAccount { return profile }
        }
        return nil
    }

    /// Writes a record for every session whose transcript survived without
    /// one, keeps the ones it wrote current while their transcripts move,
    /// and hands back what it filed so the caller can say so.
    ///
    /// A Claude Desktop signed into one account will not write the record
    /// for a session owned by another, and the command line keeps one login
    /// for the whole machine — so every session started from a grafted
    /// profile has been closing without a record and vanishing from every
    /// sidebar while its transcript sat whole on disk. Filing the record
    /// where the owner's account lives puts it back in front of the session
    /// and everything grafted onto it; deleting it from a sidebar is
    /// remembered, so a recovery is a one-way thing nobody has to hold down.
    ///
    /// A session is held back until its transcript has been quiet for
    /// `quietWindow`, a minute by default. The owner's own window writes its
    /// record within moments of a session opening — measured at about a
    /// second — so a minute is far more than that wait needs, and anything
    /// still moving gets kept current by a later pass rather than frozen at
    /// the first write.
    ///
    /// `filingInto` is what the caller knows about; every profile with a chat
    /// store is added to it, because a launcher knows its own shortcut and
    /// its source and nothing else, and the account that owns a session may
    /// be sitting on neither.
    @discardableResult
    static func fileMissingSessionRecords(filingInto profiles: [URL],
                                          now: Date = Date(),
                                          quietWindow: TimeInterval = 60) -> [SessionFacts] {
        guard enterStateLock() else { return [] }
        defer { leaveStateLock() }
        guard var state = readableSessionRecordState() else { return [] }
        let contents = sessionStoreContents()
        let candidates = recordFilingProfiles(named: profiles)
        Diagnostics.note("sweep.begin", [
            "storesRead": contents.stores.count,
            "recordsSeen": contents.records.count,
            "deletionMarkers": contents.deleted.count,
            "filingInto": candidates.map(\.lastPathComponent),
            "remembered": state.records.count,
            "vanishedLastPass": state.vanished.count,
        ])

        let recorded = Set(contents.records.keys)
        var withdrawn = Set(state.withdrawn)
        let withdrawnBefore = withdrawn.count
        let vanished = Set(state.vanished)
        var missing: Set<String> = []
        // Sessions whose record is remembered in a store this pass never got
        // into. They are not gone and they are not missing; they are out of
        // sight, and the record still sitting there is the one the profile
        // reads — archived, renamed, whatever has been done to it since.
        var outOfSight: Set<String> = []
        // Named rather than counted, because which store went quiet is the
        // whole diagnosis and a number says nothing.
        var stashedStores: Set<String> = []
        var unreadStores: Set<String> = []
        // Sessions remembered at a folder that has stopped existing, which is
        // a pair to drop rather than a fact to act on.
        var forgotten: Set<String> = []
        var goneStores: Set<String> = []

        // A record gone from a store this pass did read was deleted by hand,
        // and two things have to hold before a pass will say so.
        //
        // The store has to have been read. Every directory in the walk is
        // taken with a `try?`, so a profile merely out of sight — stashed
        // behind a graft, deleted, waiting on a permission — comes back
        // holding nothing, and reading that as a sidebar emptied by hand
        // withdrew every session it held. Graft stashes organization folders
        // itself, which made its own graft the surest way to do it.
        //
        // And the record has to be missing twice over. Claude re-files a
        // session under a new record name as it goes — one was seen holding a
        // session that had been filed under a different name an hour before —
        // so there is a moment when the old name is gone and the new one is
        // not yet there. A pass landing in it reads a deletion. Withdrawing
        // is forever; being sure of it costs one more pass.
        //
        // The same reading has to hold on the way in. A store that was not
        // read tells a pass nothing about what is in it, so the sessions it
        // holds are left exactly as they are — neither withdrawn, which was
        // already the rule, nor filed all over again, which was not.
        var storeAnswers: [String: (stashed: Bool, present: Bool)] = [:]
        func answers(for store: String) -> (stashed: Bool, present: Bool) {
            if let known = storeAnswers[store] { return known }
            let url = URL(fileURLWithPath: store)
            let answer = (stashed: isStashedAway(url), present: exists(url))
            storeAnswers[store] = answer
            return answer
        }

        for (session, store) in state.records where store.hasPrefix("/") {
            // A store with a stash beside it is one this app emptied itself. A
            // mirror's first pass moves the profile's own chats to the hidden
            // sibling and leaves a real, readable, empty folder behind, so the
            // store is read, is found holding nothing, and reads exactly like a
            // sidebar someone cleared by hand. `mayFileRecords` already asks
            // this on the way in and it has to be asked on the way out too:
            // withdrawing is forever, and this is how 150 sessions across two
            // profiles were withdrawn in a single pass.
            //
            // A record this pass can see is not one of those, whatever sits
            // beside its folder. Every mirrored folder has a stash beside it,
            // so a record the sweep filed there was out of sight from the next
            // pass on, and kept the title and the last activity it was filed
            // with for as long as the graft lasted.
            // A torn sibling hides absences, not a readable record that needs refreshing.
            guard !recorded.contains(session) else { continue }
            guard !answers(for: store).stashed else {
                outOfSight.insert(session)
                stashedStores.insert(store)
                continue
            }
            // A folder that is not there, with nothing stashed anywhere above
            // it to say this app put it away, is a folder nobody writes to any
            // more: the profile was deleted, or signing in again moved
            // <account>/<org> out from under the pair. Remembering it leaves
            // the session out of sight on every pass from here on, so it is
            // never filed anywhere again — the transcript whole on disk and the
            // chat in nobody's sidebar, with no finding naming it because the
            // folder it names cannot be reported on. `forgetStalePairs` makes
            // the same call for a mirror, and for the same reason: forgetting
            // is what lets the session look new and land where the account
            // lives now.
            guard answers(for: store).present else {
                forgotten.insert(session)
                goneStores.insert(store)
                Diagnostics.note("sweep.forget", [
                    "session": session, "store": store,
                    "because": "the folder is gone and nothing here stashed it",
                ])
                continue
            }
            guard contents.stores.contains(store) else {
                outOfSight.insert(session)
                unreadStores.insert(store)
                continue
            }
            if vanished.contains(session) {
                withdrawn.insert(session)
                state.authored.removeValue(forKey: session)
                Diagnostics.note("sweep.withdraw", [
                    "session": session, "store": store, "because": "missing from a store read twice",
                ])
            } else {
                missing.insert(session)
            }
        }

        // Where a record was is remembered until it is seen again or given up
        // on, which is what leaves the next pass something to agree with. A
        // state file written before records were remembered by directory named
        // the file instead; those entries go on sight, since every record
        // still on disk is learned again right here.
        var remembered = state.records
            .filter { $0.value.hasPrefix("/") && !forgotten.contains($0.key) }
        for (session, store) in contents.records { remembered[session] = store }
        for session in withdrawn { remembered.removeValue(forKey: session) }
        state.records = remembered
        state.vanished = missing.sorted()

        var filed: [SessionFacts] = []
        var visited: Set<String> = []
        // One `pgrep` per profile per pass, not one per transcript.
        var runningProfiles: [String: Bool] = [:]
        func running(_ profile: URL) -> Bool {
            if let known = runningProfiles[profile.path] { return known }
            let answer = isRunning(profile: profile)
            runningProfiles[profile.path] = answer
            return answer
        }
        guard let projects = try? fm.contentsOfDirectory(atPath: claudeProjects.path) else {
            state.withdrawn = withdrawn.sorted()
            saveSessionRecordState(state)
            Diagnostics.note("sweep.end", ["filed": 0, "because": "no transcripts to read"])
            return filed
        }

        let transcripts: [(dir: URL, names: [String])] = projects.map { project in
            let dir = claudeProjects.appending(path: project)
            let names = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { $0.hasSuffix(".jsonl") }
            return (dir, names)
        }

        // Markers this app cannot read by name, which are the only ones worth
        // guessing about. A marker naming a session with a transcript is
        // matched outright further down.
        let named = Set(transcripts.flatMap { $0.names }
            .map { String($0.dropLast(".jsonl".count)) })
        let guessableDeletions = contents.deletions
            .filter { !named.contains($0.key) }
            .map(\.value)

        // Every session on this machine is stamped with one of a handful of
        // accounts, and answering this reads a config.json per candidate.
        var owners: [String: URL?] = [:]
        func owner(of facts: SessionFacts) -> URL? {
            if let known = owners[facts.ownerAccount] { return known }
            let answer = ownerProfile(for: facts, among: candidates)
            owners[facts.ownerAccount] = answer
            return answer
        }

        // Read in full before anything is filed, because whether a session
        // is a copy of another depends on every other session there is.
        var readings: [(facts: SessionFacts, trace: ConversationTrace, lastWrite: Date)] = []
        for (dir, names) in transcripts {
            for name in names {
                let transcript = dir.appending(path: name)
                visited.insert(transcript.path)
                let attributes = try? fm.attributesOfItem(atPath: transcript.path)
                let lastWrite = attributes?[.modificationDate] as? Date ?? .distantPast
                let reading = transcriptReading(at: transcript,
                                                cliSessionId: String(name.dropLast(".jsonl".count)))
                guard let facts = reading.facts else { continue }
                readings.append((facts, reading.trace, lastWrite))
            }
        }
        // Learned while both records of a fork stand, because the pass this
        // matters to is one where neither does: a profile deleted, or a
        // sign-in moving its folder, and every session in it filed again from
        // its transcript alone. Judged that way the original is a copy its
        // fork carried on, and only the fork would have come back.
        state.forks.merge(contents.forks) { $1 }
        let present = Set(readings.map(\.facts.cliSessionId))
        state.forks = state.forks.filter { present.contains($0.key) || present.contains($0.value) }
        let copies = resumedCopies(readings.map { ($0.facts, $0.trace) }, forks: state.forks)
        var copiesHeldBack = 0

        for (facts, _, lastWrite) in readings {
            // A session opened and closed with nothing said in it never
            // had a conversation to lose; listing it would put an empty
            // chat in front of every sidebar for the asking.
            guard facts.prompts > 0 else { continue }
            // The records this app files are named for their session, so
            // a marker naming one names the session outright. Nothing to
            // infer, and nothing for an unreadable store to confuse.
            // Markers are never pruned, so the one that withdrew a session
            // is still there on every pass after; reading it as news put a
            // withdrawal in the log for one session on each of 54 passes
            // when nothing had been done to it since October.
            if contents.deleted.contains(facts.cliSessionId),
               !withdrawn.contains(facts.cliSessionId) {
                withdrawn.insert(facts.cliSessionId)
                state.authored.removeValue(forKey: facts.cliSessionId)
                Diagnostics.note("sweep.withdraw", [
                    "session": facts.cliSessionId, "because": "a deletion marker names it",
                ])
            }
            guard !withdrawn.contains(facts.cliSessionId) else { continue }
            // A record that went missing this very pass is a question the
            // next pass answers. Filing one now would answer it wrong:
            // the record comes back under this app's name, the pass after
            // finds it there, and a chat taken out of a sidebar is quietly
            // put back by the thing that was meant to notice it going.
            guard !missing.contains(facts.cliSessionId) else { continue }
            // And a record in a store this pass could not open is a
            // record, not an absence. The session is listed already; the
            // pass just cannot see it from here.
            guard !outOfSight.contains(facts.cliSessionId) else { continue }
            // A conversation that carried on under a new command line
            // session is one the sidebar lists under the id it carried on
            // as. Its earlier transcript keeps sitting there with nobody's
            // record naming it, so filing it puts the same conversation in
            // the sidebar a second time — with the same title, the same
            // folder, and none of what was done to the first, archiving
            // included.
            guard !contents.superseded.contains(facts.cliSessionId) else { continue }
            let owner = owner(of: facts)

            if recorded.contains(facts.cliSessionId) {
                // A record on disk that this app did not write belongs
                // to whoever did. One still holding byte for byte what a
                // pass filed here is this app's to keep current, and the
                // transcript moving on past it is the moment to do so.
                if let owner, let authored = state.authored[facts.cliSessionId] {
                    let shape = recordOnDisk(matches: authored, at: recordFile(for: facts, in: owner))
                    switch sessionUpdateDecision(authored: authored,
                                                 facts: facts,
                                                 diskMatchesAuthored: shape.current,
                                                 diskInOlderShape: shape.older) {
                    case .leave:
                        break
                    case .takenOver:
                        state.authored.removeValue(forKey: facts.cliSessionId)
                    case .refresh:
                        if rewriteSessionRecord(for: facts, into: owner) {
                            state.authored[facts.cliSessionId] = facts
                        }
                    }
                }
                continue
            }

            // A conversation edited or resumed in the desktop goes on in
            // a new command line session, and the one it left behind has
            // nothing a record names it by. See `resumedCopies`.
            if copies.contains(facts.cliSessionId) {
                copiesHeldBack += 1
                continue
            }

            guard let owner,
                  case .file = sessionFiling(facts: facts,
                                             recorded: recorded,
                                             withdrawn: withdrawn,
                                             deletions: guessableDeletions,
                                             lastWrite: lastWrite,
                                             ownerProfile: owner,
                                             ownerIsRunning: running(owner),
                                             folderIsHere: sessionFolderIsHere(facts.cwd),
                                             now: now,
                                             quietWindow: quietWindow)
            else { continue }

            // Nothing above knows what the store the record is headed for
            // looked like, only what this session's own history says. A
            // profile with its store stashed away has no sessions on
            // record at all as far as a walk can tell, and a first pass
            // has nothing remembered to contradict it.
            let destination = recordFile(for: facts, in: owner).deletingLastPathComponent()
            guard mayFileRecords(inOrganisation: destination,
                                 storesRead: contents.stores) else {
                Diagnostics.note("sweep.refused", [
                    "session": facts.cliSessionId,
                    "destination": destination.path,
                    "because": exists(destination)
                        ? "the folder is there but this pass never read it"
                        : "this app stashed the folder itself",
                ])
                continue
            }

            if writeSessionRecord(for: facts, into: owner) {
                Diagnostics.note("sweep.file", [
                    "session": facts.cliSessionId,
                    "owner": facts.ownerAccount,
                    "into": owner.lastPathComponent,
                    // No title. The session id names it already, and the log
                    // is what a bug report asks to have pasted in.
                    "cwd": facts.cwd,
                ])
                filed.append(facts)
                state.records[facts.cliSessionId] = destination.path
                state.authored[facts.cliSessionId] = facts
            }
        }

        state.withdrawn = withdrawn.sorted()
        // The loop above withdrew every session a marker names, which happens
        // after the record memory was squared up — so without this those keep
        // an entry naming a folder their record has already gone from, and the
        // two passes it then takes to rediscover them as missing inflate the
        // very counts a diagnosis is read off.
        for session in withdrawn { state.records.removeValue(forKey: session) }
        saveSessionRecordState(state)
        Diagnostics.note("sweep.end", [
            "filed": filed.count,
            // Every other count here is this pass's, and a running total
            // under the same kind of name read as five withdrawals a pass.
            "withdrawn": withdrawn.count - withdrawnBefore,
            "withdrawnInAll": withdrawn.count,
            "missingThisPass": missing.count,
            "outOfSight": outOfSight.count,
            "forgotten": forgotten.count,
            "storesStashed": stashedStores.sorted(),
            "storesUnread": unreadStores.sorted(),
            "storesGone": goneStores.sorted(),
            "resumedCopies": copiesHeldBack,
            "forksKnown": state.forks.count,
        ])
        saveTranscriptCache(visited: visited)
        return filed
    }

    private static func transcriptReading(at url: URL,
                                          cliSessionId: String) -> (facts: SessionFacts?, trace: ConversationTrace) {
        let attributes = try? fm.attributesOfItem(atPath: url.path)
        let stamp = (attributes?[.modificationDate] as? Date ?? .distantPast).timeIntervalSince1970
        let size = (attributes?[.size] as? Int) ?? 0

        transcriptCacheLock.lock()
        loadTranscriptCache()
        if let cached = transcriptCache[url.path], cached.modified == stamp, cached.size == size,
           cached.reading == transcriptReadingVersion, let trace = cached.trace {
            transcriptCacheLock.unlock()
            return (cached.facts, trace)
        }
        transcriptCacheLock.unlock()

        let reading = readTranscript(at: url, cliSessionId: cliSessionId)
        transcriptCacheLock.lock()
        transcriptCache[url.path] = CachedTranscript(modified: stamp, size: size,
                                                     facts: reading.facts, trace: reading.trace,
                                                     reading: transcriptReadingVersion)
        transcriptCacheDirty = true
        transcriptCacheLock.unlock()
        return reading
    }

    /// The bytes a set of facts files as a record. Written with sorted keys
    /// and no formatting, so the same facts always produce the same bytes —
    /// which is how a later pass tells a record still its own from one that
    /// something else has rewritten.
    private static func sessionRecordData(for facts: SessionFacts) -> Data? {
        try? JSONSerialization.data(withJSONObject: sessionRecord(for: facts),
                                    options: [.sortedKeys])
    }

    /// Where a session's record lives, resolved through any graft link on
    /// the way, because where a link points is where both windows read.
    private static func recordFile(for facts: SessionFacts, in profile: URL) -> URL {
        profile
            .appending(path: "claude-code-sessions")
            .appending(path: facts.ownerAccount)
            .appending(path: facts.ownerOrganization)
            .resolvingSymlinksInPath()
            .appending(path: "local_\(facts.cliSessionId).json")
    }

    /// The bytes versions up to 2.0.0 filed for the same facts, which said to
    /// skip every browser permission check. Kept only so a record still in
    /// that shape is known to be this app's, and rewritten without it.
    private static func olderSessionRecordData(for facts: SessionFacts) -> Data? {
        var record = sessionRecord(for: facts)
        record["chromePermissionMode"] = "skip_all_permission_checks"
        return try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
    }

    /// Whether the record on disk is still the one this app wrote, today or
    /// in the shape an earlier version wrote it. Claude writes its own shape
    /// over a record it takes an interest in, so this is the line between
    /// keeping a record current and flattening one.
    private static func recordOnDisk(matches facts: SessionFacts,
                                     at file: URL) -> (current: Bool, older: Bool) {
        guard let onDisk = try? Data(contentsOf: file) else { return (false, false) }
        return (onDisk == sessionRecordData(for: facts),
                onDisk == olderSessionRecordData(for: facts))
    }

    /// Puts one record where the session's owner will list it.
    static func writeSessionRecord(for facts: SessionFacts, into profile: URL) -> Bool {
        let file = recordFile(for: facts, in: profile)
        guard !exists(file), let data = sessionRecordData(for: facts) else { return false }
        do {
            try fm.createDirectory(at: file.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Brings a record this app owns up to date with its transcript. The
    /// caller has already established that the record on disk is the one
    /// this app wrote; nothing else may be overwritten with a parsed version.
    static func rewriteSessionRecord(for facts: SessionFacts, into profile: URL) -> Bool {
        let file = recordFile(for: facts, in: profile)
        guard let data = sessionRecordData(for: facts) else { return false }
        do {
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Mirrored chat folders

    /// A stable digest of a record's bytes.
    ///
    /// Stable across processes, which `hashValue` is not: the launcher and the
    /// app both have to agree on whether a file has moved since the last pass,
    /// and they are different processes every time.
    static func digest(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { bytes in
            for byte in bytes {
                hash ^= UInt64(byte)
                hash = hash &* 0x100_0000_01b3
            }
        }
        return String(hash, radix: 16)
    }

    /// What both sides of a mirrored pair agreed on last time, so a later pass
    /// can tell a record somebody edited from one somebody deleted. Without a
    /// baseline the two look identical: a name on one side and not the other.
    struct MirrorState: Codable, Equatable {
        /// Pair of folders, then record name, then the digest both held.
        var pairs: [String: [String: String]] = [:]
        var retiring: [String]?

        init(pairs: [String: [String: String]] = [:]) { self.pairs = pairs }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if container.contains(.pairs) {
                pairs = try container.decode([String: [String: String]].self, forKey: .pairs)
            }
            // A handover interrupted during cleanup must retry without treating missing copies as deletions.
            if container.contains(.retiring) {
                for key in try container.decode([String].self, forKey: .retiring) {
                    guard Graft.pairHalves(key) != nil, pairs[key] == nil else {
                        throw DecodingError.dataCorruptedError(forKey: .retiring, in: container,
                                                               debugDescription: "Invalid retiring mirror pair")
                    }
                    pairs[key] = [:]
                }
            }
        }
    }

    static var mirrorStateFile: URL {
        applicationSupport.appending(path: "ClaudeGraft/mirrored-chats.json")
    }

    static func readableMirrorState() -> MirrorState? {
        readState(at: mirrorStateFile, empty: MirrorState())
    }

    @discardableResult
    static func saveMirrorState(_ state: MirrorState) -> Bool {
        do {
            let data = try JSONEncoder().encode(state)
            try fm.createDirectory(at: mirrorStateFile.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try data.write(to: mirrorStateFile, options: .atomic)
        } catch {
            Diagnostics.note("mirror.save-failed", ["error": error.localizedDescription])
            return false
        }
        forgetUnusedBaselines(in: state)
        return true
    }

    private static func forgetUnusedBaselines(in state: MirrorState) {
        let keys = Set(state.pairs.keys)
        SidebarSync.forgetPairs(except: keys)
        forgetRecordBaselines(except: keys)
    }

    // MARK: The state lock

    /// One pass at a time over `mirrored-chats.json` and `session-records.json`,
    /// across every process that writes them.
    ///
    /// Graft's own sweep and each shortcut's launcher are separate processes,
    /// and both read a state file, work for a while and write it back. An
    /// atomic write keeps the file whole but not the other pass's work: two
    /// launchers clicked together, or one clicked while the dropdown's sweep
    /// was running, each wrote the state it had read, and whichever finished
    /// second put back a baseline from before the other's copies. A baseline
    /// that no longer says what the filesystem did reads the next pass's
    /// copies as deletions.
    ///
    /// Reentrant within a process, since a pass holding it calls functions
    /// that take it themselves. Never taken inside `SidebarSync.withLaunchLock`
    /// on the way to it: `launch` takes that one after this is let go, so
    /// nothing holds the two in opposite orders.
    @discardableResult
    static func withStateLock<T>(_ work: () -> T) -> T? {
        guard enterStateLock() else { return nil }
        defer { leaveStateLock() }
        return work()
    }

    /// A busy pass can postpone a sync, but it must not prevent a Claude from opening.
    static var stateLockPatience: TimeInterval = 20

    private static let stateLockLocal = NSRecursiveLock()
    private static var stateLockDepth = 0
    private static var stateLockDescriptor: Int32 = -1

    static var stateLockFile: URL { applicationSupport.appending(path: "ClaudeGraft/state.lock") }

    enum StateLockError: LocalizedError {
        case unavailable
        case unreadableMirrors
        case unwritableMirrors
        case restoreMirrors(URL)
        var errorDescription: String? {
            switch self {
            case .unavailable:
                return L10n.text("Graft could not lock the shared chat data. Try again in a moment.")
            case .unreadableMirrors:
                return L10n.text("Graft could not read mirrored-chats.json. No changes were made.")
            case .unwritableMirrors:
                return L10n.format("Graft could not save %@. Check the folder and try again.", mirrorStateFile.lastPathComponent)
            case .restoreMirrors(let backup):
                return L10n.format("Restore %@ as mirrored-chats.json and reopen Graft before changing profiles.", backup.path)
            }
        }
    }

    static func enterStateLock(waiting: Bool = true) -> Bool {
        let deadline = Date().addingTimeInterval(stateLockPatience)
        guard stateLockLocal.try() || (waiting && stateLockLocal.lock(before: deadline)) else {
            Diagnostics.note("state-lock.busy")
            return false
        }
        // Only the outermost hold takes the file. flock belongs to the open
        // file, so a second descriptor from a nested hold would wait on the
        // first one forever.
        if stateLockDepth > 0 {
            stateLockDepth += 1
            return true
        }
        try? fm.createDirectory(at: stateLockFile.deletingLastPathComponent(),
                                withIntermediateDirectories: true)
        let fd = Darwin.open(stateLockFile.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            Diagnostics.note("state-lock.unavailable", ["errno": Int(errno)])
            stateLockLocal.unlock()
            return false
        }
        // Tried at once first, so the usual case — nobody else in a pass —
        // costs one system call and no wait.
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let failure = errno
            guard waiting, failure == EWOULDBLOCK || failure == EINTR, Date() < deadline else {
                Diagnostics.note("state-lock.gave-up", ["errno": Int(failure)])
                Darwin.close(fd)
                stateLockLocal.unlock()
                return false
            }
            usleep(20_000)
        }
        stateLockDescriptor = fd
        stateLockDepth = 1
        return true
    }

    static func leaveStateLock() {
        stateLockDepth -= 1
        if stateLockDepth == 0, stateLockDescriptor >= 0 {
            _ = flock(stateLockDescriptor, LOCK_UN)
            Darwin.close(stateLockDescriptor)
            stateLockDescriptor = -1
        }
        stateLockLocal.unlock()
    }

    /// A byte no path can contain, so the two halves of a key always come
    /// back apart the way they went together.
    static let pairSeparator = "\u{0}"

    static func pairKey(_ one: URL, _ other: URL) -> String {
        one.resolvingSymlinksInPath().path + pairSeparator + other.resolvingSymlinksInPath().path
    }

    /// The two halves of a key, in the roles they were written in.
    ///
    /// A pair is always written with the borrowing folder first, because
    /// `mirrorChatFolders` is only ever called with the profile's own folder
    /// ahead of the one it is borrowing from. That order is the only record of
    /// which side is which: after a merge both folders hold the same bytes,
    /// and nothing on disk tells a lender from a borrower.
    static func pairHalves(_ key: String) -> (borrower: String, source: String)? {
        let halves = key.components(separatedBy: pairSeparator)
        guard halves.count == 2, halves.allSatisfy({ $0.hasPrefix("/") }) else { return nil }
        return (borrower: halves[0], source: halves[1])
    }

    /// The two folders a key names, or nil for anything that is not one.
    static func pairFolders(_ key: String) -> (one: URL, other: URL)? {
        guard let halves = pairHalves(key) else { return nil }
        // Keys already contain resolved paths. A missing organization is allowed, but
        // rebuilding it through a redirected account would write into another profile.
        func unchanged(_ folder: URL) -> Bool {
            let store = folder.deletingLastPathComponent().deletingLastPathComponent()
            if chatStores.contains(store.lastPathComponent), !hasProfileParent(store.deletingLastPathComponent()) {
                return false
            }
            var parent = folder
            var info = stat()
            while lstat(parent.path, &info) != 0 {
                guard errno == ENOENT, parent.path != "/" else { return false }
                parent.deleteLastPathComponent()
            }
            return !isSymlink(parent) && parent.resolvingSymlinksInPath().path == parent.path
        }
        let one = URL(fileURLWithPath: halves.borrower), other = URL(fileURLWithPath: halves.source)
        guard unchanged(one), unchanged(other) else { return nil }
        return (one, other)
    }

    /// Every pair with a half at or inside this folder, whichever half it is.
    /// For the cases where both roles are equally finished: a profile deleted,
    /// a shortcut deleted. Undoing a graft is not one of them.
    static func mirrorPairs(under folder: URL) -> [String] {
        mirrorPairs(matching: folder, borrowingHalfOnly: false) ?? []
    }

    /// Every pair this folder borrows through: the half its own Claude reads
    /// and writes, never the half it is lending to somebody else.
    ///
    /// Which is also the question "has mirroring been set up here before" —
    /// asked of the state file rather than of the stash, because a profile
    /// that had nothing to put away leaves no stash behind and would
    /// otherwise look new for ever, and looking new for ever means the pass
    /// after the first one stashes away everything the first one mirrored in.
    ///
    /// A source sits under a pair as surely as a borrower does, and every
    /// question a graft asks — is this a first pass, what should stop being
    /// mirrored, which copies come back out — is about the borrowing half
    /// alone. Asked of `mirrorPairs(under:)` instead, opening the profile
    /// others borrow from ran that profile's own `ungraft` over their pairs:
    /// it took its folder to be the borrowed one, and since a lender has no
    /// stash to say what it owns, every record the merge had put there was
    /// removed. It then forgot the pairs, so the borrower's next launch read
    /// as a first pass and stashed the merge away. Both sidebars emptied, on
    /// every launch, for as long as the shortcut existed.
    static func mirrorPairs(borrowedBy folder: URL) -> [String]? {
        // A legacy store or organization link resolves to the lender, which can itself be a borrower.
        if isSymlink(folder) { return [] }
        return mirrorPairs(matching: folder, borrowingHalfOnly: true)
    }

    private static func mirrorPairs(matching folder: URL, borrowingHalfOnly: Bool,
                                    in state: MirrorState? = readableMirrorState()) -> [String]? {
        guard let state else { return nil }
        // Removing a shortcut whose folder became a link must not retire the target's pairs.
        let path = folder.deletingLastPathComponent().resolvingSymlinksInPath()
            .appending(path: folder.lastPathComponent).path
        return state.pairs.keys.filter { key in
            guard let roles = pairHalves(key) else { return false }
            let sides = borrowingHalfOnly ? [roles.borrower] : [roles.borrower, roles.source]
            return sides.contains { $0 == path || $0.hasPrefix(path + "/") }
        }.sorted()
    }

    /// What one pass makes of one name held by two mirrored folders.
    enum MirrorAction: Equatable {
        case nothing
        /// One side holds the newer copy; the other gets it.
        case copyToOther
        case copyToOne
        /// It was there last time and is gone from the other side now, which
        /// is a deletion to carry across rather than a copy to undo.
        case removeFromOne
        case removeFromOther
        /// Both sides moved since the last pass. Nothing here can say which
        /// is wanted, so the caller settles it on what the records say about
        /// themselves.
        case conflict
    }

    /// Which way one record moves.
    ///
    /// The baseline is what makes a missing file mean something. A name on one
    /// side and not the other is either a record just written or a record just
    /// deleted, and the two are the same on disk; the difference is only
    /// whether the last pass saw it on both. Getting this backwards deletes a
    /// new chat or resurrects a deleted one, so it is a function with no
    /// filesystem in it and the suite drives every branch.
    static func mirrorDecision(one: String?, other: String?, baseline: String?) -> MirrorAction {
        if one == other { return .nothing }
        if let one, other == nil {
            return baseline == nil ? .copyToOther : (baseline == one ? .removeFromOne : .conflict)
        }
        if let other, one == nil {
            return baseline == nil ? .copyToOne : (baseline == other ? .removeFromOther : .conflict)
        }
        if one == baseline { return .copyToOne }
        if other == baseline { return .copyToOther }
        return .conflict
    }

    /// Bring every pair this app has ever mirrored back into line.
    ///
    /// A shortcut being opened brings its own pair up to date on the way past,
    /// which covers the profile doing the borrowing and nobody else. The
    /// source is the case that matters and the case that misses: archive a
    /// chat in the borrowing profile, open the source, and the source is not
    /// the one running `apply` — so without this the change sits there and the
    /// sidebar it was meant for never sees it.
    ///
    /// The pairs are the keys of the state file. Every pass already writes
    /// down which two folders belong together, so there is nothing else to
    /// keep, and a launcher that knows only its own profile can still put
    /// everything in step.
    @discardableResult
    static func mirrorKnownPairs() -> Int {
        guard enterStateLock() else { return 0 }
        defer { leaveStateLock() }
        var moved = 0
        guard let keys = readableMirrorState()?.pairs.keys.sorted() else { return 0 }
        // Pairs that share a folder pass a change along one pair at a time. A
        // chat archived in the borrower whose pair comes last reaches the
        // source on this round and the borrowers listed before it only on the
        // next, so a launcher that stopped after one round opened its profile
        // a change behind. Round again until a round moves nothing; a change
        // never needs more rounds than there are pairs, and one more proves it.
        for _ in 0...keys.count {
            var round = 0
            for key in keys {
                // Recreating a missing lender would turn a postponed handover into a new source.
                guard let pair = pairFolders(key), isDirectory(pair.other) else { continue }
                round += mirrorChatFolders(pair.one, pair.other)
            }
            moved += round
            if round == 0 { break }
        }
        return moved
    }

    /// The names a mirror pass is responsible for. A sidebar is built out of
    /// records and the markers that say which have been deleted; everything
    /// else in an organization folder belongs to the profile that wrote it and
    /// is left where it is.
    static func isMirrored(_ name: String) -> Bool {
        (name.hasPrefix("local_") && name.hasSuffix(".json")) || name.hasPrefix("deleted_")
    }

    /// A chat's record, as opposed to a deletion marker, which has no inside.
    static func isRecordName(_ name: String) -> Bool {
        name.hasPrefix("local_") && name.hasSuffix(".json")
    }

    /// Claude identifies an unfiled chat by an origin under its own profile.
    /// Its actual cwd must stay shared so resuming still finds the transcript.
    private static func scratchRecord(_ data: Data) -> (record: [String: Any], cwd: URL, suffix: String)? {
        // Asked of every record on every pass, so one that cannot be unfiled is
        // never parsed. Neither Claude nor Graft escapes a letter or `-` in JSON.
        guard data.range(of: scratchKeyMark) != nil, data.range(of: scratchFolderMark) != nil else { return nil }
        guard let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              record["sessionId"] is String,
              record["sshConfig"] == nil, record["wslConfig"] == nil,
              let cwd = record["cwd"] as? String,
              let origin = record["originCwd"] as? String else { return nil }
        func suffix(_ path: String) -> String? {
            let components = path.split(separator: "/")
            guard path.hasPrefix("/"), components.count >= 5 else { return nil }
            let parts = components.suffix(5).map(String.init)
            guard parts.count == 5, parts[1] == "scratch-workspaces",
                  components.allSatisfy({ $0 != "." && $0 != ".." }),
                  parts[4].range(of: #"^scratch-\d{4}-\d{2}-\d{2}-[0-9a-f]{6}$"#,
                                 options: .regularExpression) != nil else { return nil }
            let parent = "/" + components.dropLast(5).joined(separator: "/")
            if parent != applicationSupport.standardizedFileURL.path {
                let profile = URL(fileURLWithPath: parent).appending(path: parts[0])
                guard customBase(for: profile) != nil else { return nil }
            }
            return parts.dropFirst(2).joined(separator: "/")
        }
        guard let relative = suffix(cwd), suffix(origin) == relative else { return nil }
        return (record, URL(fileURLWithPath: cwd), relative)
    }

    private static let scratchKeyMark = Data(#""originCwd""#.utf8)
    private static let scratchFolderMark = Data("scratch-workspaces".utf8)

    /// A local origin alias is not an edit to a shared conversation.
    private static func mirrorData(_ data: Data) -> Data {
        guard var scratch = scratchRecord(data) else { return data }
        scratch.record["originCwd"] = scratch.cwd.path
        return (try? JSONSerialization.data(withJSONObject: scratch.record, options: [.sortedKeys])) ?? data
    }

    private static func localScratchOrigin(_ data: Data, in folder: URL) -> Data {
        guard var scratch = scratchRecord(data) else { return data }
        let store = folder.deletingLastPathComponent().deletingLastPathComponent()
        guard store.lastPathComponent == "claude-code-sessions" else { return data }
        let profile = store.deletingLastPathComponent()
        guard hasProfileParent(profile) else { return data }
        let local = profile.appending(path: "scratch-workspaces").appending(path: scratch.suffix)
        guard scratch.record["originCwd"] as? String != local.path else { return data }
        do {
            if !samePath(local, scratch.cwd) {
                guard isDirectory(scratch.cwd) else { return data }
                if exists(local) {
                    guard samePath(local, scratch.cwd) else { return data }
                } else {
                    try fm.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.createSymbolicLink(at: local, withDestinationURL: scratch.cwd)
                }
            }
            scratch.record["originCwd"] = local.path
            return try JSONSerialization.data(withJSONObject: scratch.record, options: [.sortedKeys])
        } catch {
            Diagnostics.note("scratch.origin-failed", ["profile": profile.lastPathComponent,
                                                       "reason": error.localizedDescription])
            return data
        }
    }

    /// When a record says it last moved, for settling a name both sides have
    /// rewritten since the last pass. The file's own timestamp is the fallback,
    /// since a marker has no inside to read.
    private static func recordMoment(at url: URL) -> Double {
        if let value = (try? Data(contentsOf: url))
            .flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
            .flatMap({ $0["lastActivityAt"] as? Double }) { return value }
        return modified(url).timeIntervalSince1970 * 1000
    }

    // MARK: Field baselines

    /// Which half of a pair, in the order its key was written: the borrowing
    /// folder is `one`, the folder it borrows from is `other`.
    enum MirrorSide { case one, other }

    /// What a pass knows about one record beyond its whole-file digest.
    ///
    /// A whole-file digest can only say that both sides moved. It cannot say
    /// that one side archived the chat while the other only showed it, so the
    /// pass used to keep one whole record and drop the other — and showing a
    /// chat is enough for Claude to write its whole record back, so the old
    /// `isArchived` went straight back over the archive. A digest of every
    /// top-level field as it stood at the baseline lets the pass keep what
    /// each side changed instead.
    struct RecordBaseline: Equatable {
        /// The whole-file digest these fields were taken from. An entry whose
        /// digest is not the pair's baseline any more was left behind by a pass
        /// that kept no fields — a shortcut still on an older launcher — and is
        /// not trusted.
        var digest: String
        /// Each top-level field by a digest of its value. Nil for a file that
        /// is not a JSON object, such as a marker.
        var fields: [String: String]?
        /// `lastActivityAt` as both sides held it. Claude only ever moves it
        /// forward, so a side that comes back with an earlier one was written
        /// from a copy of the chat older than the baseline.
        var activity: Double? = nil
    }

    /// Kept beside the state file rather than in it. Field digests for a
    /// history of a couple of thousand chats run to a couple of megabytes a
    /// pair, and the state file is read and written by every pass over every
    /// pair; this one is read by its own pair's pass and written only when
    /// something moved.
    static var mirrorFieldsFolder: URL { applicationSupport.appending(path: "ClaudeGraft/mirror-fields") }

    static func mirrorFieldsFile(for key: String) -> URL {
        mirrorFieldsFolder.appending(path: digest(Data(key.utf8)) + ".json")
    }

    static func loadRecordBaselines(for key: String) -> [String: RecordBaseline] {
        guard let data = try? Data(contentsOf: mirrorFieldsFile(for: key)),
              let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              top["version"] as? Int == 1, top["pair"] as? String == key,
              let entries = top["records"] as? [String: [String: Any]]
        else { return [:] }
        var result: [String: RecordBaseline] = [:]
        for (name, entry) in entries {
            guard let digest = entry["d"] as? String else { continue }
            result[name] = RecordBaseline(digest: digest, fields: entry["f"] as? [String: String],
                                          activity: entry["a"] as? Double)
        }
        return result
    }

    static func saveRecordBaselines(_ records: [String: RecordBaseline], for key: String) {
        let file = mirrorFieldsFile(for: key)
        guard !records.isEmpty else { try? fm.removeItem(at: file); return }
        var entries: [String: Any] = [:]
        for (name, record) in records {
            var entry: [String: Any] = ["d": record.digest]
            if let fields = record.fields { entry["f"] = fields }
            if let activity = record.activity { entry["a"] = activity }
            entries[name] = entry
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: ["version": 1, "pair": key, "records": entries], options: [.sortedKeys])
        else { return }
        try? fm.createDirectory(at: mirrorFieldsFolder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// A pair that is no longer mirrored has no use for its fields, and one
    /// mirrored again later must start from what its two sides hold then.
    static func forgetRecordBaselines(except keys: Set<String>) {
        let wanted = Set(keys.map { mirrorFieldsFile(for: $0).lastPathComponent })
        for file in (try? fm.contentsOfDirectory(atPath: mirrorFieldsFolder.path)) ?? []
        where file.hasSuffix(".json") && !wanted.contains(file) {
            try? fm.removeItem(at: mirrorFieldsFolder.appending(path: file))
        }
    }

    static func recordObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func fieldDigest(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value,
                                                     options: [.sortedKeys, .fragmentsAllowed])
        else { return "unencodable" }
        return digest(data)
    }

    static func fieldDigests(of record: [String: Any]) -> [String: String] {
        record.mapValues(fieldDigest)
    }

    static func sameRecord(_ a: [String: Any], _ b: [String: Any]) -> Bool {
        let encode = { (r: [String: Any]) in try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]) }
        guard let x = encode(a), let y = encode(b) else { return false }
        return x == y
    }

    /// What a Claude is called where people see it: Claude's own profile by
    /// Claude's name, a shortcut by the name it was given in the window. Read
    /// from the list rather than `Shortcut`, which never reaches a launcher.
    static func claudeName(of profile: URL) -> String {
        if samePath(profile, mainProfile) { return "Claude" }
        if let data = try? Data(contentsOf: shortcutsFile),
           let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
           let entry = list.first(where: { ($0["folder"] as? String) == profile.lastPathComponent }),
           let name = entry["name"] as? String, !name.isEmpty {
            return name
        }
        return profile.lastPathComponent
    }

    /// A chat store folder is `<profile>/<store>/<account>/<organization>`.
    static func profile(ofChatFolder folder: URL) -> URL {
        folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// A split chat's title: what it was called, then the Claude that carried
    /// this half on. A half split again keeps the one mark.
    static func splitTitle(_ title: Any?, by claude: String) -> String {
        let mark = " (\(claude))"
        let base = (title as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? "Chat"
        return base.hasSuffix(mark) ? base : base + mark
    }

    struct FieldMerge {
        var record: [String: Any]
        /// Fields both sides changed, to different values.
        var contested: [String]
    }

    /// One record out of two that both moved since they last agreed, field by
    /// field.
    ///
    /// A field one side changed and the other did not takes the change,
    /// whichever side made it: an archive survives a glance on the other side,
    /// and so does an unarchive, which no rule about archived records winning
    /// could keep. Only a field both sides changed to different values is a
    /// contest. A time takes the later of the two, and an archive state the
    /// unarchived one; anything else is settled the way the whole record used
    /// to be, so `prefer` is the side whose record says it moved last and on a
    /// tie the borrower.
    ///
    /// `isArchived` alone is also read through what goes with it. Claude sets
    /// `resumedAt` when it unarchives a chat and when it brings a stopped one
    /// back to work in, which unarchives it too, so a side whose `resumedAt`
    /// moved has decided the archive state itself even when the flag came back
    /// to the value it started from: a Claude still showing a chat as archived
    /// after a pass wrote the unarchive underneath it, unarchiving it there,
    /// writes the same `false` the pass did.
    static func mergeRecordFields(one: [String: Any], other: [String: Any],
                                  base: [String: String], prefer: MirrorSide) -> FieldMerge {
        var merged: [String: Any] = [:]
        var contested: [String] = []
        func moved(_ record: [String: Any], _ key: String) -> Bool {
            record[key].map(fieldDigest) != base[key]
        }
        func decidedArchive(_ record: [String: Any]) -> Bool {
            moved(record, "isArchived") || moved(record, "resumedAt")
        }
        for key in Set(one.keys).union(other.keys).union(base.keys).sorted() {
            let a = one[key], b = other[key]
            let da = a.map(fieldDigest), db = b.map(fieldDigest)
            let movedOne = key == "isArchived" ? decidedArchive(one) : da != base[key]
            let movedOther = key == "isArchived" ? decidedArchive(other) : db != base[key]
            let pick: Any?
            if da == db {
                pick = a
            } else if !movedOne {
                pick = b
            } else if !movedOther {
                pick = a
            } else {
                contested.append(key)
                if key == "isArchived" {
                    // Archived on one side and brought back on the other: the
                    // chat stays out. An archive lost costs a click; a chat
                    // somebody was still using gone from view costs the chat.
                    pick = (a as? Bool) == true ? b : a
                } else if key.hasSuffix("At"), let x = a as? NSNumber, let y = b as? NSNumber,
                   CFGetTypeID(x) != CFBooleanGetTypeID(), CFGetTypeID(y) != CFBooleanGetTypeID() {
                    pick = x.doubleValue >= y.doubleValue ? a : b
                } else {
                    pick = prefer == .one ? a : b
                }
            }
            if let pick { merged[key] = pick }
        }
        return FieldMerge(record: merged, contested: contested)
    }

    /// Bring two organization folders into line, and remember what they agreed
    /// on so the next pass can read an absence.
    ///
    /// A folder that could not be read is not a folder with nothing in it —
    /// the same rule the session sweep learned — and here the cost of getting
    /// it wrong is worse than a duplicate: every record on the other side
    /// would look deleted. So a walk that fails on either side does nothing at
    /// all rather than half a sync.
    @discardableResult
    static func mirrorChatFolders(_ one: URL, _ other: URL) -> Int {
        // A pass parses the state file and the pair's fields, and a sweep runs
        // pass after pass on a queue that drains nothing until it ends.
        autoreleasepool { mirrorChatFoldersUnpooled(one, other) }
    }

    private static func mirrorChatFoldersUnpooled(_ one: URL, _ other: URL) -> Int {
        guard !samePath(one, other) else { return 0 }
        guard enterStateLock() else { return 0 }
        defer { leaveStateLock() }
        guard var state = readableMirrorState() else { return 0 }
        for folder in [one, other] where !exists(folder) {
            // Only the folder itself, never the path to it. A profile someone
            // deleted has no account directory left, and a pass whose whole
            // job is keeping two sidebars in step must not build a deleted
            // profile back up around a folder it wanted to write into.
            // Setting a graft up is `mirrorChatStores`, and it makes the path
            // there where it knows the profile is real.
            guard isDirectory(folder.deletingLastPathComponent()) else { return 0 }
            try? fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        guard let oneNames = try? fm.contentsOfDirectory(atPath: one.path),
              let otherNames = try? fm.contentsOfDirectory(atPath: other.path)
        else {
            Diagnostics.note("mirror.unread", ["one": one.path, "other": other.path])
            return 0
        }

        let key = pairKey(one, other)
        if state.pairs[key] == nil {
            // Without a recorded lender, a later switch could mistake the first copies for private chats.
            state.pairs[key] = [:]
            guard saveMirrorState(state) else { return 0 }
        }
        let stored = state.pairs[key] ?? [:]
        var baseline = stored
        let recordsAsLoaded = loadRecordBaselines(for: key)
        var records = recordsAsLoaded
        var moved = 0
        let hereNames = Set(oneNames.filter(isMirrored))
        let thereNames = Set(otherNames.filter(isMirrored))
        let names = hereNames.union(thereNames)

        // A side holding none of the names the baseline describes, while the
        // other still holds them, has not had its sidebar cleared one chat at a
        // time. It has been stashed, replaced, or emptied wholesale, and
        // carrying that across as deletions takes the other profile's history
        // with it. Seen for real: a sign-in moved where a mirror thought its own
        // folder was, `openForMirror` stashed the live set as though it were the
        // profile's own, and the next pass read 150 absences as 150 deletions
        // and removed every one of them from the profile they had been borrowed
        // from. Forgetting the baseline instead makes the survivors look new, so
        // the emptied side is filled again rather than the full one emptied.
        if !baseline.isEmpty {
            let described = Set(baseline.keys)
            let hereHasNone = hereNames.isDisjoint(with: described)
            let thereHasNone = thereNames.isDisjoint(with: described)
            if hereHasNone != thereHasNone { baseline = [:]; records = [:] }
        }
        // Forget names gone from both folders before a split can add a new name.
        baseline = baseline.filter { names.contains($0.key) }

        func read(_ folder: URL, _ name: String) -> (data: Data, digest: String)? {
            guard let data = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
            return (data, digest(mirrorData(data)))
        }
        func put(_ data: Data, _ folder: URL, _ name: String) -> Bool {
            (try? localScratchOrigin(data, in: folder).write(to: folder.appending(path: name), options: .atomic)) != nil
        }
        /// A removal that did not happen must not be written down as one. The
        /// baseline was dropped whether or not the file went, so a removal the
        /// filesystem refused left a name on one side, absent on the other,
        /// with no baseline — which is a new chat, and the next pass copied the
        /// deleted conversation straight back to the side it was deleted from.
        func drop(_ folder: URL, _ name: String) -> Bool {
            (try? fm.removeItem(at: folder.appending(path: name))) != nil
        }

        typealias Copy = (data: Data, digest: String)

        /// Both sides hold `copy` now.
        func settle(_ name: String, _ copy: Copy, known: RecordBaseline?) {
            baseline[name] = copy.digest
            if let known, known.digest == copy.digest, known.fields != nil {
                records[name] = known
            } else {
                let record = recordObject(mirrorData(copy.data))
                records[name] = RecordBaseline(digest: copy.digest,
                                               fields: record.map(fieldDigests(of:)),
                                               activity: (record?["lastActivityAt"] as? NSNumber)?.doubleValue)
            }
        }

        var running: [URL]?
        /// Both sides had a reply land since they last agreed: two Claudes
        /// carried the conversation on from one point, each into a transcript
        /// of its own, and no record can point at both. So the chat becomes
        /// two, the source's half under its name and the borrower's under a
        /// new one, each titled with the Claude that carried it on. Waits while
        /// either Claude is open: one never reads a record again once it holds
        /// it, and would write its own half back over the split. Returns false
        /// when the split is not this pass's to make.
        func split(_ name: String, borrowed: [String: Any], source: [String: Any]) -> Bool {
            running = running ?? runningClaudes()
            let profiles = [profile(ofChatFolder: one), profile(ofChatFolder: other)]
            if running!.contains(where: { open in profiles.contains { samePath($0, open) } }) {
                Diagnostics.note("mirror.diverged", ["record": name, "status": "waiting"])
                return true
            }
            let newName = "local_" + UUID().uuidString.lowercased()
            var kept = source, carried = borrowed
            kept["title"] = splitTitle(source["title"], by: claudeName(of: profiles[1]))
            carried["title"] = splitTitle(borrowed["title"], by: claudeName(of: profiles[0]))
            // An automatic title gives way to the next one Claude thinks of,
            // and the mark with it.
            kept["titleSource"] = "user"
            carried["titleSource"] = "user"
            carried["sessionId"] = newName
            let encode = { (record: [String: Any]) in
                try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
            }
            guard let keptData = encode(kept), let carriedData = encode(carried) else { return false }
            // The new half goes in first and comes out again if it cannot land
            // on both sides, so a failure leaves the two halves as they were
            // for the next pass rather than one side split and one not.
            let file = newName + ".json"
            let placed = [one, other].filter { put(carriedData, $0, file) }
            guard placed.count == 2 else {
                for folder in placed { _ = drop(folder, file) }
                return true
            }
            moved += 2
            settle(file, (carriedData, digest(mirrorData(carriedData))), known: nil)
            var landed = true
            for folder in [one, other] {
                if put(keptData, folder, name) { moved += 1 } else { landed = false }
            }
            if landed { settle(name, (keptData, digest(mirrorData(keptData))), known: nil) }
            Diagnostics.note("mirror.diverged", ["record": name, "split": file])
            return true
        }

        /// Both sides moved since they last agreed: keep what each changed.
        func merge(_ name: String, _ here: Copy, _ there: Copy, base known: RecordBaseline?) {
            // Read as `read` hashes them, a scratch chat's origin set back to
            // its cwd: each side's own alias is not a change to merge, and
            // `put` gives the side it lands in its alias again.
            let oneRecord = recordObject(mirrorData(here.data)), otherRecord = recordObject(mirrorData(there.data))
            // A side whose activity went back past the baseline was written by a
            // Claude that loaded the chat before the other side's last turn
            // reached it — a running one, writing back what it still had. Every
            // field it differs in is then as likely its old memory as its own
            // doing, so the record is settled whole, the way it always was: the
            // later activity wins, which is the side that is not out of date.
            func wentBack(_ record: [String: Any]?) -> Bool {
                guard let then = known?.activity,
                      let now = (record?["lastActivityAt"] as? NSNumber)?.doubleValue else { return false }
                return now < then
            }
            func progressed(_ record: [String: Any]) -> Bool {
                guard let then = known?.activity,
                      let now = (record["lastActivityAt"] as? NSNumber)?.doubleValue, now > then,
                      let reply = record["lastAssistantUuid"] else { return false }
                return fieldDigest(reply) != known?.fields?["lastAssistantUuid"]
            }
            if isRecordName(name), let oneRecord, let otherRecord,
               progressed(oneRecord), progressed(otherRecord),
               let a = oneRecord["lastAssistantUuid"], let b = otherRecord["lastAssistantUuid"],
               fieldDigest(a) != fieldDigest(b),
               split(name, borrowed: oneRecord, source: otherRecord) {
                return
            }
            let settled: Copy
            if let oneRecord, let otherRecord, let base = known?.fields,
               !wentBack(oneRecord), !wentBack(otherRecord) {
                let prefer: MirrorSide = recordMoment(at: one.appending(path: name))
                    >= recordMoment(at: other.appending(path: name)) ? .one : .other
                let result = mergeRecordFields(one: oneRecord, other: otherRecord,
                                               base: base, prefer: prefer)
                if !result.contested.isEmpty {
                    Diagnostics.note("mirror.contested", ["record": name, "fields": result.contested])
                }
                if sameRecord(result.record, oneRecord) {
                    settled = here
                } else if sameRecord(result.record, otherRecord) {
                    settled = there
                } else {
                    guard let data = try? JSONSerialization.data(withJSONObject: result.record,
                                                                 options: [.sortedKeys, .withoutEscapingSlashes])
                    else { return }
                    settled = (data, digest(mirrorData(data)))
                }
            } else if isRecordName(name), (oneRecord == nil) != (otherRecord == nil) {
                // A record that reads beats one that does not. An empty or torn
                // file carried over a whole one takes the chat out of both
                // sidebars, since Claude skips a record it cannot read.
                settled = oneRecord != nil ? here : there
            } else {
                // Nothing to read fields against: a marker, or a baseline left
                // by a pass that kept none. What the records say about
                // themselves, as before.
                settled = recordMoment(at: one.appending(path: name))
                    >= recordMoment(at: other.appending(path: name)) ? here : there
            }
            var landed = true
            for (folder, current) in [(one, here), (other, there)] where current.digest != settled.digest {
                if put(settled.data, folder, name) { moved += 1 } else { landed = false }
            }
            // A write that did not land is not written down as one: the side
            // that refused it still holds what it held, and the next pass reads
            // the two against the same baseline again.
            if landed { settle(name, settled, known: nil) }
        }

        func mirrorName(_ name: String) {
            let here = read(one, name), there = read(other, name)
            // A listed entry that failed to read is not a deletion.
            guard here != nil || !hereNames.contains(name),
                  there != nil || !thereNames.contains(name) else { return }
            // Fields taken from this baseline and no other.
            let known = records[name].flatMap { $0.digest == baseline[name] ? $0 : nil }
            if known == nil { records.removeValue(forKey: name) }

            var action = mirrorDecision(one: here?.digest, other: there?.digest,
                                        baseline: baseline[name])
            // Both sides moved. A record that still exists beats one that was
            // deleted — a chat put back is a nuisance, a chat taken away for
            // good is not — and two that both exist are merged field by field.
            if action == .conflict {
                switch (here, there) {
                case (nil, .some): action = .copyToOne
                case (.some, nil): action = .copyToOther
                case let (.some(here), .some(there)):
                    merge(name, here, there, base: known)
                    return
                case (nil, nil): action = .nothing
                }
            }

            switch action {
            case .nothing:
                // Where a name held identically by both sides first earns a
                // baseline. `mirrorDecision` answers this only when the two
                // digests are equal, so either side names it.
                if let here { settle(name, here, known: known) }
                for (folder, record) in [(one, here), (other, there)] {
                    guard let record else { continue }
                    let localized = localScratchOrigin(record.data, in: folder)
                    if localized != record.data { _ = put(localized, folder, name) }
                }
            case .copyToOther, .copyToOne:
                let toOther = action == .copyToOther
                guard let source = toOther ? here : there else { break }
                let current = toOther ? there : here
                // A record nobody can read is not a change to carry: copied, it
                // would take a readable chat out of both sidebars. The readable
                // copy goes back the other way instead.
                if isRecordName(name), let current,
                   recordObject(source.data) == nil, recordObject(current.data) != nil {
                    if put(current.data, toOther ? one : other, name) {
                        settle(name, current, known: nil)
                        moved += 1
                    }
                    break
                }
                guard put(source.data, toOther ? other : one, name) else { break }
                settle(name, source, known: nil)
                moved += 1
            case .removeFromOne, .removeFromOther:
                guard drop(action == .removeFromOne ? one : other, name) else { break }
                baseline.removeValue(forKey: name)
                records.removeValue(forKey: name)
                moved += 1
            case .conflict:
                break
            }
        }
        // Every record is read whole; a pool per name lets each go before the next.
        for name in names.sorted() { autoreleasepool { mirrorName(name) } }

        state.pairs[key] = baseline
        records = records.filter { baseline[$0.key] == $0.value.digest }
        // The file holds every pair, and a pass that moved nothing rewrote all
        // of it, once for each pair, every time Graft squared up.
        if baseline != stored { saveMirrorState(state) }
        if records != recordsAsLoaded { saveRecordBaselines(records, for: key) }
        return moved
    }

    // MARK: - Plan usage

    /// How much of a plan's two windows has been spent, as Claude records it in
    /// the profile. `fh` is the five-hour window, `sd` the seven-day one, both
    /// percentages already used.
    struct Usage: Equatable {
        /// Nil on an account with no five-hour limit, never zero: zero is a
        /// window with nothing spent in it yet, which a limited account reads
        /// all through an idle day.
        var fiveHour: Int?
        var week: Int
        var organization: String?
        var sampled: Date
        /// Worked out from the history rather than reported: Claude does not
        /// record when a window closes, but a reset shows up as the figure
        /// dropping back to nothing.
        var fiveHourReset: Date?
        var weekReset: Date?
        var fable: Int? = nil
        var fableReset: Date? = nil

        /// Claude only writes this while it is running, so an old sample says
        /// nothing useful about a five-hour window that has since rolled over.
        var isStale: Bool { Date().timeIntervalSince(sampled) > 5 * 60 * 60 }

        /// The one figure the menu bar gives this account.
        struct Headline: Equatable {
            var percent: Int
            var isWeekly: Bool
        }

        /// The five-hour window where there is one. An account without one can
        /// only run out of its week, and its five-hour figure would be a zero
        /// that never moves.
        var headline: Headline {
            fiveHour.map { Headline(percent: $0, isWeekly: false) } ?? Headline(percent: week, isWeekly: true)
        }
    }

    /// Parsed history, keyed by file and only re-read when the file changes.
    /// Claude appends to this all day and it grows into the hundreds of
    /// kilobytes; polling it meant parsing the lot every couple of seconds.
    private static var usageCache: [String: (stamp: Date, size: Int, usage: Usage?)] = [:]
    private static let usageCacheLock = NSLock()

    /// The most recent sample a profile recorded. Nil when Claude has never run
    /// on it, or has not reported usage yet.
    static func usage(of profile: URL) -> Usage? {
        let url = profile.appending(path: "plan-usage-history.json")

        let attributes = try? fm.attributesOfItem(atPath: url.path)
        let stamp = attributes?[.modificationDate] as? Date ?? .distantPast
        let size = (attributes?[.size] as? Int) ?? 0

        usageCacheLock.lock()
        if let cached = usageCache[url.path], cached.stamp == stamp, cached.size == size {
            usageCacheLock.unlock()
            return cached.usage
        }
        usageCacheLock.unlock()

        let parsed = parseUsage(at: url)
        usageCacheLock.lock()
        usageCache[url.path] = (stamp, size, parsed)
        usageCacheLock.unlock()
        return parsed
    }

    private static func parseUsage(at url: URL) -> Usage? {
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = root["samples"] as? [[String: Any]]
        else { return nil }

        var samples: [UsageSample] = []
        samples.reserveCapacity(raw.count)
        for sample in raw {
            guard let stamp = sample["t"] as? Double,
                  let values = sample["u"] as? [String: Any],
                  let week = values["sd"] as? Int
            else { continue }
            samples.append((Date(timeIntervalSince1970: stamp / 1000), values["fh"] as? Int,
                            week, sample["org"] as? String))
        }
        guard let newest = samples.last else { return nil }
        // A profile moved between two organizations holds samples of both,
        // and a reset worked out across them is neither's.
        let own = samples.filter { $0.org == newest.org }

        if hasNoFiveHourLimit(samples) {
            return Usage(fiveHour: nil,
                         week: newest.week,
                         organization: newest.org,
                         sampled: newest.time,
                         weekReset: weekReset(from: own))
        }
        // A limited account's sample without the figure is a gap rather than
        // an empty window. Read as zero it dropped the bar to nothing, and the
        // zero then passed for the window reopening, moving its reset.
        let complete = own.filter { $0.fiveHour != nil }
        guard let latest = complete.last else { return nil }
        return Usage(fiveHour: latest.fiveHour,
                     week: latest.week,
                     organization: latest.org,
                     sampled: latest.time,
                     fiveHourReset: fiveHourReset(from: complete),
                     weekReset: weekReset(from: complete))
    }

    private typealias UsageSample = (time: Date, fiveHour: Int?, week: Int, org: String?)

    private static let fiveHourWindow: TimeInterval = 5 * 60 * 60
    private static let weekWindow: TimeInterval = 7 * 24 * 60 * 60

    /// Since November 2026 an account with no five-hour limit leaves `fh` out
    /// of every sample, while a limited one still writes it on each, a zero
    /// included. Taking a limited account for one without costs it its
    /// five-hour bar and its Start Session, so one sample without the figure
    /// is not enough: the account must have left it out twice running, and
    /// written none in the five hours before. Only that account's own samples
    /// count, so one signed in after another is not judged by what the other
    /// wrote.
    private static func hasNoFiveHourLimit(_ samples: [UsageSample]) -> Bool {
        guard let newest = samples.last, newest.fiveHour == nil else { return false }
        let own = samples.filter { $0.org == newest.org }
        if own.count > 1, own[own.count - 2].fiveHour != nil { return false }
        return !own.contains {
            $0.fiveHour != nil && newest.time.timeIntervalSince($0.time) < fiveHourWindow
        }
    }

    /// The window opened at the first sample after the figure was last zero,
    /// and closes five hours later. Nothing to report when none is open, or
    /// when the history starts partway through one.
    private static func fiveHourReset(from samples: [UsageSample]) -> Date? {
        guard let latest = samples.last, let used = latest.fiveHour, used > 0 else { return nil }
        for index in stride(from: samples.count - 1, to: 0, by: -1)
        where samples[index - 1].fiveHour == 0 && (samples[index].fiveHour ?? 0) > 0 {
            let reset = samples[index].time.addingTimeInterval(fiveHourWindow)
            return reset > Date() ? reset : nil
        }
        return nil
    }

    /// Weekly resets are a cycle, so the last one seen can be rolled forward
    /// even across stretches where Claude was not running to record it.
    private static func weekReset(from samples: [UsageSample]) -> Date? {
        var lastReset: Date?
        for (previous, current) in zip(samples, samples.dropFirst())
        where current.week < previous.week - 2 {
            lastReset = current.time
        }
        guard var reset = lastReset?.addingTimeInterval(weekWindow) else { return nil }
        let now = Date()
        var rolls = 0
        while reset <= now, rolls < 520 {
            reset.addTimeInterval(weekWindow)
            rolls += 1
        }
        return reset
    }

    /// "2d 3h 40m", "3h 40m", "12m" — days only when there is at least one.
    static func countdown(to date: Date, from now: Date = Date()) -> String? {
        let remaining = Int(date.timeIntervalSince(now))
        guard remaining > 0 else { return nil }
        let days = remaining / 86_400
        let hours = (remaining % 86_400) / 3_600
        let minutes = (remaining % 3_600) / 60
        if days > 0 { return L10n.format("%ldd %ldh %ldm", days, hours, minutes) }
        if hours > 0 { return L10n.format("%ldh %ldm", hours, minutes) }
        return L10n.format("%ldm", max(minutes, 1))
    }

    // MARK: - Grafting

    /// Share the safe files, then map this profile's chat directory onto the
    /// source's. Chats are stored per account, so when the two profiles are on
    /// different accounts the link has to be made one level deeper: the
    /// destination's own <account>/<org> directory points at the source's.
    static func graft(from source: URL, into profile: URL) {
        guard enterStateLock() else { return }
        defer { leaveStateLock() }
        // A profile pointed at itself would stash every one of its own files
        // away and replace them with links to nothing.
        guard !samePath(source, profile), readableMirrorState() != nil else { return }
        try? fm.createDirectory(at: profile, withIntermediateDirectories: true)

        for item in sharedItems {
            relink(target: source.appending(path: item), at: profile.appending(path: item))
        }
        copyDesktopServers(from: source, into: profile)
        mirrorChatStores(from: source, into: profile)
        copyAppearance(from: source, into: profile)
    }

    /// Make a folder ready to be filled from the source: real, so the profile
    /// can write into it at all, and emptied of what it held.
    ///
    /// Real, because a link is the reason a grafted profile cannot archive
    /// anything. Emptied, because the stash is the only record of which chats
    /// were the profile's own before any of this, and going back to its own
    /// chats has to be exact rather than a guess at which record belonged to
    /// whom. So the profile's own chats go to the same hidden sibling a linked
    /// graft would have moved them to — and `seedOwnChats` then copies them
    /// straight back in, because sharing a history merges the two rather than
    /// standing one in for the other. The stash keeps the copy that makes the
    /// merge reversible; the folder gets the copy the person actually reads.
    ///
    /// `firstPass` is what stops the second launch stashing away everything
    /// the first one mirrored in. `apply` runs on every launch, and without
    /// it this would put the borrowed chats away and fetch them again on an
    /// endless loop. It is also what stops the seeding running twice, which
    /// would fetch back every shared chat the person had since deleted.
    static func openForMirror(_ folder: URL, firstPass: Bool) {
        if isSymlink(folder) {
            try? fm.removeItem(at: folder)
        } else if firstPass {
            stash(folder)
        }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Take the borrowed copies back out of a folder about to be stashed a
    /// second time.
    ///
    /// A first pass that finds a stash already in place is a second one: the
    /// pair that would have said so was dropped — a source deleted, a folder
    /// moved, a lender running its own `ungraft` over somebody else's pairs —
    /// while the merge it set up is still sitting in the folder. `stash` folds
    /// a stash it finds back into the live folder before moving the lot aside,
    /// which is right for a link the profile has written a real file over and
    /// wrong here: it would put the borrowed records into the stash beside the
    /// profile's own and leave nothing saying which of the merged records were
    /// whose. That is how one machine's stash grew from 155 to 159, a launch at
    /// a time, and the count is all anybody would ever have noticed.
    ///
    /// A record the source is holding byte for byte that the stash does not
    /// name is a borrowed one — the same test `unmirrorChatStores` removes a
    /// copy on, for the same reason: bytes that match are bytes nobody loses,
    /// and these come straight back in on the pass that follows. A genuine
    /// first pass has no stash to find and nothing to do here.
    ///
    /// Only ever inside the profile. A shortcut left on the shape an older
    /// version made — its own chats in the stash and a link where they used to
    /// be — has a folder whose contents are the source's own files, and every
    /// one of them matches the source byte for byte because it *is* the
    /// source: this would delete the lender's whole history and call it
    /// tidying up. The link is not always the folder itself, either. A
    /// released version sharing one account linked the entire store, so the
    /// organization folder under it is a real directory reached through a
    /// symlinked parent, and asking `isSymlink` about it answers no. What both
    /// shapes have in common is the rule the rest of this app is built on: the
    /// folder resolves outside the profile. `openForMirror` unpicks the link
    /// a moment later, and there is nothing to weigh until it has.
    @discardableResult
    static func dropBorrowedCopies(from folder: URL, sharing source: URL, store: URL) -> Int {
        let profile = store.deletingLastPathComponent().resolvingSymlinksInPath().path + "/"
        guard folder.resolvingSymlinksInPath().path.hasPrefix(profile) else { return 0 }
        guard let own = stashedCounterpart(of: folder, store: store) else { return 0 }
        var dropped = 0
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where isMirrored(name) {
            let here = folder.appending(path: name)
            guard !exists(own.appending(path: name)),
                  let mine = try? Data(contentsOf: here),
                  let theirs = try? Data(contentsOf: source.appending(path: name)),
                  // An unfiled chat's copy names this profile's own folder as
                  // its origin, so the bytes of a borrowed one never match.
                  mirrorData(mine) == mirrorData(theirs),
                  (try? fm.removeItem(at: here)) != nil
            else { continue }
            dropped += 1
        }
        guard dropped > 0 else { return 0 }
        Diagnostics.note("mirror.reborrowed", [
            "folder": folder.path, "dropped": dropped,
            "because": "a stash already names what this profile brought, so these were borrowed",
        ])
        return dropped
    }

    /// Put the profile's own chats into the shared set, so a graft merges the
    /// two histories instead of replacing one with the other.
    ///
    /// Copied rather than moved. The stash has to go on holding them: it is
    /// what `unstash` hands back when the shortcut returns to its own chats,
    /// and with the copies gone from the shared set by then it is the only
    /// thing that still knows which of the merged records this profile
    /// brought to it.
    ///
    /// Where its own copy went depends on how the two profiles are signed in,
    /// so both shapes are looked for: a cross-account graft stashes the
    /// organization folder itself, while two profiles on one account stash the
    /// whole store above it, leaving the same records one level further down.
    @discardableResult
    static func seedOwnChats(into folder: URL, store: URL) -> Int {
        guard let own = stashedCounterpart(of: folder, store: store) else { return 0 }
        var seeded = 0
        for name in (try? fm.contentsOfDirectory(atPath: own.path)) ?? [] where isMirrored(name) {
            let to = folder.appending(path: name)
            guard !exists(to),
                  (try? fm.copyItem(at: own.appending(path: name), to: to)) != nil
            else { continue }
            seeded += 1
        }
        Diagnostics.note("mirror.seed", ["folder": folder.path, "own": seeded])
        return seeded
    }

    /// The stashed copy of an organization folder, whichever way it was put
    /// away. Nil rather than a guess when neither shape is there, since a
    /// profile that had no chats of its own leaves no stash behind at all.
    static func stashedCounterpart(of folder: URL, store: URL) -> URL? {
        let sibling = stashURL(for: folder)
        if isDirectory(sibling) { return sibling }
        let account = folder.deletingLastPathComponent().lastPathComponent
        let inside = stashURL(for: store)
            .appending(path: account)
            .appending(path: folder.lastPathComponent)
        return isDirectory(inside) ? inside : nil
    }

    /// Give a profile its own copy of the source's chats rather than a link to
    /// them, and keep the two in step.
    ///
    /// A link is the reason a grafted profile cannot archive, rename or delete
    /// anything: Claude Desktop will not write a record into a folder that
    /// resolves outside the profile. A real folder it will. So the folder is
    /// made real and a pass carries records both ways, which costs a second
    /// copy of some small JSON and buys a profile that behaves like a profile.
    ///
    /// The pairing is this profile's `<account>/<org>` against the source's
    /// active one, because that is where each side's Claude actually reads.
    /// Linking those two was how sharing used to work, and the link is the
    /// reason a grafted profile could not archive; only the pairing survived
    /// it.
    static func mirrorChatStores(from source: URL, into profile: URL) {
        guard let sourceAccount = account(of: source) else { return }
        // Do not mistake a redirected, already paired store for a legacy link to convert.
        guard let existing = mirrorPairs(borrowedBy: profile),
              existing.allSatisfy({ pairFolders($0) != nil }) else { return }
        // Unreadable is not the same as signed out. A config caught mid-rename
        // read as "no account, so the same account as the source" once linked
        // an entire store away; here the same mistake would copy one account's
        // chats into another's folder.
        guard let ownConfig = readableConfigJSON(of: profile) else { return }
        let ownAccount = ownConfig["lastKnownAccountUuid"] as? String

        for store in chatStores {
            let src = source.appending(path: store)
            let dst = profile.appending(path: store)
            guard isDirectory(src) else { continue }

            if let ownAccount, ownAccount != sourceAccount {
                mirrorAcrossAccounts(from: src, account: sourceAccount,
                                     into: dst, account: ownAccount)
            } else {
                mirrorWithinOneAccount(from: src, into: dst,
                                       account: ownAccount ?? sourceAccount)
            }

            // Keyed by organization rather than account, and not a sidebar, so
            // it stays a link.
            //
            // After both branches rather than inside one of them. It sat behind
            // the same-account branch's `continue`, so two profiles on one
            // account never shared it while two on different accounts did — and
            // it cannot simply move to the top either, since a same-account
            // graft puts the whole store away and builds it back, taking any
            // link made first to the stash with everything else.
            let skills = src.appending(path: "skills-plugin")
            if isDirectory(skills) {
                relink(target: skills, at: dst.appending(path: "skills-plugin"))
            }
        }
    }

    /// One account on both sides: every organization it has is shared, so every
    /// organization is mirrored. A link would have taken the whole store, so the
    /// whole store is what goes to the stash.
    private static func mirrorWithinOneAccount(from src: URL, into dst: URL, account: String) {
        // Read the source before anything of this profile's is moved.
        //
        // Opening the destination first was a store emptied on the strength of
        // a source that turned out to have nothing under this account —
        // `<account>` spelled shorter, holding only `skills-plugin`, or signed
        // in as somebody else. The profile's whole history went to the stash,
        // an empty folder stood where it had been, and no pair was written
        // down, so every launch after did it again.
        guard let sourceAccountDir = counterpartDirectory(in: src, for: account) else {
            Diagnostics.note("mirror.nothingToShare", [
                "source": src.path, "account": account,
                "because": "the source holds no folder for this account",
            ])
            return
        }
        let theirAccount = src.appending(path: sourceAccountDir)
        let orgs = ((try? fm.contentsOfDirectory(atPath: theirAccount.path)) ?? [])
            .filter { !$0.hasPrefix(".") && !$0.hasSuffix(stashSuffix) }
            .filter { isDirectory(theirAccount.appending(path: $0)) }
            .sorted()
        guard !orgs.isEmpty else {
            Diagnostics.note("mirror.nothingToShare", [
                "source": theirAccount.path, "account": account,
                "because": "the source holds no organization folder under this account",
            ])
            return
        }

        // The destination names the account the way the destination names it,
        // which is not always the way the source does.
        let ownAccountDir = counterpartDirectory(in: dst, for: account) ?? account
        let mine = orgs.map { org in
            dst.appending(path: ownAccountDir)
                .appending(path: counterpartDirectory(
                    in: dst.appending(path: ownAccountDir), for: org) ?? org)
        }
        let theirs = orgs.map { theirAccount.appending(path: $0) }
        guard let existing = mirrorPairs(borrowedBy: dst) else { return }
        let previous = existing.compactMap { pairFolders($0)?.one }
        var paired = Set(mine.filter { folder in previous.contains { samePath(folder, $0) } })
        let live = zip(mine, theirs).map { (mine: $0, theirs: $1) }
        guard forgetStalePairs(under: dst, keeping: live) else { return }

        let profile = dst.deletingLastPathComponent().resolvingSymlinksInPath().path + "/"
        for (folder, source) in live where !paired.contains(folder) {
            dropBorrowedCopies(from: folder, sharing: source, store: dst)
            // A returning organization may have gained private chats or lost old ones while unpaired.
            let stash = stashURL(for: folder)
            guard !existing.isEmpty, isDirectory(folder), !isSymlink(folder),
                  folder.resolvingSymlinksInPath().path.hasPrefix(profile), !mirrorFolderMissing(stash)
            else { continue }
            guard !isSymlink(stash), let current = mirroredNames(in: folder),
                  let previous = mirroredNames(in: stash) else { return }
            for name in current.subtracting(previous) {
                guard (try? fm.copyItem(at: folder.appending(path: name), to: stash.appending(path: name))) != nil
                else { return }
            }
            paired.insert(folder)
        }
        // Putting an organization link away with the store would hide its own sibling stash.
        let stashWholeStore = existing.isEmpty && !mine.contains(where: isSymlink)
        openForMirror(dst, firstPass: stashWholeStore)
        for (folder, source) in zip(mine, theirs) {
            // The path is made here, where the profile is known to be a real one
            // being configured, rather than in the keeping-in-step pass, which
            // must not build a deleted profile back up around a folder it wanted
            // to write into. Without this the pass found no parent and did
            // nothing, which is a same-account graft that mirrored not one file.
            let newOrg = !paired.contains(folder)
            openForMirror(folder, firstPass: newOrg && !stashWholeStore)
            if newOrg { seedOwnChats(into: folder, store: dst) }
            mirrorChatFolders(folder, source)
        }
    }

    /// Two accounts: this profile's own `<account>/<org>` is paired with the
    /// source's active one, because that is where each side's Claude reads.
    private static func mirrorAcrossAccounts(from src: URL, account sourceAccount: String,
                                             into dst: URL, account ownAccount: String) {
        guard let sourceAccountDir = counterpartDirectory(in: src, for: sourceAccount),
              let sourceOrg = newestChild(of: src.appending(path: sourceAccountDir))
        else {
            Diagnostics.note("mirror.nothingToShare", [
                "source": src.path, "account": sourceAccount,
                "because": "the source holds no organization folder under this account",
            ])
            return
        }
        let ownAccountDir = counterpartDirectory(in: dst, for: ownAccount) ?? ownAccount
        // The source is asked second, and asked about its own spelling of this
        // profile's account: a profile with no organization folder of its own
        // yet may still have one sitting in the store it is borrowing from.
        let orgHeldBySource = counterpartDirectory(in: src, for: ownAccount)
            .flatMap { newestChild(of: src.appending(path: $0)) }
        guard let ownOrg = newestChild(of: dst.appending(path: ownAccountDir))
                ?? orgHeldBySource else { return }

        // A store-wide link, from when these two were on one account.
        if isSymlink(dst) { openForMirror(dst, firstPass: false) }
        let mine = dst.appending(path: ownAccountDir).appending(path: ownOrg)
        let theirs = src.appending(path: sourceAccountDir).appending(path: sourceOrg)
        try? fm.createDirectory(at: mine.deletingLastPathComponent(),
                                withIntermediateDirectories: true)

        // Asked before anything is dropped. The source half is the one that
        // moves when the lender signs into another account or starts working
        // in another organization, and a folder that was borrowing yesterday
        // is not new today because what it borrows from moved: read as a first
        // pass, the stash folded the old source's records in as this profile's
        // own and the seeding copied them into the new one.
        guard let existing = mirrorPairs(borrowedBy: mine) else { return }
        let firstPass = existing.isEmpty
        guard forgetStalePairs(under: dst, keeping: [(mine: mine, theirs: theirs)]) else { return }
        if firstPass { dropBorrowedCopies(from: mine, sharing: theirs, store: dst) }
        openForMirror(mine, firstPass: firstPass)
        if firstPass { seedOwnChats(into: mine, store: dst) }
        mirrorChatFolders(mine, theirs)
    }

    private static func mirrorFolderMissing(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.path, &info) != 0 && errno == ENOENT
    }

    private static func mirroredNames(in folder: URL) -> Set<String>? {
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return nil }
        return Set(names.filter(isMirrored))
    }

    private static func matchingCopies(_ name: String, in mine: URL, and theirs: URL) -> Bool {
        autoreleasepool {
            guard let here = try? Data(contentsOf: mine.appending(path: name)),
                  let there = try? Data(contentsOf: theirs.appending(path: name)) else { return false }
            return mirrorData(here) == mirrorData(there)
        }
    }

    private static func handBack(_ keys: Set<String>, changingSource: Bool) -> Int? {
        guard !keys.isEmpty else { return 0 }
        var copies: [(mine: URL, theirs: URL, borrowed: Set<String>)] = []
        for key in keys.sorted() {
            guard let (mine, theirs) = pairFolders(key) else { return nil }
            if mirrorFolderMissing(mine) { continue }
            let profilePath = profile(ofChatFolder: mine).resolvingSymlinksInPath().path + "/"
            guard mine.resolvingSymlinksInPath().path.hasPrefix(profilePath),
                  !samePath(mine, theirs), pairKey(mine, theirs) == key else {
                if changingSource { return nil }
                continue
            }

            let missingSource = mirrorFolderMissing(theirs)
            if !missingSource {
                guard isDirectory(mine), isDirectory(theirs) else { return nil }
                mirrorChatFolders(mine, theirs)
            }
            guard let names = mirroredNames(in: mine) else { return nil }
            let account = mine.deletingLastPathComponent()
            let stored = stashURL(for: account.deletingLastPathComponent())
                .appending(path: account.lastPathComponent).appending(path: mine.lastPathComponent)
            var borrowed = names
            for stash in [stashURL(for: mine), stored] where !mirrorFolderMissing(stash) {
                guard !isSymlink(stash), let own = mirroredNames(in: stash) else { return nil }
                borrowed.subtract(own)
            }
            // An orphaned copy can stay here, but cannot be offered to another account.
            if missingSource {
                if changingSource && !borrowed.isEmpty { return nil }
                continue
            }
            if changingSource {
                guard names == mirroredNames(in: theirs),
                      names.allSatisfy({ matchingCopies($0, in: mine, and: theirs) }) else { return nil }
            }
            copies.append((mine, theirs, borrowed))
        }

        // A sweep using the old baseline would carry each removal back to the original lender.
        let pruning = changingSource && copies.contains { !$0.borrowed.isEmpty }
        guard var state = dropPairs(keys, retiring: pruning) else { return nil }
        var removed = 0
        for (mine, theirs, borrowed) in copies {
            for name in borrowed {
                guard matchingCopies(name, in: mine, and: theirs),
                      (try? fm.removeItem(at: mine.appending(path: name))) != nil else {
                    if changingSource { return nil }
                    continue
                }
                removed += 1
            }
        }
        if pruning {
            state.retiring = nil
            guard saveMirrorState(state) else { return nil }
        }
        return removed
    }

    /// Permission opt-ins live beside MCP definitions. Linking that file lets
    /// one profile replace the other's choices, and relinking on every launch
    /// discards changes Claude saved by renaming over the link.
    static func copyDesktopServers(from source: URL, into profile: URL) {
        guard !samePath(source, profile) else { return }
        let name = "claude_desktop_config.json"
        let destination = profile.appending(path: name)
        let backup = stashURL(for: destination)
        let linked = isSymlink(destination)
        let local = linked ? backup : destination

        func read(_ url: URL) -> [String: Any]? {
            guard exists(url) else { return [:] }
            return (try? Data(contentsOf: url))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }

        // A backup caught mid-write is not permission to discard it. Keep the
        // old link as well until both settings files can be read safely.
        guard var own = read(local), let borrowed = read(source.appending(path: name)),
              own["mcpServers"] == nil || own["mcpServers"] is [String: Any],
              borrowed["mcpServers"] == nil || borrowed["mcpServers"] is [String: Any]
        else {
            Diagnostics.note("settings.unread", ["profile": profile.lastPathComponent])
            return
        }
        var servers = own["mcpServers"] as? [String: Any] ?? [:]
        var added = false
        for (name, definition) in borrowed["mcpServers"] as? [String: Any] ?? [:]
        where servers[name] == nil {
            servers[name] = definition
            added = true
        }
        guard linked || added else { return }
        if added { own["mcpServers"] = servers }

        // Renaming a complete sibling over the link replaces the link itself;
        // a direct write through it would change the source's permissions.
        let staged = profile.appending(path: ".graft-settings-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: staged) }
        do {
            let data = try JSONSerialization.data(withJSONObject: own,
                                                  options: [.prettyPrinted, .sortedKeys])
            guard fm.createFile(atPath: staged.path, contents: data,
                                attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            guard rename(staged.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            Diagnostics.note("settings.local", ["profile": profile.lastPathComponent,
                                                "replacedLink": linked])
        } catch {
            Diagnostics.note("settings.failed", ["profile": profile.lastPathComponent,
                                                  "error": error.localizedDescription])
        }
    }

    /// Theme and locale sit in config.json beside this profile's credentials,
    /// so those two keys are copied rather than the file being linked.
    static func copyAppearance(from source: URL, into profile: URL) {
        let from = configJSON(of: source)
        guard !from.isEmpty else { return }

        // Writing the two appearance keys over a config caught mid-rename
        // took the profile's login and the account its chats are filed under
        // along with it.
        guard var into = readableConfigJSON(of: profile) else { return }

        // Nothing to gain from rewriting a file that holds a login, on every
        // launch, to put back the two values already in it.
        let wanted = appearanceKeys.filter { from[$0] != nil }
        guard wanted.contains(where: { !sameJSON(into[$0], from[$0]) }) else { return }
        for key in wanted { into[key] = from[key] }

        guard let data = try? JSONSerialization.data(withJSONObject: into,
                                                     options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? data.write(to: profile.appending(path: "config.json"), options: .atomic)
    }

    /// Everything JSONSerialization hands back is an NSObject, and comparing
    /// two of those is the only comparison `Any?` allows.
    private static func sameJSON(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a as NSObject, b as NSObject): return a == b
        default: return false
        }
    }

    // The deletion holds the state lock. Retire both roles before touching the profile,
    // keeping the original file and its baselines intact until removal succeeds.
    static func forgetMirrors(of profile: URL, removing remove: () throws -> Void = {}) throws {
        guard var state = readableMirrorState(),
              let stale = mirrorPairs(matching: profile, borrowingHalfOnly: false, in: state)
        else { throw StateLockError.unreadableMirrors }
        guard !stale.isEmpty else { return try remove() }
        for key in stale { state.pairs.removeValue(forKey: key) }
        let file = mirrorStateFile
        let backup = file.deletingLastPathComponent().appending(path: ".mirrored-chats-\(UUID().uuidString).bak")
        guard !isSymlink(file), let data = try? JSONEncoder().encode(state),
              fm.createFile(atPath: backup.path, contents: data, attributes: [.posixPermissions: 0o600]),
              renamex_np(backup.path, file.path, UInt32(RENAME_SWAP)) == 0 else {
            try? fm.removeItem(at: backup)
            throw StateLockError.unwritableMirrors
        }
        do { try remove() }
        catch {
            guard !isSymlink(file), readableMirrorState() == state, rename(backup.path, file.path) == 0
            else { throw StateLockError.restoreMirrors(backup) }
            throw error
        }
        try? fm.removeItem(at: backup)
        forgetUnusedBaselines(in: state)
        Diagnostics.note("mirror.forget",
                         ["profile": profile.lastPathComponent, "pairs": stale.count])
    }

    @discardableResult
    private static func dropPairs(_ stale: Set<String>, retiring: Bool = false) -> MirrorState? {
        guard var state = readableMirrorState() else { return nil }
        state.pairs = state.pairs.filter { !stale.contains($0.key) }
        if retiring { state.retiring = stale.sorted() }
        return saveMirrorState(state) ? state : nil
    }

    /// Drop the pairs this store borrows through that name a folder nobody
    /// writes to any more.
    ///
    /// Where a profile's chats live is `<account>/<org>`, and signing in again
    /// can move both — on either side. The pair an earlier pass wrote down then
    /// names a folder nobody reads, while `mirrorKnownPairs` goes on squaring it
    /// up from every launcher: a folder nobody writes to is one that looks
    /// emptied, which is carried to the other profile as a deletion, and one
    /// that gets written to is one `newestChild` can pick up again as the
    /// organization to share. The pairs this pass is actually mirroring are the
    /// ones left alone, which is why it is given them whole rather than a list
    /// of folders to find a half in — a pair survives only by being one of them.
    ///
    /// A set rather than one pair, because two profiles on one account mirror
    /// every organization the account has and no single one of them is the pair
    /// worth keeping.
    ///
    /// Borrowed pairs alone. What this store lends to somebody else is that
    /// profile's mirror, and its own launch is what keeps it current; dropping
    /// it here reads as a first pass over there.
    @discardableResult
    static func forgetStalePairs(under store: URL, keeping live: [(mine: URL, theirs: URL)]) -> Bool {
        guard enterStateLock() else { return false }
        defer { leaveStateLock() }
        let kept = Set(live.map { pairKey($0.mine, $0.theirs) })
        guard let existing = mirrorPairs(borrowedBy: store) else { return false }
        let stale = Set(existing.filter { !kept.contains($0) })
        guard !stale.isEmpty else { return true }
        guard handBack(stale, changingSource: true) != nil else {
            Diagnostics.note("mirror.handover-deferred", ["store": store.path])
            return false
        }
        Diagnostics.note("mirror.stale", [
            "store": store.path,
            "keeping": kept.map { pairHalves($0).map { "\($0.borrower) -> \($0.source)" } ?? $0 }.sorted(),
            "dropped": stale.count,
            "because": "these name a folder one side has stopped writing to",
        ])
        return true
    }

    /// Take a mirrored profile back off the shared set, and lose nothing on
    /// the way.
    ///
    /// A mirrored folder is a real one full of copies, so unlike a link it
    /// cannot simply be dropped: what is in it has to be settled first. One
    /// last pass carries everything the profile did while it was mirroring —
    /// a chat started, one archived, one deleted — over to the profile it
    /// borrowed from, and only then are the copies taken out.
    ///
    /// Which copies is not a guess and does not trust the pass: a record goes
    /// only when the other side is holding the same bytes this moment. So a
    /// source that has been deleted, or a folder that could not be read,
    /// leaves every copy where it is rather than taking a chat away on the
    /// strength of a sync that did not happen. What it did during the graft is
    /// on the other side by then, which is where a link would have put it all
    /// along.
    ///
    /// What the profile brought to the merge is the exception, and the stash
    /// is what names it. Those records are on both sides too, so the test
    /// above matches them exactly as it matches a borrowed one, and taking
    /// them out would hand this profile's own history to the one it borrowed
    /// from and keep nothing back.
    @discardableResult
    static func unmirrorChatStores(_ profile: URL) -> Int? {
        guard enterStateLock() else { return nil }
        defer { leaveStateLock() }
        // The pairs this profile borrows through, never the ones it lends. A
        // lender picking up a borrower's pair reads its own folder as the
        // borrowed one, finds no stash to say what it owns, and hands its
        // whole history over — which is what opening the source profile did on
        // every launch. `apply` calls `ungraft` on any profile with no source
        // of its own, so being nobody's borrower is the ordinary case here and
        // the ordinary answer is to do nothing at all.
        guard let keys = mirrorPairs(borrowedBy: profile) else { return nil }
        guard !keys.isEmpty else { return 0 }
        guard let removed = handBack(Set(keys), changingSource: false) else { return nil }
        Diagnostics.note("unmirror", [
            "profile": profile.lastPathComponent, "pairs": keys.count, "copiesRemoved": removed,
        ])
        return removed
    }

    /// Undo a graft: drop every symlink this profile holds so it falls back to
    /// its own storage. Real files it wrote itself are left alone.
    static func ungraft(_ profile: URL) {
        guard enterStateLock() else { return }
        defer { leaveStateLock() }
        Diagnostics.note("ungraft.begin", ["profile": profile.lastPathComponent])
        guard unmirrorChatStores(profile) != nil else { return }
        for item in sharedItems {
            unstash(profile.appending(path: item))
        }
        unstash(profile.appending(path: "claude_desktop_config.json"))
        for store in chatStores {
            let dst = profile.appending(path: store)
            if isSymlink(dst) {
                unstash(dst)
                continue
            }
            for account in (try? fm.contentsOfDirectory(atPath: dst.path)) ?? []
            where !account.hasSuffix(stashSuffix) {
                let accountDir = dst.appending(path: account)
                if isSymlink(accountDir) { unstash(accountDir); continue }
                guard let orgs = try? fm.contentsOfDirectory(atPath: accountDir.path) else { continue }
                for org in orgs where !org.hasSuffix(stashSuffix) {
                    unstash(accountDir.appending(path: org))
                }
                // If Claude removed the live folder, only its hidden sibling can name it.
                guard !nonAccountStoreItems.contains(account) else { continue }
                for name in orgs where name.hasPrefix(".") && name.hasSuffix(stashSuffix) {
                    let org = String(name.dropFirst().dropLast(stashSuffix.count))
                    guard !org.isEmpty, !org.hasPrefix("."), !org.hasSuffix(stashSuffix) else { continue }
                    let backup = accountDir.appending(path: name)
                    let folder = accountDir.appending(path: org)
                    guard !exists(folder), !isSymlink(backup), isDirectory(backup) else { continue }
                    try? fm.moveItem(at: backup, to: folder)
                }
            }
            // A whole store goes to the stash when both profiles are on one
            // account, and it has to come back whether what stands in its
            // place is the link that replaced it or the real folder a mirror
            // made. Only the link was ever looked for, so a mirrored profile
            // on one account went back to its own chats and found none.
            unstash(dst)
            unstash(dst.appending(path: "skills-plugin"))
        }
        Diagnostics.note("ungraft.end", ["profile": profile.lastPathComponent])
    }

    // MARK: - Chats left in another profile

    /// Chat records for this profile's account that another profile is holding
    /// and this one has not got.
    ///
    /// A store is keyed `<account>/<org>` and an instance reads only the
    /// folder for the account it currently holds, so signing out of one
    /// account and into another leaves the first one's history exactly where
    /// it was written. Somebody who used to switch accounts inside a single
    /// Claude therefore has both histories in that one profile, and the
    /// shortcut they make for the second account comes up with an empty
    /// sidebar while its own chats sit in the profile next door.
    ///
    /// Nothing is broken and nothing is lost, which is precisely why it is
    /// worth saying out loud: an empty sidebar is what a history that has gone
    /// looks like too, and the first thing anybody does about it is reach for
    /// the chat source picker — which merges two accounts' chats rather than
    /// recovering one account's, and is the single thing this app cannot take
    /// back.
    struct ChatsElsewhere: Equatable {
        /// One of the chats on offer. A count names a quantity; a title and a
        /// date name a conversation, which is the only thing anybody
        /// recognises their own history by.
        struct Chat: Equatable, Hashable {
            var title: String
            var lastActive: Date
        }

        /// The profile holding them.
        var profile: URL
        /// The account, spelled the way the profile asking about it spells it.
        var account: String
        /// How many of them this profile has not got.
        ///
        /// Only ever the missing ones. Copying takes nothing out of the
        /// profile they came from, so an offer counting everything over there
        /// would stand for ever afterwards saying the chats are elsewhere when
        /// they are also right here — and the number it showed would never
        /// match the number that arrived.
        var count: Int
        /// Whether this profile has chats of its own under that account, which
        /// is the difference between recovering one history and merging two.
        var merging: Bool
        /// A few of the newest, newest first.
        var chats: [Chat]
    }

    /// Whichever profile holds the most chats this one has not got, or nil
    /// when there is nothing to offer.
    ///
    /// Offered to a profile that already has a history of its own as well as
    /// to an empty one. The two are not the same question — one is recovering
    /// an account's chats, the other is merging a second set in — but they
    /// have the same answer, and a profile that has been used for a week is
    /// still missing everything written before it existed.
    static func chatsElsewhere(for profile: URL, among others: [URL]) -> ChatsElsewhere? {
        // Unreadable is not signed out. A config caught mid-rename reads as
        // "no account", and every fallback below that point would be an offer
        // to copy somebody else's history into this profile.
        guard let config = readableConfigJSON(of: profile),
              let account = config["lastKnownAccountUuid"] as? String
        else { return nil }

        // A grafted profile's own folder has been linked or moved aside, so
        // what it is holding is not its own and what it appears to be missing
        // is already coming in from its source.
        for store in chatStores {
            let dir = profile.appending(path: store)
            if isSymlink(dir) || isStashedAway(dir) { return nil }
        }

        let own = recordFiles(in: profile, account: account)
        let here = Set(own.map(\.key))

        var best: ChatsElsewhere?
        for other in others where !samePath(other, profile) {
            let missing = recordFiles(in: other, account: account)
                .filter { !here.contains($0.key) }
            guard !missing.isEmpty, missing.count > (best?.count ?? 0) else { continue }
            best = ChatsElsewhere(profile: other, account: account,
                                  count: missing.count, merging: !own.isEmpty,
                                  chats: newestChats(of: missing.map(\.url)))
        }
        return best
    }

    /// Every chat record one profile holds under one account, across both
    /// stores and each organization in them.
    ///
    /// Keyed by store and file name rather than by name alone, since the two
    /// stores hold different conversations and a name in one says nothing
    /// about the other.
    private static func recordFiles(in profile: URL,
                                    account: String) -> [(key: String, url: URL)] {
        var found: [(key: String, url: URL)] = []
        for store in chatStores {
            let dir = profile.appending(path: store)
            guard let accountDir = counterpartDirectory(in: dir, for: account) else { continue }
            let under = dir.appending(path: accountDir)
            for org in (try? fm.contentsOfDirectory(atPath: under.path)) ?? []
            where !org.hasPrefix(".") && !org.hasSuffix(stashSuffix) {
                let orgDir = under.appending(path: org)
                // `<org>.profile-origin.json` is a plain file sitting beside
                // the organization folders, and reading it as one of them is
                // a mistake this app has made before.
                guard isDirectory(orgDir) else { continue }
                for name in (try? fm.contentsOfDirectory(atPath: orgDir.path)) ?? []
                where name.hasPrefix("local_") && name.hasSuffix(".json") {
                    found.append((key: store + "/" + name, url: orgDir.appending(path: name)))
                }
            }
        }
        return found
    }

    /// The newest few, newest first, each with the moment it was last active.
    ///
    /// Narrowed by the file's own timestamp and then ordered by the moment
    /// written inside it. Sorting a long history properly means opening every
    /// record in it, and this runs on a window's refresh; the filesystem knows
    /// enough to pick a shortlist, and only what will be shown is read.
    private static func newestChats(of files: [URL], limit: Int = 5) -> [ChatsElsewhere.Chat] {
        let shortlist = files
            .map { (url: $0, when: modified($0)) }
            .sorted { $0.when > $1.when }
            .prefix(limit * 4)
            .compactMap { entry -> ChatsElsewhere.Chat? in
                guard let record = (try? Data(contentsOf: entry.url))
                        .flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
                      let title = record["title"] as? String, !title.isEmpty
                else { return nil }
                // Milliseconds, the way a record stamps everything else. The
                // file's own timestamp stands in for one written without it.
                let active = (record["lastActivityAt"] as? Double)
                    .map { Date(timeIntervalSince1970: $0 / 1000) }
                return ChatsElsewhere.Chat(title: title, lastActive: active ?? entry.when)
            }
        return Array(shortlist.sorted { $0.lastActive > $1.lastActive }.prefix(limit))
    }

    /// What one attempt to bring chats across did.
    struct Adoption: Equatable {
        /// Chats copied. The markers saying which have been deleted travel
        /// with them and are counted separately: somebody offered four chats
        /// and told five arrived reads that as a bug, and a sidebar shows
        /// records.
        var copied = 0
        /// The profiles with a Claude on them when this was asked. Nothing is
        /// copied while any of them is up, so anything here means nothing
        /// happened.
        var running: [URL] = []
        var stateBusy = false
    }

    /// Every profile on the machine with a Claude on it, Claude's own included.
    ///
    /// One `pgrep` each plus a `ps` for the main profile, so never on the main
    /// thread and never on a timer. Read through an override so the suite can
    /// drive it: nothing in a temporary directory can be made to run, and a
    /// test that asked for real would answer differently depending on whether
    /// somebody had Claude open at the time.
    static var runningClaudesOverride: (() -> [URL])?

    static func runningClaudes() -> [URL] {
        if let runningClaudesOverride { return runningClaudesOverride() }
        var seen: Set<String> = []
        return ([mainProfile] + sessionStoreProfiles())
            .filter { seen.insert($0.resolvingSymlinksInPath().path).inserted }
            .filter { isRunning(profile: $0) }
    }

    /// Copy another profile's records for one account into this profile, and
    /// take nothing away.
    ///
    /// Copied rather than moved. The profile they come from is one this app
    /// did not make — `Claude` itself, in the case this exists for — and the
    /// rule that has kept every incident in this project from being worse is
    /// that nothing here removes a record from a profile it does not own. So a
    /// wrong guess costs some small JSON on disk instead of a history, and the
    /// folder they came from is left exactly as it was for the day that
    /// account is signed back into over there.
    ///
    /// Additive on this side too: a name already here is left alone rather
    /// than written over, so a second run copies nothing and a record this
    /// profile has since archived or renamed keeps the shape it gave it. That
    /// is also what makes this safe to offer to a profile with a history of
    /// its own — the two sets are merged, and neither is stood in for.
    @discardableResult
    static func adoptChats(from source: URL, into profile: URL, account: String) -> Adoption {
        guard !samePath(source, profile) else { return Adoption() }
        guard enterStateLock() else { return Adoption(stateBusy: true) }
        defer { leaveStateLock() }

        // Every Claude on the machine, not merely the two either side of the
        // copy. An instance builds its sidebar as it starts and writes records
        // back in its own shape as it runs, so records landing underneath one
        // are at best invisible until it is restarted and at worst about to be
        // written over; and any of them may be sharing these very folders
        // through a graft. Waiting for a quiet machine costs one restart and
        // is the only version of this that cannot go wrong.
        let running = runningClaudes()
        guard running.isEmpty else {
            Diagnostics.note("adopt.blocked", [
                "into": profile.lastPathComponent,
                "running": running.map(\.lastPathComponent),
                "because": "records landing under a running Claude are ones it may write over",
            ])
            return Adoption(copied: 0, running: running)
        }

        let root = profile.resolvingSymlinksInPath().path + "/"
        var copied = 0
        var markers = 0

        for store in chatStores {
            let src = source.appending(path: store)
            let dst = profile.appending(path: store)
            guard let sourceAccountDir = counterpartDirectory(in: src, for: account) else { continue }
            let from = src.appending(path: sourceAccountDir)
            let into = dst.appending(path: counterpartDirectory(in: dst, for: account) ?? account)

            // The rule the rest of this app is built on. A folder that
            // resolves outside the profile is one a graft has linked or
            // stashed away, and filling it files these records into the store
            // next door rather than into this one.
            guard !isStashedAway(into),
                  into.resolvingSymlinksInPath().path.hasPrefix(root)
            else {
                Diagnostics.note("adopt.skipped", [
                    "profile": profile.path, "store": store,
                    "because": "this profile's folder for the account is not its own",
                ])
                continue
            }

            for org in (try? fm.contentsOfDirectory(atPath: from.path)) ?? []
            where !org.hasPrefix(".") && !org.hasSuffix(stashSuffix) {
                let orgFrom = from.appending(path: org)
                guard isDirectory(orgFrom) else { continue }
                let orgInto = into.appending(path: counterpartDirectory(in: into, for: org) ?? org)
                try? fm.createDirectory(at: orgInto, withIntermediateDirectories: true)
                for name in (try? fm.contentsOfDirectory(atPath: orgFrom.path)) ?? []
                where isMirrored(name) {
                    let to = orgInto.appending(path: name)
                    guard !exists(to),
                          (try? fm.copyItem(at: orgFrom.appending(path: name), to: to)) != nil
                    else { continue }
                    if name.hasPrefix("local_") { copied += 1 } else { markers += 1 }
                }
            }
        }

        Diagnostics.note("adopt", [
            "from": source.lastPathComponent, "into": profile.lastPathComponent,
            "account": account, "copied": copied, "markers": markers,
        ])
        return Adoption(copied: copied)
    }

    // MARK: - Removing a profile

    /// Compares two locations by their real path. `deletingLastPathComponent`
    /// leaves a trailing slash behind, and symlinked parents (a temporary
    /// directory, /var) would otherwise look like different places.
    static func samePath(_ a: URL, _ b: URL) -> Bool {
        func normalize(_ url: URL) -> String {
            var path = url.resolvingSymlinksInPath().standardizedFileURL.path
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        return normalize(a) == normalize(b)
    }

    enum ProfileError: LocalizedError, Equatable {
        case mainProfile
        case graftFolder
        case outsideApplicationSupport
        case running

        var errorDescription: String? {
            switch self {
            case .mainProfile:
                return L10n.text("That folder belongs to Claude itself and will not be deleted.")
            case .graftFolder:
                return L10n.text("That folder belongs to Claude Graft itself and will not be deleted.")
            case .outsideApplicationSupport:
                return L10n.text("Only folders directly inside ~/Library/Application Support can be deleted.")
            case .running:
                return L10n.text("Claude is still running on this profile. Quit it first.")
            }
        }
    }

    // Launchers may go ahead without the state lock. Take both before saving a folder removal.
    static func withDeletionLocks<T>(includingProfile: Bool, _ work: () throws -> T) throws -> T {
        guard enterStateLock(waiting: false) else { throw StateLockError.unavailable }
        defer { leaveStateLock() }
        if includingProfile { return try SidebarSync.withRequiredLaunchLock(work) }
        return try work()
    }

    /// Deletes a profile's data. Guarded on every side: the folder has to sit
    /// directly in Application Support, must not be Claude's own profile, and
    /// must not be in use. Losing one means losing a login and its chats.
    static func deleteProfile(_ url: URL) throws {
        try withDeletionLocks(includingProfile: true) {
            try deleteProfileUnderLocks(url, removing: fm.removeItem(at:))
        }
    }

    static func deleteProfileUnderLocks(_ profile: URL, removing remove: (URL) throws -> Void) throws {
        guard !samePath(profile, mainProfile) else { throw ProfileError.mainProfile }
        guard isStandardProfile(profile),
              !profile.lastPathComponent.isEmpty
        else { throw ProfileError.outsideApplicationSupport }
        // By name as well as by path. The disk folds case, and a path that
        // does not resolve to the spelling on disk compares as another place.
        guard !isNamed(profile.lastPathComponent, "Claude")
        else { throw ProfileError.mainProfile }
        guard !samePath(profile, graftFolder), !isNamed(profile.lastPathComponent, graftFolderName)
        else { throw ProfileError.graftFolder }
        guard !isSymlink(profile), validateFolder(profile.lastPathComponent) == nil
        else { throw ProfileError.outsideApplicationSupport }
        guard !isRunning(profile: profile) else { throw ProfileError.running }
        try forgetMirrors(of: profile) {
            if isDirectory(profile) { try remove(profile) }
        }
    }

    // MARK: - Launching

    /// Run a tool to completion and hand back its exit status.
    ///
    /// This waits on a semaphore rather than calling `waitUntilExit`, which
    /// spins the calling thread's run loop. On the main thread that re-enters
    /// AppKit, so a call made during a view update would come back round into
    /// layout and crash. Blocking outright is the safe behaviour.
    @discardableResult
    static func runTool(_ tool: String, _ arguments: [String]) -> Int32 {
        guard fm.isExecutableFile(atPath: tool) else { return -1 }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in finished.signal() }
        do { try task.run() } catch { return -1 }
        finished.wait()
        return task.terminationStatus
    }

    /// Same discipline as `runTool`, with the output collected. The pipe is
    /// drained on another queue so a tool that outruns the buffer cannot wedge
    /// the caller.
    static func output(_ tool: String, _ arguments: [String]) -> String {
        guard fm.isExecutableFile(atPath: tool) else { return "" }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        var collected = Data()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            collected = pipe.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        do {
            try task.run()
        } catch {
            // Nothing will ever close the write end, so release the reader.
            try? pipe.fileHandleForWriting.close()
            drained.wait()
            return ""
        }
        drained.wait()
        return String(decoding: collected, as: UTF8.self)
    }

    /// Regex metacharacters have to survive being put inside a pgrep pattern.
    static func escapedForPattern(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if "\\.[]()*+?{}|^$".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    /// Anchored at the end of the argument. Without that, one profile's path is
    /// a prefix of another's — `…/Claude` sits inside `…/Claude-2` — and every
    /// profile looks like it is running as soon as any longer-named one is.
    static func dataDirPattern(for profile: URL) -> String {
        "user-data-dir=\(escapedForPattern(profile.path))([[:space:]]|$)"
    }

    static func isRunning(profile: URL) -> Bool {
        // Claude launched the ordinary way carries no --user-data-dir at all,
        // so the main profile has to be recognised by the absence of one.
        if samePath(profile, mainProfile) { return defaultInstanceIsRunning() }
        return runTool("/usr/bin/pgrep", ["-f", dataDirPattern(for: profile)]) == 0
    }

    /// True when a Claude is running on no profile in particular.
    static func defaultInstanceIsRunning() -> Bool {
        commandLines().contains(where: isDefaultInstance)
    }

    /// Claude itself rather than one of the processes it starts: not a helper,
    /// and not the bundled command line, whose path is lowercase.
    static func isClaudeProcess(_ command: String) -> Bool {
        command.contains("Claude.app/Contents/MacOS/Claude")
            && !command.contains("Helper")
    }

    static func isClaudeInstallerProcess(_ command: String) -> Bool {
        installerProcessCheck()(command)
    }

    /// The installer test with its two paths worked out once, for a whole
    /// process listing. Finding Claude's app looks at the disk, and asked again
    /// for each of the seven hundred lines a listing here has, every five
    /// seconds, it cost more than everything else the listing is read for.
    static func installerProcessCheck() -> (String) -> Bool {
        // A terminal following ShipIt's log has the same name in its arguments.
        // Only the executable's location is evidence of an installer running.
        let framework = claudeApp.appending(path: "Contents/Frameworks/Squirrel.framework").path + "/"
        let cached = fm.homeDirectoryForCurrentUser.appending(path: "Library/Caches/com.anthropic.claudefordesktop.ShipIt/ShipIt").path
        let cachedWithArguments = cached + " "
        return { command in
            if command.hasPrefix(framework), command.contains("/ShipIt ") || command.hasSuffix("/ShipIt") { return true }
            return command == cached || command.hasPrefix(cachedWithArguments)
        }
    }

    /// A file's modification date from one `lstat`, which like
    /// `attributesOfItem` does not follow a link. That call reads a dozen
    /// attributes to hand back this one, and over every record of every Claude
    /// every two seconds it cost eight times as much.
    static func modificationDate(atPath path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                        + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    /// The main binary of Claude itself, on no profile in particular.
    static func isDefaultInstance(_ command: String) -> Bool {
        isClaudeProcess(command) && !command.contains("--user-data-dir=")
    }

    /// `dataDirPattern`'s anchoring, for a command line already in hand.
    /// Without it one profile's path is a prefix of another's and every
    /// shorter-named profile looks like it is running.
    static func carriesDataDir(_ command: String, _ profile: URL) -> Bool {
        let needle = "user-data-dir=\(profile.path)"
        var rest = command[...]
        while let found = rest.range(of: needle) {
            if found.upperBound == command.endIndex || command[found.upperBound] == " " {
                return true
            }
            rest = command[found.upperBound...]
        }
        return false
    }

    static func commandLines() -> [String] {
        processes().map(\.command)
    }

    /// Every process on the machine, paired with the pid that owns it.
    ///
    /// `ps` rather than `pgrep`, and not only for the pid: pgrep leaves out its
    /// own ancestors, so a Claude that started the process doing the asking is
    /// a Claude it will not report.
    static func processes() -> [(id: pid_t, command: String)] {
        output("/bin/ps", ["-Ao", "pid=,command="])
            .split(separator: "\n")
            .compactMap { line in
                let text = line.trimmingCharacters(in: .whitespaces)
                guard let gap = text.firstIndex(of: " "),
                      let id = pid_t(text[text.startIndex..<gap])
                else { return nil }
                return (id, String(text[text.index(after: gap)...]))
            }
    }

    /// The pid of the Claude holding this profile, if one holds it.
    ///
    /// `isRunning` answers with a pgrep, which is all a yes or no needs but the
    /// wrong tool here: every helper Claude starts carries the same
    /// `--user-data-dir`, so the first pid pgrep offers is a renderer. Only the
    /// browser process answers to being shown.
    static func processIdentifier(of profile: URL) -> pid_t? {
        let claudes = processes().filter { isClaudeProcess($0.command) }
        if samePath(profile, mainProfile) {
            return claudes.first { isDefaultInstance($0.command) }?.id
        }
        return claudes.first { carriesDataDir($0.command, profile) }?.id
    }

    /// Show the Claude that is already there, the way clicking a Dock icon
    /// would. Two of them, because neither half does the other's job.
    ///
    /// The activation is what brings it forward: reopen on its own was
    /// measured leaving the app exactly where it was in the stacking order,
    /// three times out of three. The reopen is what gets a window back. Claude
    /// answers Electron's `window-all-closed` with an empty handler, so closing
    /// the last window leaves the process alive with nothing on screen, and its
    /// `activate` handler — which is what a reopen fires — builds the main
    /// window again when it finds none.
    @discardableResult
    static func reveal(pid: pid_t) -> Bool {
        let reopen = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        // No reply is waited for. The answer would arrive on a run loop a
        // background queue does not have, and there is nothing in it worth
        // holding a click for.
        let delivered = (try? reopen.sendEvent(options: [.noReply], timeout: 5)) != nil
        onMain { NSRunningApplication(processIdentifier: pid)?.activate(options: []) }
        return delivered
    }

    /// Every caller here reaches `open` from a background queue, because
    /// finding out who is running means reading `ps`. The activation is AppKit,
    /// so it goes back.
    static func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// Always a new instance. LaunchServices left to pick for itself reopens
    /// whichever instance of the bundle started first — measured, with three
    /// running — and that is somebody else's profile.
    static func launchArguments(for profile: URL, inBackground: Bool = false) -> [String] {
        var arguments = ["-n", "-a", claudeApp.path]
        if inBackground { arguments.insert("-g", at: 0) }
        // The main profile is the one launched with no --user-data-dir at all,
        // and that absence is the only mark it has. Naming it here would start
        // a Claude that nothing afterwards recognises as the main one.
        if !samePath(profile, mainProfile) {
            arguments += ["--args", "--user-data-dir=\(profile.path)"]
        }
        return arguments
    }

    @discardableResult
    private static func launch(profile: URL, inBackground: Bool = false, synchronizeSidebar: Bool,
                               stillCurrent: () -> Bool = { true }) -> Bool {
        SidebarSync.withLaunchLock {
            guard stillCurrent() else { return false }
            if isRunning(profile: profile) {
                if inBackground { return true }
                return processIdentifier(of: profile).map { reveal(pid: $0) } ?? false
            }
            if synchronizeSidebar {
                SidebarSync.synchronize(beforeOpening: profile)
                SidebarSync.synchronizeProjectOrder(beforeOpening: profile)
            }
            PoolEnvironment.settle(beforeOpening: profile) {
                PoolEnvironment.ensureRelay(PoolEnvironment.readJournal().relay)
            }
            do {
                return try ClaudeUpdateGate.withLaunchPermission {
                    stillCurrent() && runTool("/usr/bin/open", launchArguments(for: profile, inBackground: inBackground)) == 0
                }
            } catch {
                Diagnostics.note("updates.launch-blocked", ["profile": profile.lastPathComponent,
                                                            "reason": error.localizedDescription])
                return false
            }
        }
    }

    /// Mirror, file, then write down what the pass left behind.
    ///
    /// The three go together and in this order. Mirroring runs first because a
    /// record arriving that way has to be on disk before the sweep decides
    /// whether anyone has filed one. The report runs last because it is the
    /// file somebody reads after an incident, and a pass that leaves it
    /// describing the previous one is a pass that cannot be reconstructed —
    /// which is what pressing Open used to do, having been given the first two
    /// steps and not the third.
    @discardableResult
    static func squareUp(filingInto profiles: [URL],
                         checkingRunning: Bool = true) -> [SessionFacts]? {
        withStateLock {
            mirrorKnownPairs()
            let filed = fileMissingSessionRecords(filingInto: profiles)
            writeStateReport(checkingRunning: checkingRunning)
            return filed
        }
    }

    /// Opening a profile that is already open shows the Claude that is there.
    ///
    /// Claude Desktop never takes Electron's single-instance lock, so nothing
    /// on its side refuses a second process on one `--user-data-dir`: both come
    /// up and both write the same chat store, which is the one loss this app
    /// warns about everywhere else. Pressing Open twice was all it took.
    ///
    /// Records are filed on the way in because that is the only moment they are
    /// read: Claude builds its sidebar as it starts, so one landing a second
    /// later waits for the next launch to be seen. That is why the filing sits
    /// ahead of `launch` and behind the running check — a Claude already up
    /// read its store when it started and is not about to read it again.
    ///
    /// And why a pid that cannot be found does not skip it. `isRunning` asks
    /// pgrep while `processIdentifier` reads `ps` for the browser process
    /// alone, so the two can disagree — and returning there passed over the one
    /// case nothing else covers, since a press on a profile already open is not
    /// going to start anything and there is no timer behind it.
    @discardableResult
    static func open(profile: URL, inBackground: Bool = false) -> Bool {
        guard hasProfileParent(profile) else { return false }
        guard !isRunning(profile: profile) else {
            // A recovery can race Claude's own relaunch. It must neither open
            // a second process nor raise a window the updater kept hidden.
            if inBackground { return true }
            var shown = false
            if let pid = processIdentifier(of: profile) { shown = reveal(pid: pid) }
            squareUp(filingInto: [profile, mainProfile])
            return shown
        }
        guard prepareUpdatePolicy(for: profile) else { return false }
        let prepared = squareUp(filingInto: [profile, mainProfile]) != nil
        // Filing can take long enough for Claude's own relaunch to arrive.
        if inBackground && isRunning(profile: profile) { return true }
        return launch(profile: profile, inBackground: inBackground, synchronizeSidebar: prepared) {
            hasProfileParent(profile)
        }
    }

    /// What a generated shortcut does when clicked.
    static func run(_ config: GraftConfig, from file: URL) {
        func stillCurrent() -> Bool { config.isCurrent(at: file) }
        guard stillCurrent() else {
            Diagnostics.note("launcher.invalid-profile", [:])
            return
        }
        Diagnostics.who = "launcher:" + URL(fileURLWithPath: config.profileDir).lastPathComponent
        let profile = URL(fileURLWithPath: config.profileDir)
        Diagnostics.note("launcher.run", [
            "profile": profile.lastPathComponent,
            "source": config.sourceDir ?? "",
        ])
        let filing = [profile, mainProfile]
            + (config.sourceDir.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
                .map { [$0] } ?? [])

        // While it is running its files are open, so re-linking is off the
        // table and the Claude already on them is the whole answer.
        //
        // Records are still filed on the way past, after the window is up. A
        // profile that is already open is the one case where nothing else
        // will do it: the sweep has no timer, and this press is not going to
        // start anything. Without this, going looking for a chat that had not
        // arrived yet was the one act guaranteed to leave it not arriving —
        // the press that should have fetched it did nothing at all, and the
        // session waited on a launch that had already happened.
        guard !isRunning(profile: profile) else {
            if let pid = processIdentifier(of: profile) { reveal(pid: pid) }
            withStateLock {
                guard stillCurrent() else { return }
                squareUp(filingInto: filing, checkingRunning: false)
            }
            return
        }
        guard prepareUpdatePolicy(for: profile) else { return }
        // After the links, so a record filed through a graft lands where the
        // link now points rather than where it pointed last time. The mirror
        // runs here for the same reason and one more: this profile may be the
        // source somebody else borrows from, and opening it is the only
        // moment their changes have to reach the sidebar about to be built.
        //
        // One hold for both, so no other pass reads the pairs between the
        // links changing and the mirror catching up with them; and let go
        // before `launch`, which takes the launch lock, so the two locks are
        // never held in both orders.
        let prepared: Bool? = withStateLock {
            guard stillCurrent() else { return false }
            apply(config)
            squareUp(filingInto: filing, checkingRunning: false)
            return true
        }
        guard prepared != false else { return }
        launch(profile: profile, synchronizeSidebar: prepared != nil, stillCurrent: stillCurrent)
    }

    private static func prepareUpdatePolicy(for profile: URL) -> Bool {
        do {
            try ClaudeUpdateGate.requireLaunchAllowed()
            try ManualUpdates.synchronize([mainProfile, profile])
            return true
        } catch {
            Diagnostics.note("updates.policy-failed", ["profile": profile.lastPathComponent,
                                                       "reason": error.localizedDescription])
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            return false
        }
    }

    /// Bring a profile's storage in line with its configuration.
    static func apply(_ config: GraftConfig) {
        guard enterStateLock() else { return }
        defer { leaveStateLock() }
        guard config.validForShortcut else { return }
        let profile = URL(fileURLWithPath: config.profileDir)
        if isStandardProfile(profile) {
            try? fm.createDirectory(at: profile, withIntermediateDirectories: true)
        }
        if let source = config.sourceDir, !source.isEmpty {
            graft(from: URL(fileURLWithPath: source), into: profile)
        } else {
            ungraft(profile)
        }
    }
}
