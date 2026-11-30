import Foundation

/// What was dictated, for somebody who asked for it to be kept: the words and
/// when, on this Mac, and never the sound. notes/dictation.md says what it
/// leaves out.
final class DictationHistory: ObservableObject {
    struct Entry: Codable, Equatable, Identifiable {
        var id = UUID()
        var at: Date
        var words: String
    }

    /// How many may be kept; none is the setting nobody has touched.
    static let sizes = [10, 50, 200, 1000]

    /// Newest first.
    @Published private(set) var entries: [Entry]
    private let file: URL
    /// The recording under way, in a file of its own so that writing it as it
    /// is heard never rewrites the whole history.
    private let unfinished: URL
    private var unfinishedID: UUID?

    static var file: URL { Graft.applicationSupport.appending(path: "ClaudeGraft/dictation-history.json") }

    init(file: URL = DictationHistory.file) {
        self.file = file
        unfinished = file.deletingLastPathComponent()
            .appending(path: file.deletingPathExtension().lastPathComponent + "-unfinished.json")
        entries = DictationHistory.read([Entry].self, from: file) ?? []
        // What a crash or a forced quit cut off.
        if let cut = DictationHistory.read(Entry.self, from: unfinished) {
            if !entries.contains(where: { $0.id == cut.id }) { entries.insert(cut, at: 0) }
            save()
            try? FileManager.default.removeItem(at: unfinished)
        }
    }

    /// A recording kept again, corrected, replaces its words where it stands
    /// and keeps the time it was first kept at.
    func add(_ words: String, keeping limit: Int, at: Date = Date(), id: UUID = UUID()) {
        guard limit > 0, !words.isEmpty else { return }
        if let place = entries.firstIndex(where: { $0.id == id }) {
            entries[place].words = words
        } else {
            entries.insert(Entry(id: id, at: at, words: words), at: 0)
        }
        keep(limit)
    }

    /// What a recording has heard so far, until it ends.
    func keepUnfinished(_ words: String, for id: UUID, keeping limit: Int, at: Date = Date()) {
        guard limit > 0, !words.isEmpty else { return }
        unfinishedID = id
        write(Entry(id: id, at: at, words: words), to: unfinished)
    }

    /// The recording is over: its words join the history, or with nil
    /// nothing of it is kept.
    func finish(_ id: UUID, words: String?, keeping limit: Int, at: Date = Date()) {
        if let words { add(words, keeping: limit, at: at, id: id) }
        guard unfinishedID == id else { return }
        unfinishedID = nil
        try? FileManager.default.removeItem(at: unfinished)
    }

    /// Also how it is switched off: keeping none leaves no file behind.
    func keep(_ limit: Int) {
        let limit = max(0, limit)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        if limit == 0 {
            unfinishedID = nil
            try? FileManager.default.removeItem(at: unfinished)
        }
        save()
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    private func save() {
        guard !entries.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        write(entries, to: file)
    }

    private func write<Value: Encodable>(_ value: Value, to place: URL) {
        let manager = FileManager.default
        try? manager.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: place, options: .atomic)
        // Somebody's own words: nobody else on this Mac reads them.
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: place.path)
    }

    private static func read<Value: Decodable>(_ type: Value.Type, from place: URL) -> Value? {
        (try? Data(contentsOf: place)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
