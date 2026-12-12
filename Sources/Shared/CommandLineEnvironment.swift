import Foundation

/// The two lines that send Claude Code run outside Claude — in a terminal, an
/// editor, or an app that starts it — through the relay. They live in the
/// `env` block of `~/.claude/settings.json`, which every one of those reads as
/// it starts.
///
/// The values are plain text, so every part of Graft can take them out with no
/// key. A name is Graft's only while it holds exactly Graft's value; a proxy or
/// a certificate a person set there is theirs, and the lines never go in beside it.
enum CommandLineEnvironment {
    static var settingsFileOverride: URL?

    static var settingsFile: URL {
        settingsFileOverride
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/settings.json")
    }

    /// When the lines last came out, for whoever decides whether the relay may
    /// stop: a Claude Code started before then keeps the proxy it read.
    static var recordFile: URL { UsagePool.directory.appending(path: "command-line.json") }

    struct Reading: Equatable {
        /// Some name holds exactly one of Graft's values.
        var holding: Bool
        /// Both lines, once each.
        var complete: Bool
        /// One of Graft's names holding a value of the person's own.
        var conflict: String?

        static let empty = Reading(holding: false, complete: false, conflict: nil)
    }

    enum Outcome: Equatable {
        case unchanged
        case written
        /// The file would not read, or changed while it was being edited.
        case refused
    }

    /// Nil is a file that cannot be judged, which is never written.
    static func read() -> Reading? {
        let file = settingsFile.resolvingSymlinksInPath()
        guard let data = try? Data(contentsOf: file) else {
            return Graft.exists(settingsFile) ? nil : .empty
        }
        return read(data)
    }

    static func read(_ data: Data) -> Reading? {
        guard let members = topLevel(data) else { return nil }
        guard let env = members.first(where: { $0.key == "env" }) else { return .empty }
        guard case .object(let variables) = env.value else { return nil }
        return reading(of: variables)
    }

    /// Puts both lines in, unless a value of the person's own stands under
    /// either name. Lines already exactly in place are not written again.
    @discardableResult
    static func putIn() -> Outcome {
        edit { variables in
            let found = reading(of: variables)
            guard found.conflict == nil else { return nil }
            if found.complete, variables.filter(isLine).count == 2 { return variables }
            var kept = variables.filter { !isLine($0) }
            for (name, value) in PoolEnvironment.lines.sorted(by: { $0.key < $1.key }) {
                kept.append(OrderedJSON.Member(key: name, text: quoted(name), value: .scalar(quoted(value))))
            }
            return kept
        }
    }

    /// Takes out every name holding exactly one of Graft's values, whatever
    /// stands beside it, and notes when.
    @discardableResult
    static func takeOut(now: Date = Date()) -> Outcome {
        let outcome = edit { variables in variables.filter { !isLine($0) } }
        // A zap has taken the folder; a record would make it again.
        if outcome == .written, FileManager.default.fileExists(atPath: UsagePool.directory.path) {
            let record = (try? JSONEncoder().encode(["takenOut": now.timeIntervalSince1970])) ?? Data()
            FileManager.default.createFile(atPath: recordFile.path, contents: record,
                                           attributes: [.posixPermissions: 0o600])
        }
        return outcome
    }

    static func takenOut() -> Date? {
        guard let data = try? Data(contentsOf: recordFile),
              let record = try? JSONDecoder().decode([String: Double].self, from: data),
              let seconds = record["takenOut"] else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Whether a Claude Code that read the lines before they came out may
    /// still be running, which keeps the relay wanted. Forgets the date once
    /// nothing that old is left.
    static func stillPointing() -> Bool {
        guard let since = takenOut() else { return false }
        if PoolPeer.claudeCodeStarted(before: since) { return true }
        unlink(recordFile.path)
        return false
    }

    // MARK: - Lines

    /// Names are matched without regard to case: `https_proxy` is read too.
    private static func lineName(of variable: OrderedJSON.Member) -> String? {
        PoolEnvironment.lines.keys.first { variable.key.caseInsensitiveCompare($0) == .orderedSame }
    }

    private static func isLine(_ variable: OrderedJSON.Member) -> Bool {
        guard let line = lineName(of: variable), case .scalar(let text) = variable.value else { return false }
        return decoded(text) == PoolEnvironment.lines[line]
    }

    private static func reading(of variables: [OrderedJSON.Member]) -> Reading {
        var ours: [String] = []
        var conflict: String?
        for variable in variables {
            guard let line = lineName(of: variable) else { continue }
            if isLine(variable) { ours.append(line) } else { conflict = conflict ?? line }
        }
        return Reading(holding: !ours.isEmpty,
                       complete: Set(ours) == Set(PoolEnvironment.lines.keys),
                       conflict: conflict)
    }

    // MARK: - The file

    /// Only the `env` block changes; every other member keeps its place and
    /// its text, and the whole is laid out the way Claude Code writes it.
    private static func edit(_ change: ([OrderedJSON.Member]) -> [OrderedJSON.Member]?) -> Outcome {
        // A settings file kept as a link into a dotfiles folder stays one.
        let file = settingsFile.resolvingSymlinksInPath()
        let existing = try? Data(contentsOf: file)
        if existing == nil, Graft.exists(settingsFile) { return .refused }
        var members: [OrderedJSON.Member] = []
        if let existing {
            guard let found = topLevel(existing) else { return .refused }
            members = found
        }
        let index = members.firstIndex { $0.key == "env" }
        var variables: [OrderedJSON.Member] = []
        if let index {
            guard case .object(let found) = members[index].value else { return .refused }
            variables = found
        }
        guard let changed = change(variables) else { return .refused }
        guard changed != variables else { return .unchanged }
        if let index {
            if changed.isEmpty { members.remove(at: index) } else { members[index].value = .object(changed) }
        } else {
            members.append(OrderedJSON.Member(key: "env", text: quoted("env"), value: .object(changed)))
        }
        var text = OrderedJSON.object(members).written()
        if existing.map({ $0.last == 0x0A }) ?? true { text += "\n" }
        return replace(file, with: Data(text.utf8), expecting: existing) ? .written : .refused
    }

    private static func replace(_ file: URL, with data: Data, expecting before: Data?) -> Bool {
        let fm = FileManager.default
        let folder = file.deletingLastPathComponent()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let permissions = (try? fm.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber
        let temporary = folder.appending(path: ".\(file.lastPathComponent).graft-\(UUID().uuidString)")
        guard fm.createFile(atPath: temporary.path, contents: data,
                            attributes: [.posixPermissions: permissions ?? NSNumber(value: 0o644)])
        else { return false }
        // Claude Code saving the file in the meantime wins; the next pass reads its version.
        let unchanged = before == nil ? !Graft.exists(settingsFile)
            : settingsFile.resolvingSymlinksInPath().path == file.path && (try? Data(contentsOf: file)) == before
        guard unchanged, rename(temporary.path, file.path) == 0 else {
            unlink(temporary.path)
            return false
        }
        return true
    }

    /// Strict JSON only: a file the system parser refuses is not one to rewrite.
    private static func topLevel(_ data: Data) -> [OrderedJSON.Member]? {
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any],
              case .object(let members)? = OrderedJSON.parse(data),
              members.filter({ $0.key == "env" }).count <= 1 else { return nil }
        return members
    }

    static func decoded(_ text: String) -> String? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) as? String
    }

    /// As `JSON.stringify` writes a string.
    static func quoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

/// JSON as it was written: members in their order, each value in its own
/// text, so a settings file comes back with only the lines changed.
private indirect enum OrderedJSON: Equatable {
    case object([Member])
    case array([OrderedJSON])
    /// A string with its quotes and escapes, a number, or a literal.
    case scalar(String)

    struct Member: Equatable {
        var key: String
        var text: String
        var value: OrderedJSON
    }

    static func parse(_ data: Data) -> OrderedJSON? {
        var parser = Parser(bytes: [UInt8](data))
        guard let value = parser.value(depth: 0) else { return nil }
        parser.skipSpace()
        return parser.at == parser.bytes.count ? value : nil
    }

    /// Two spaces a level, as `JSON.stringify(value, null, 2)`.
    func written(indent: Int = 0) -> String {
        let inner = String(repeating: "  ", count: indent + 1)
        let outer = String(repeating: "  ", count: indent)
        switch self {
        case .scalar(let text):
            return text
        case .array(let items):
            guard !items.isEmpty else { return "[]" }
            return "[\n" + items.map { inner + $0.written(indent: indent + 1) }.joined(separator: ",\n")
                + "\n" + outer + "]"
        case .object(let members):
            guard !members.isEmpty else { return "{}" }
            return "{\n" + members.map { inner + $0.text + ": " + $0.value.written(indent: indent + 1) }
                .joined(separator: ",\n") + "\n" + outer + "}"
        }
    }

    private struct Parser {
        let bytes: [UInt8]
        var at = 0

        mutating func skipSpace() {
            while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 }
        }

        private func next(is byte: UInt8) -> Bool { at < bytes.count && bytes[at] == byte }

        mutating func value(depth: Int) -> OrderedJSON? {
            guard depth < 64 else { return nil }
            skipSpace()
            guard at < bytes.count else { return nil }
            switch bytes[at] {
            case UInt8(ascii: "{"):
                at += 1
                var members: [Member] = []
                skipSpace()
                if next(is: UInt8(ascii: "}")) {
                    at += 1
                    return .object(members)
                }
                while true {
                    skipSpace()
                    guard let text = string(), let key = CommandLineEnvironment.decoded(text) else { return nil }
                    skipSpace()
                    guard next(is: UInt8(ascii: ":")) else { return nil }
                    at += 1
                    guard let item = value(depth: depth + 1) else { return nil }
                    members.append(Member(key: key, text: text, value: item))
                    skipSpace()
                    if next(is: UInt8(ascii: ",")) {
                        at += 1
                        continue
                    }
                    guard next(is: UInt8(ascii: "}")) else { return nil }
                    at += 1
                    return .object(members)
                }
            case UInt8(ascii: "["):
                at += 1
                var items: [OrderedJSON] = []
                skipSpace()
                if next(is: UInt8(ascii: "]")) {
                    at += 1
                    return .array(items)
                }
                while true {
                    guard let item = value(depth: depth + 1) else { return nil }
                    items.append(item)
                    skipSpace()
                    if next(is: UInt8(ascii: ",")) {
                        at += 1
                        continue
                    }
                    guard next(is: UInt8(ascii: "]")) else { return nil }
                    at += 1
                    return .array(items)
                }
            case UInt8(ascii: "\""):
                return string().map(OrderedJSON.scalar)
            default:
                let start = at
                while at < bytes.count, !Self.ends(bytes[at]) { at += 1 }
                guard at > start else { return nil }
                return .scalar(String(decoding: bytes[start..<at], as: UTF8.self))
            }
        }

        mutating func string() -> String? {
            guard next(is: UInt8(ascii: "\"")) else { return nil }
            let start = at
            at += 1
            while at < bytes.count {
                switch bytes[at] {
                case UInt8(ascii: "\\"):
                    at += 2
                case UInt8(ascii: "\""):
                    at += 1
                    return String(decoding: bytes[start..<at], as: UTF8.self)
                default:
                    at += 1
                }
            }
            return nil
        }

        private static func ends(_ byte: UInt8) -> Bool {
            [UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]"), 0x20, 0x09, 0x0A, 0x0D].contains(byte)
        }
    }
}
