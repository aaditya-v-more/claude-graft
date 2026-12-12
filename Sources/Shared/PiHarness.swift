import Foundation

/// Pi, the coding agent, as Graft sees it: its folder, whether
/// `@gotgenes/pi-anthropic-auth` is among its packages, its Anthropic login,
/// and the add-on Graft puts in its extensions folder while Pi draws on
/// another account. That file is the only thing of Pi's Graft ever writes.
enum PiHarness {
    /// A test's scratch folder in place of `~/.pi/agent`.
    static var agentDirectoryOverride: URL?

    static var agentDirectory: URL {
        agentDirectoryOverride ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".pi/agent")
    }

    static var addOnFile: URL { agentDirectory.appending(path: "extensions/claude-graft.ts") }
    static let addOnName = "claude-graft.ts"
    static let anthropicAuth = "@gotgenes/pi-anthropic-auth"
    static let installAnthropicAuth = "pi install npm:@gotgenes/pi-anthropic-auth"

    static var isInstalled: Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: agentDirectory.path, isDirectory: &folder) && folder.boolValue
    }

    private static func settings() -> [String: Any]? {
        (try? Data(contentsOf: agentDirectory.appending(path: "settings.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Pi lists a package as its source, `npm:…` or `git:…`, or as an object
    /// carrying one.
    static func hasAnthropicAuth() -> Bool {
        guard let packages = settings()?["packages"] as? [Any] else { return false }
        return packages.contains { entry in
            let source = (entry as? String) ?? ((entry as? [String: Any])?["source"] as? String) ?? ""
            return source.contains("gotgenes/pi-anthropic-auth")
        }
    }

    /// Its `sessionDir` setting when that names a folder outright: a relative
    /// one, `--session-dir` and the environment belong to one Pi alone.
    static var sessionsDirectory: URL {
        if let set = settings()?["sessionDir"] as? String {
            let path = (set as NSString).expandingTildeInPath
            if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        }
        return agentDirectory.appending(path: "sessions")
    }

    /// `<time>_<session>.jsonl`, in a folder named after where Pi ran.
    static func sessionFile(of session: String) -> URL? {
        let fm = FileManager.default
        let root = sessionsDirectory
        let suffix = "_\(session).jsonl"
        for folder in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where !folder.hasPrefix(".") {
            let place = root.appending(path: folder)
            if let name = ((try? fm.contentsOfDirectory(atPath: place.path)) ?? []).first(where: { $0.hasSuffix(suffix) }) {
                return place.appending(path: name)
            }
        }
        return nil
    }

    /// What Pi's own list of sessions calls one: the name `/name` gave it, or
    /// else the first thing asked in it, on one line. Each read goes on from
    /// where the last stopped, since Pi only ever adds to the file.
    struct SessionTitle: Equatable {
        private(set) var offset: UInt64 = 0
        private(set) var named: String?
        private(set) var asked: String?
        var title: String? { named ?? asked }

        mutating func read(_ url: URL) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            // Shorter than what was read: no longer the file that was read.
            if size < offset { self = SessionTitle() }
            guard size > offset, (try? handle.seek(toOffset: offset)) != nil else { return }
            let data = handle.readDataToEndOfFile()
            // A line still being written waits for the next read.
            guard let end = data.lastIndex(of: 0x0A) else { return }
            for line in data[data.startIndex..<end].split(separator: 0x0A) {
                if line.range(of: Self.info) != nil, let info = Self.entry(line, type: "session_info") {
                    // The latest wins, and one with no name takes the name back.
                    named = Self.oneLine(info["name"] as? String)
                } else if asked == nil, line.range(of: Self.user) != nil,
                          let message = Self.entry(line, type: "message")?["message"] as? [String: Any],
                          message["role"] as? String == "user" {
                    asked = Self.oneLine(Self.text(of: message["content"]))
                }
            }
            offset += UInt64(data.distance(from: data.startIndex, to: end) + 1)
        }

        private static let info = Data("\"type\":\"session_info\"".utf8)
        private static let user = Data("\"role\":\"user\"".utf8)

        private static func entry(_ line: Data, type: String) -> [String: Any]? {
            let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
            return entry?["type"] as? String == type ? entry : nil
        }

        private static func text(of content: Any?) -> String? {
            if let text = content as? String { return text }
            return (content as? [[String: Any]])?.filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }.joined(separator: " ")
        }

        private static func oneLine(_ text: String?) -> String? {
            guard let words = text?.split(whereSeparator: \.isWhitespace), !words.isEmpty else { return nil }
            return String(words.joined(separator: " ").prefix(200))
        }
    }

    enum Login: Equatable {
        /// The token itself goes no further than the one lookup of whose it is.
        case found(digest: String, expires: Date?, token: String)
        case signedOut
        /// Caught as Pi renames a new file over it: nothing is decided.
        case unreadable
    }

    static func login() -> Login {
        let file = agentDirectory.appending(path: "auth.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return .signedOut }
        guard let data = try? Data(contentsOf: file),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .unreadable }
        guard let entry = root["anthropic"] as? [String: Any], entry["type"] as? String == "oauth",
              let access = entry["access"] as? String, !access.isEmpty
        else { return .signedOut }
        let expires = (entry["expires"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
        return .found(digest: UsagePool.digest(access), expires: expires, token: access)
    }

    enum Placed: Equatable { case written, unchanged, failed }

    private static let marker = Data("// Claude Graft for Pi.".utf8)

    // Pi's extensions folder can also hold a person's own file under this name.
    static var installedAddOn: Data? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: addOnFile.path),
              attributes[.type] as? FileAttributeType == .typeRegular, let data = try? Data(contentsOf: addOnFile),
              data.starts(with: marker) else { return nil }
        return data
    }

    /// Written only when it differs, by renaming a whole file over the old
    /// one, so a Pi starting at that moment never loads half of it.
    @discardableResult
    static func placeAddOn(from source: URL) -> Placed {
        guard let wanted = try? Data(contentsOf: source), wanted.starts(with: marker) else { return .failed }
        let existing = installedAddOn
        if existing == wanted { return .unchanged }
        guard existing != nil || !Graft.exists(addOnFile) else { return .failed }
        let folder = addOnFile.deletingLastPathComponent()
        let temporary = folder.appending(path: ".\(addOnName).\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try wanted.write(to: temporary, options: .withoutOverwriting)
            guard existing == installedAddOn, existing != nil || !Graft.exists(addOnFile),
                  rename(temporary.path, addOnFile.path) == 0 else {
                unlink(temporary.path)
                return .failed
            }
            return .written
        } catch {
            unlink(temporary.path)
            return .failed
        }
    }

    /// True when there was one to take out.
    @discardableResult
    static func removeAddOn() -> Bool {
        installedAddOn != nil && unlink(addOnFile.path) == 0
    }
}
