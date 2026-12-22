import Foundation

/// Has Claude Code compact a long conversation before another account answers
/// it. The new account holds none of its prompt cache, so it would write the
/// whole conversation again at the price of the conversation's own model.
/// Claude Code meets "prompt is too long" by having what it holds summarized
/// and sending the rest again, so the relay says that once, for a move, and
/// has a cheaper model write the summary.
enum PoolCompaction {
    enum Writer: String, CaseIterable {
        case haiku, sonnet, off

        var model: String? {
            switch self {
            case .haiku: return "claude-haiku-5-5"
            case .sonnet: return "claude-sonnet-5-6"
            case .off: return nil
            }
        }
    }

    /// Claude Code reads both numbers and keeps the more of the conversation
    /// word for word the closer they are.
    static let refusal = "prompt is too long: 1000001 tokens > 1000000 maximum"

    /// The summary, the latest exchange and the files Claude Code opens again
    /// come to half of this, so compacting anything shorter saves little.
    static let worthwhile = 40_000

    /// What Claude Code says a request is for. A version that does not say is
    /// never asked: one that cannot compact shows the refusal to the person.
    enum Purpose { case turn, summary, other }

    static func purpose(_ requestClass: String?) -> Purpose {
        switch requestClass {
        case "main": return .turn
        case "compaction": return .summary
        default: return .other
        }
    }

    /// About how many tokens the messages hold, at the four characters each
    /// that Claude Code counts by. A picture's data and a signature are not text.
    static func length(of body: Data) -> Int {
        func characters(_ value: Any) -> Int {
            if let text = value as? NSString { return text.length }
            if let list = value as? [Any] { return list.reduce(0) { $0 + characters($1) } }
            guard let object = value as? [String: Any] else { return 0 }
            return object.reduce(0) { $0 + (["data", "signature"].contains($1.key) ? 0 : characters($1.value)) }
        }
        let request = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        return request?["messages"].map { characters($0) / 4 } ?? 0
    }

    /// Claude Code's own request for a summary, for `model` to answer. Left
    /// out is what belongs to the model it was written for, and the cache
    /// marks, since nothing reads this prompt again.
    static func summaryRequest(_ body: Data, by model: String) -> Data? {
        func unmarked(_ value: Any) -> Any {
            if let list = value as? [Any] { return list.map(unmarked) }
            guard let object = value as? [String: Any] else { return value }
            // What a tool was called with is the conversation's own.
            return object.reduce(into: [String: Any]()) { kept, field in
                if field.key != "cache_control" {
                    kept[field.key] = ["input", "input_schema"].contains(field.key) ? field.value : unmarked(field.value)
                }
            }
        }
        guard let request = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              var short = unmarked(request) as? [String: Any] else { return nil }
        short["model"] = model
        for field in ["fallbacks", "speed"] { short[field] = nil }
        if var output = short["output_config"] as? [String: Any], output["effort"] != nil {
            output["effort"] = "medium"
            short["output_config"] = output
        }
        return try? JSONSerialization.data(withJSONObject: short, options: .withoutEscapingSlashes)
    }

    /// Whether Claude Code compacts by itself, as its settings say; with that
    /// off it shows the refusal instead. The settings file wins over the
    /// older place, which `/config` still writes.
    static func isOn() -> Bool {
        func read(_ file: URL) -> [String: Any] {
            (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        }
        let chosen = read(CommandLineEnvironment.settingsFile)
        let environment = chosen["env"] as? [String: Any] ?? [:]
        let stopped = ["DISABLE_COMPACT", "DISABLE_AUTO_COMPACT"].contains {
            environment[$0].map { !["", "0", "false", "no", "off"].contains("\($0)".lowercased()) } ?? false
        }
        return !stopped && (chosen["autoCompactEnabled"] as? Bool
                            ?? read(Graft.claudeConfigFile)["autoCompactEnabled"] as? Bool ?? true)
    }
}
