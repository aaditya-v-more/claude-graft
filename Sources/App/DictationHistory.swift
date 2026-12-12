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
    private var generation = UUID()

    // A correction can arrive after the person removed the entry or cleared the list.
    final class Recording {
        let id = UUID()
        fileprivate let generation: UUID
        fileprivate var listed = false

        fileprivate init(generation: UUID) { self.generation = generation }
    }

    func begin() -> Recording { Recording(generation: generation) }

    static var file: URL { Graft.applicationSupport.appending(path: "ClaudeGraft/dictation-history.json") }

    init(file: URL = DictationHistory.file) {
        self.file = file
        unfinished = file.deletingLastPathComponent()
            .appending(path: file.deletingPathExtension().lastPathComponent + "-unfinished.json")
        entries = DictationHistory.read([Entry].self, from: file) ?? []
        // What a crash or a forced quit cut off.
        if let cut = DictationHistory.read(Entry.self, from: unfinished) {
            if !entries.contains(where: { $0.id == cut.id }) { entries.insert(cut, at: 0) }
            unfinishedID = cut.id
            if save() { discardDraft(cut.id) }
        }
    }

    /// A recording kept again, corrected, replaces its words where it stands
    /// and keeps the time it was first kept at.
    @discardableResult
    func add(_ words: String, keeping limit: Int, at: Date = Date(), id: UUID = UUID()) -> Bool {
        guard limit > 0, !words.isEmpty else { return false }
        if let place = entries.firstIndex(where: { $0.id == id }) {
            entries[place].words = words
        } else {
            entries.insert(Entry(id: id, at: at, words: words), at: 0)
        }
        return keep(limit)
    }

    /// What a recording has heard so far, until it ends.
    func keepUnfinished(_ words: String, for recording: Recording, keeping limit: Int, at: Date = Date()) {
        guard recording.generation == generation, limit > 0, !words.isEmpty else { return }
        if write(Entry(id: recording.id, at: at, words: words), to: unfinished) {
            unfinishedID = recording.id
        }
    }

    /// The recording is over: its words join the history, or with nil
    /// nothing of it is kept.
    func finish(_ recording: Recording, words: String?, keeping limit: Int, at: Date = Date()) {
        guard recording.generation == generation else { return }
        let id = recording.id
        if let words, !words.isEmpty, limit > 0 {
            guard !recording.listed || entries.contains(where: { $0.id == id }) else { return }
            recording.listed = true
            guard add(words, keeping: limit, at: at, id: id) else { return }
        }
        discardDraft(id)
    }

    private func discardDraft(_ id: UUID) {
        guard unfinishedID == id else { return }
        unfinishedID = nil
        try? FileManager.default.removeItem(at: unfinished)
    }

    /// Also how it is switched off: keeping none leaves no file behind.
    @discardableResult
    func keep(_ limit: Int) -> Bool {
        let limit = max(0, limit)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        if limit == 0 {
            generation = UUID()
            unfinishedID = nil
            try? FileManager.default.removeItem(at: unfinished)
        }
        return save()
    }

    func remove(_ id: UUID) {
        discardDraft(id)
        entries.removeAll { $0.id == id }
        save()
    }

    @discardableResult
    private func save() -> Bool {
        guard !entries.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return !FileManager.default.fileExists(atPath: file.path)
        }
        return write(entries, to: file)
    }

    private func write<Value: Encodable>(_ value: Value, to place: URL) -> Bool {
        let manager = FileManager.default
        let folder = place.deletingLastPathComponent()
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // The words must be private even before the rename.
        let staged = folder.appending(path: ".dictation-\(UUID().uuidString).tmp")
        defer { try? manager.removeItem(at: staged) }
        guard let data = try? JSONEncoder().encode(value),
              manager.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { return false }
        return rename(staged.path, place.path) == 0
    }

    private static func read<Value: Decodable>(_ type: Value.Type, from place: URL) -> Value? {
        (try? Data(contentsOf: place)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
