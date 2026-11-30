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

    /// Pi lists a package as its source, `npm:…` or `git:…`, or as an object
    /// carrying one.
    static func hasAnthropicAuth() -> Bool {
        guard let data = try? Data(contentsOf: agentDirectory.appending(path: "settings.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let packages = root["packages"] as? [Any]
        else { return false }
        return packages.contains { entry in
            let source = (entry as? String) ?? ((entry as? [String: Any])?["source"] as? String) ?? ""
            return source.contains("gotgenes/pi-anthropic-auth")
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

    /// Written only when it differs, by renaming a whole file over the old
    /// one, so a Pi starting at that moment never loads half of it.
    @discardableResult
    static func placeAddOn(from source: URL) -> Placed {
        guard let wanted = try? Data(contentsOf: source) else { return .failed }
        if (try? Data(contentsOf: addOnFile)) == wanted { return .unchanged }
        let folder = addOnFile.deletingLastPathComponent()
        let temporary = folder.appending(path: ".\(addOnName).\(getpid())")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try wanted.write(to: temporary)
            guard rename(temporary.path, addOnFile.path) == 0 else {
                try? FileManager.default.removeItem(at: temporary)
                return .failed
            }
            return .written
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return .failed
        }
    }

    /// True when there was one to take out.
    @discardableResult
    static func removeAddOn() -> Bool {
        (try? FileManager.default.removeItem(at: addOnFile)) != nil
    }
}
