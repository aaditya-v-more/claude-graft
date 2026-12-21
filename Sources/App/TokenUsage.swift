import Darwin
import Foundation

/// The tokens one answer used, as the service reported them in its `usage`.
struct TokenCounts: Equatable {
    var input = 0
    var output = 0
    var cacheWrite5m = 0
    var cacheWrite1h = 0
    var cacheRead = 0

    var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    /// Everything the model read, from the cache or not.
    var prompt: Int { input + cacheWrite + cacheRead }
    var total: Int { prompt + output }

    static func + (a: TokenCounts, b: TokenCounts) -> TokenCounts {
        TokenCounts(input: a.input + b.input, output: a.output + b.output,
                    cacheWrite5m: a.cacheWrite5m + b.cacheWrite5m,
                    cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h,
                    cacheRead: a.cacheRead + b.cacheRead)
    }

    static func += (a: inout TokenCounts, b: TokenCounts) { a = a + b }
}

/// One answer from the model, wherever its transcript put it.
struct TokenEntry: Equatable {
    /// The message and request ids, hashed. Claude Code writes an answer once
    /// per content block, and again into every fork and resumed copy.
    var key: UInt64
    var at: Date
    var model: String
    var counts: TokenCounts
    var fast = false
    /// What wrote the line. A fork or a resumed session starts with copies
    /// written by whatever wrote the original, so this is the answer's own.
    var entrypoint: String?
}

/// An answer with the session it was found in, after every copy of it but
/// one has been dropped.
struct TokenAnswer: Equatable {
    var session: String
    var entrypoint: String?
    var entry: TokenEntry
}

// MARK: - Reading transcripts

enum TokenTranscript {
    private static let marker = Array(#""usage":{"#.utf8)

    /// The answers in `data` from `start` on, and how far that reached: only
    /// whole lines are read, so a line still being written is left for later.
    static func read(_ data: Data, from start: Int = 0) -> (entries: [TokenEntry], consumed: Int) {
        var entries: [TokenEntry] = []
        var consumed = start
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress, start < raw.count else { return }
            var end = raw.count
            while end > start, raw[end - 1] != 0x0A { end -= 1 }
            consumed = end
            var cursor = start
            // Searched for rather than split into lines: an answer is one line
            // in ten, and the rest is often most of the file.
            while cursor < end,
                  let hit = memmem(base + cursor, end - cursor, marker, marker.count) {
                let at = base.distance(to: UnsafeRawPointer(hit))
                var lineStart = at
                while lineStart > cursor, raw[lineStart - 1] != 0x0A { lineStart -= 1 }
                let newline = memchr(base + at, 0x0A, end - at)
                let lineEnd = newline.map { base.distance(to: UnsafeRawPointer($0)) } ?? end
                cursor = lineEnd + 1
                let line = Data(bytes: base + lineStart, count: lineEnd - lineStart)
                guard let parsed = autoreleasepool(invoking: { entry(fromLine: line) }) else { continue }
                entries.append(parsed)
            }
        }
        return (entries, consumed)
    }

    static func entry(fromLine line: Data) -> TokenEntry? {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let at = (object["timestamp"] as? String).flatMap(date(from:))
        else { return nil }
        let model = message["model"] as? String ?? ""
        // Claude Code's own stand-in for an answer that never came.
        guard model != "<synthetic>" else { return nil }
        func number(_ dictionary: [String: Any], _ key: String) -> Int {
            (dictionary[key] as? NSNumber)?.intValue ?? 0
        }
        var counts = TokenCounts(input: number(usage, "input_tokens"),
                                 output: number(usage, "output_tokens"),
                                 cacheRead: number(usage, "cache_read_input_tokens"))
        let written = number(usage, "cache_creation_input_tokens")
        if let split = usage["cache_creation"] as? [String: Any] {
            counts.cacheWrite1h = min(written, number(split, "ephemeral_1h_input_tokens"))
        }
        counts.cacheWrite5m = written - counts.cacheWrite1h
        guard counts.total > 0 else { return nil }
        let id = message["id"] as? String ?? object["uuid"] as? String ?? ""
        let request = object["requestId"] as? String ?? ""
        return TokenEntry(key: hash("\(id):\(request)"), at: at, model: model, counts: counts,
                          fast: usage["speed"] as? String == "fast", entrypoint: object["entrypoint"] as? String)
    }

    /// FNV-1a, which is stable from one launch to the next where `Hasher` is not.
    static func hash(_ text: String) -> UInt64 {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01b3
        }
        return value
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let whole = ISO8601DateFormatter()

    /// Claude Code writes `2026-11-28T10:00:00.000Z`, read here by hand: the
    /// formatter took longer over the timestamp than parsing took over the line.
    static func date(from text: String) -> Date? {
        let b = Array(text.utf8)
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for i in range {
                guard (0x30...0x39).contains(b[i]) else { return nil }
                value = value * 10 + Int(b[i] - 0x30)
            }
            return value
        }
        if b.count == 24, b[4] == 0x2D, b[7] == 0x2D, b[10] == 0x54, b[13] == 0x3A,
           b[16] == 0x3A, b[19] == 0x2E, b[23] == 0x5A,
           let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
           let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
           let milli = number(20..<23), year >= 1970, (1...12).contains(month), (1...31).contains(day),
           hour < 24, minute < 60, second < 60 {
            // Days since 1970 in the Gregorian calendar, after Howard Hinnant's days_from_civil.
            let y = month <= 2 ? year - 1 : year
            let era = y / 400, yearOfEra = y % 400
            let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
            let days = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
            return Date(timeIntervalSince1970: Double(days * 86_400 + hour * 3_600 + minute * 60 + second)
                        + Double(milli) / 1_000)
        }
        return fractional.date(from: text) ?? whole.date(from: text)
    }

    /// Streaming writes the answer once per content block, and the early
    /// copies carry a placeholder for the output: keeping the first copy, as
    /// the usual tools do, undercounts every answer that had more than one block.
    static func keep(_ new: TokenEntry, over old: TokenEntry) -> Bool {
        new.counts.output > old.counts.output
    }
}

// MARK: - Every transcript, read once

/// Every answer in Claude Code's transcripts, kept between launches so that
/// only what was written since is read again.
final class TokenLedger {
    struct File: Equatable {
        var size: Int64
        var modified: Double
        /// How far the file has been read, always at the end of a line.
        var read: Int64
        /// When the transcript was first seen, which tells an original from a
        /// fork's copy of it.
        var created: Double
        var session: String
        var entries: [TokenEntry]
    }

    private(set) var files: [String: File] = [:]
    /// Where shared usage answered each conversation, by Claude or account
    /// key. Kept here because Graft's own configuration keeps only the newest.
    private(set) var holders: [String: String] = [:]
    let projects: URL
    let cacheFile: URL?
    private var loaded = false

    init(projects: URL, cacheFile: URL?) {
        self.projects = projects
        self.cacheFile = cacheFile
    }

    /// A transcript sits at `<project>/<session>.jsonl`; a subagent's at
    /// `<project>/<session>/subagents/<agent>.jsonl`, and it is that session's.
    static func session(of file: URL) -> String {
        let parent = file.deletingLastPathComponent()
        if parent.lastPathComponent == "subagents" {
            return parent.deletingLastPathComponent().lastPathComponent
        }
        return file.deletingPathExtension().lastPathComponent
    }

    /// Blocking: never on the main thread. Says whether anything changed.
    @discardableResult
    func refresh(holders heard: [String: String] = [:]) -> Bool {
        if !loaded { load() }
        let held = holders.merging(heard) { $1 }
        var changed = held != holders
        holders = held
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .creationDateKey, .isRegularFileKey]
        guard let walk = FileManager.default.enumerator(at: projects, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles]) else {
            changed = changed || !files.isEmpty
            files = [:]
            if changed { save() }
            return changed
        }
        var seen: Set<String> = []
        for case let url as URL in walk where url.pathExtension == "jsonl" {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            let path = url.path
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let created = values.creationDate?.timeIntervalSince1970
            seen.insert(path)
            let old = files[path].flatMap { file in
                created == nil || file.created == created ? file : nil
            }
            if let old, old.size == Int64(size), old.modified == modified { continue }
            // Only a growing transcript can resume at its old line boundary.
            var file = old.flatMap { $0.size < Int64(size) ? $0 : nil }
                ?? File(size: 0, modified: 0, read: 0,
                        created: created ?? modified,
                        session: Self.session(of: url), entries: [])
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { continue }
            let found = TokenTranscript.read(data, from: Int(file.read))
            file.entries = Self.merged(file.entries, found.entries)
            file.read = Int64(found.consumed)
            file.size = Int64(size)
            file.modified = modified
            files[path] = file
            changed = true
        }
        if !seen.isSuperset(of: files.keys) {
            files = files.filter { seen.contains($0.key) }
            changed = true
        }
        if changed { save() }
        return changed
    }

    static func merged(_ kept: [TokenEntry], _ new: [TokenEntry]) -> [TokenEntry] {
        var result = kept
        var index: [UInt64: Int] = [:]
        for (place, entry) in result.enumerated() { index[entry.key] = place }
        for entry in new {
            if let place = index[entry.key] {
                if TokenTranscript.keep(entry, over: result[place]) { result[place] = entry }
            } else {
                index[entry.key] = result.count
                result.append(entry)
            }
        }
        return result
    }

    /// One answer per key across every transcript. A copy in a fork has the
    /// same counts as the one it was copied from, and stays with the
    /// transcript that was there first, which is the one it was written in.
    func answers() -> [TokenAnswer] {
        var best: [UInt64: (answer: TokenAnswer, created: Double)] = [:]
        for file in files.values {
            for entry in file.entries {
                let answer = TokenAnswer(session: file.session, entrypoint: entry.entrypoint, entry: entry)
                guard let old = best[entry.key] else {
                    best[entry.key] = (answer, file.created)
                    continue
                }
                let tied = entry.counts.output == old.answer.entry.counts.output
                let earlier = file.created != old.created ? file.created < old.created
                    : file.session < old.answer.session
                if TokenTranscript.keep(entry, over: old.answer.entry) || (tied && earlier) {
                    best[entry.key] = (answer, file.created)
                }
            }
        }
        return best.values.map { $0.answer }
    }

    // MARK: Kept between launches

    private struct Stored: Codable {
        static let version = 2
        var version: Int
        var holders: [String: String]?
        var files: [String: StoredFile]
    }

    /// Rows of whole numbers, with each file's models named once, since there
    /// are a hundred thousand answers on a machine used every day.
    private struct StoredFile: Codable {
        var size: Int64
        var modified: Double
        var read: Int64
        var created: Double
        var session: String
        var models: [String]
        var entrypoints: [String]
        /// key, milliseconds since 1970, model, input, output, 5-minute
        /// writes, 1-hour writes, reads, fast, entrypoint or -1.
        var rows: [[Int64]]
    }

    private func load() {
        loaded = true
        guard let cacheFile, let data = try? Data(contentsOf: cacheFile),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.version == Stored.version else { return }
        holders = stored.holders ?? [:]
        files = stored.files.compactMapValues { file -> File? in
            guard file.read >= 0, file.read <= file.size else { return nil }
            let entries = file.rows.compactMap { row -> TokenEntry? in
                guard row.count == 10, row[2] >= 0, Int(row[2]) < file.models.count,
                      row[9] < file.entrypoints.count else { return nil }
                return TokenEntry(key: UInt64(bitPattern: row[0]),
                                  at: Date(timeIntervalSince1970: Double(row[1]) / 1000),
                                  model: file.models[Int(row[2])],
                                  counts: TokenCounts(input: Int(row[3]), output: Int(row[4]),
                                                      cacheWrite5m: Int(row[5]), cacheWrite1h: Int(row[6]),
                                                      cacheRead: Int(row[7])),
                                  fast: row[8] != 0,
                                  entrypoint: row[9] >= 0 ? file.entrypoints[Int(row[9])] : nil)
            }
            return File(size: file.size, modified: file.modified, read: file.read, created: file.created,
                        session: file.session, entries: entries)
        }
    }

    private func save() {
        guard let cacheFile else { return }
        let stored = Stored(version: Stored.version, holders: holders, files: files.mapValues { file -> StoredFile in
            var models: [String] = [], entrypoints: [String] = []
            var named: [String: Int64] = [:], wrote: [String: Int64] = [:]
            func index(_ name: String, in list: inout [String], _ known: inout [String: Int64]) -> Int64 {
                if let found = known[name] { return found }
                known[name] = Int64(list.count)
                list.append(name)
                return Int64(list.count - 1)
            }
            var rows: [[Int64]] = []
            for entry in file.entries {
                let counts = entry.counts
                rows.append([Int64(bitPattern: entry.key), Int64((entry.at.timeIntervalSince1970 * 1000).rounded()),
                             index(entry.model, in: &models, &named), Int64(counts.input), Int64(counts.output),
                             Int64(counts.cacheWrite5m), Int64(counts.cacheWrite1h), Int64(counts.cacheRead),
                             entry.fast ? 1 : 0,
                             entry.entrypoint.map { index($0, in: &entrypoints, &wrote) } ?? -1])
            }
            return StoredFile(size: file.size, modified: file.modified, read: file.read, created: file.created,
                              session: file.session, models: models, entrypoints: entrypoints, rows: rows)
        })
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: cacheFile, options: .atomic)
    }
}

// MARK: - What it would cost at API prices

/// Dollars per million tokens.
struct TokenPrice: Equatable {
    var input: Double
    var output: Double
    var write5m: Double
    var write1h: Double
    var read: Double

    func cost(_ counts: TokenCounts) -> Double {
        (Double(counts.input) * input + Double(counts.output) * output
            + Double(counts.cacheWrite5m) * write5m + Double(counts.cacheWrite1h) * write1h
            + Double(counts.cacheRead) * read) / 1_000_000
    }

    func scaled(_ factor: Double) -> TokenPrice {
        TokenPrice(input: input * factor, output: output * factor, write5m: write5m * factor,
                   write1h: write1h * factor, read: read * factor)
    }
}

/// Anthropic's published API prices, as of the date below. Cache writes are
/// 1.25× input for five minutes and 2× for an hour; reads differ by model.
enum TokenPricing {
    static let asOf = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 1).date!

    private static func standard(_ input: Double, _ output: Double, read: Double) -> TokenPrice {
        TokenPrice(input: input, output: output, write5m: input * 1.25, write1h: input * 2, read: read)
    }

    static let table: [String: TokenPrice] = {
        var table: [String: TokenPrice] = [:]
        func put(_ names: [String], _ price: TokenPrice) { for name in names { table[name] = price } }
        put(["fable-5-2", "mythos-5-2"], standard(8, 40, read: 0.20))
        put(["fable-5-1", "mythos-5-1"], standard(10, 50, read: 0.25))
        put(["fable-5", "mythos-5"], standard(10, 50, read: 1.00))
        put(["opus-5-6", "opus-5-5"], standard(4, 20, read: 0.20))
        put(["opus-5", "opus-4-8", "opus-4-7", "opus-4-6", "opus-4-5"], standard(5, 25, read: 0.50))
        put(["opus-4-1", "opus-4"], standard(15, 75, read: 1.50))
        put(["sonnet-5-6", "sonnet-5-5"], standard(2, 10, read: 0.10))
        put(["sonnet-5"], standard(2, 10, read: 0.20))
        put(["sonnet-4-6", "sonnet-4-5", "sonnet-4", "sonnet-3-7"], standard(3, 15, read: 0.30))
        put(["haiku-5-5"], standard(0.10, 0.50, read: 0.01))
        put(["haiku-4-5"], standard(1, 5, read: 0.10))
        put(["haiku-3-5"], standard(0.80, 4, read: 0.08))
        return table
    }()

    /// Fast mode, where it has a price of its own: twice the standard one.
    static let fastModels: Set<String> = ["opus-5-6", "opus-5-5", "opus-5", "opus-4-8", "fable-5-2", "mythos-5-2"]

    /// `claude-opus-5-5`, `claude-haiku-4-5-20251001`, `us.anthropic.claude-sonnet-4-5-v1:0`,
    /// `claude-opus-4-6@20260101` and `claude-sonnet-4-6[1m]` all come down
    /// to the family and version, the way the table names them.
    static func canonical(_ model: String) -> String? {
        var name = model.lowercased()
        guard let start = name.range(of: "claude-") else { return nil }
        name = String(name[start.upperBound...])
        for cut in ["@", "[", ":"] {
            if let range = name.range(of: cut) { name = String(name[..<range.lowerBound]) }
        }
        var parts = name.split(separator: "-").map(String.init)
        parts.removeAll { $0.count == 8 && $0.allSatisfy(\.isNumber) }
        if let last = parts.last, last.hasPrefix("v"), last.dropFirst().allSatisfy(\.isNumber) { parts.removeLast() }
        // The older naming put the version first: `claude-3-5-haiku`.
        if let family = parts.firstIndex(where: { !$0.allSatisfy(\.isNumber) }), family > 0 {
            parts = [parts[family]] + Array(parts[..<family]) + Array(parts[(family + 1)...])
        }
        return parts.isEmpty ? nil : parts.joined(separator: "-")
    }

    static func price(of entry: TokenEntry) -> TokenPrice? {
        guard let name = canonical(entry.model), var price = table[name] else { return nil }
        // Haiku 5.5 costs five times as much once the prompt passes 100K tokens.
        if name == "haiku-5-5", entry.counts.prompt > 100_000 { price = price.scaled(5) }
        if entry.fast, fastModels.contains(name) { price = price.scaled(2) }
        return price
    }

    static func cost(of entry: TokenEntry) -> Double? {
        price(of: entry)?.cost(entry.counts)
    }

    /// `Opus 5.5`, `Haiku 4.5`; a model from another provider keeps its own name.
    static func displayName(_ model: String) -> String {
        guard let name = canonical(model) else { return model }
        let parts = name.split(separator: "-").map(String.init)
        guard let family = parts.first else { return model }
        let version = parts.dropFirst().joined(separator: ".")
        return family.prefix(1).uppercased() + family.dropFirst() + (version.isEmpty ? "" : " " + version)
    }
}

// MARK: - Whose tokens they were

/// Who paid for a conversation. A transcript does not say: the owner it
/// names is the command line's login, whichever Claude did the talking.
enum TokenAccount: Hashable {
    /// An account's uuid, or the key of a Claude whose account is not known.
    case account(String)
    /// A Claude set up to use another provider's models.
    case otherProvider
    case unknown
}

struct TokenAttribution {
    /// Where shared usage answered each conversation last, already turned
    /// into accounts.
    var holders: [String: String] = [:]
    /// The account whose sidebar files each session's record.
    var records: [String: String] = [:]
    /// The account the command line is signed in to.
    var login: String?

    func account(of session: String, entrypoint: String?) -> TokenAccount {
        if entrypoint == "claude-desktop-3p" { return .otherProvider }
        if let held = holders[session] { return .account(held) }
        if let filed = records[session] { return .account(filed) }
        // Anything but a Claude runs the command line, which pays with its own login.
        if let entrypoint, !entrypoint.hasPrefix("claude-desktop"), let login { return .account(login) }
        return .unknown
    }

    static func name(account: String, organization: String, among allowances: Set<String>) -> String {
        let account = account.lowercased()
        let scoped = account + "/" + organization.lowercased()
        return allowances.contains(scoped) ? scoped : account
    }

    /// Every record, by the sessions it speaks for, under the account folder
    /// it sits in. A profile writes records only under its own account, and
    /// the sweep files the rest where the command line's account lives.
    static func readRecords(among allowances: Set<String> = []) -> [String: String] {
        var found: [String: String] = [:]
        let fm = FileManager.default
        func list(_ url: URL) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
                .filter { !$0.hasPrefix(".") && !$0.hasSuffix(Graft.stashSuffix) }
        }
        for profile in Graft.sessionStoreProfiles() {
            let store = profile.appending(path: "claude-code-sessions")
            for account in list(store) where !Graft.nonAccountStoreItems.contains(account) {
                for org in list(store.appending(path: account)) {
                    let orgDir = store.appending(path: account).appending(path: org)
                    let owner = name(account: account, organization: org, among: allowances)
                    for name in list(orgDir) where name.hasPrefix("local_") && name.hasSuffix(".json") {
                        let sessions = Graft.sessions(ofRecordAt: orgDir.appending(path: name))
                        for session in [sessions.cliSessionId].compactMap({ $0 }) + sessions.prior
                        where found[session] == nil {
                            found[session] = owner
                        }
                    }
                }
            }
        }
        return found
    }
}

// MARK: - Adding it up

struct TokenTotals: Equatable {
    var counts = TokenCounts()
    /// What the answers with a known price would have cost.
    var cost = 0.0
    /// Tokens from models with no price here, left out of `cost`.
    var unpriced = 0
    var answers = 0

    mutating func add(_ entry: TokenEntry) {
        counts += entry.counts
        answers += 1
        if let price = TokenPricing.cost(of: entry) { cost += price } else { unpriced += entry.counts.total }
    }

    /// How much of what the model read came from the cache.
    var cacheShare: Double? {
        counts.prompt > 0 ? Double(counts.cacheRead) / Double(counts.prompt) : nil
    }
}

struct TokenReport: Equatable {
    struct Account: Equatable {
        var account: TokenAccount
        var totals: TokenTotals
    }

    struct Model: Equatable {
        var model: String
        var totals: TokenTotals
    }

    struct Day: Equatable {
        var day: Date
        var account: TokenAccount
        var totals: TokenTotals
    }

    var total = TokenTotals()
    var accounts: [Account] = []
    var models: [Model] = []
    var days: [Day] = []
    var sessions = 0

    static func make(_ answers: [TokenAnswer], since: Date?, attribution: TokenAttribution,
                     calendar: Calendar = .current) -> TokenReport {
        var report = TokenReport()
        var accounts: [TokenAccount: TokenTotals] = [:]
        var models: [String: TokenTotals] = [:]
        var days: [Date: [TokenAccount: TokenTotals]] = [:]
        var sessions: Set<String> = []
        for answer in answers {
            if let since, answer.entry.at < since { continue }
            let account = attribution.account(of: answer.session, entrypoint: answer.entrypoint)
            let model = TokenPricing.displayName(answer.entry.model)
            report.total.add(answer.entry)
            accounts[account, default: TokenTotals()].add(answer.entry)
            models[model, default: TokenTotals()].add(answer.entry)
            days[calendar.startOfDay(for: answer.entry.at), default: [:]][account, default: TokenTotals()].add(answer.entry)
            sessions.insert(answer.session)
        }
        func order(_ a: TokenTotals, _ b: TokenTotals) -> Bool {
            a.cost != b.cost ? a.cost > b.cost : a.counts.total > b.counts.total
        }
        report.accounts = accounts.map { Account(account: $0.key, totals: $0.value) }
            .sorted { order($0.totals, $1.totals) }
        report.models = models.map { Model(model: $0.key, totals: $0.value) }
            .sorted { order($0.totals, $1.totals) }
        let rank = Dictionary(uniqueKeysWithValues: report.accounts.enumerated().map { ($1.account, $0) })
        report.days = days.keys.sorted().flatMap { day in
            days[day]!.map { Day(day: day, account: $0.key, totals: $0.value) }
                .sorted { rank[$0.account, default: .max] < rank[$1.account, default: .max] }
        }
        report.sessions = sessions.count
        return report
    }
}
