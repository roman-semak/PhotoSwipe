import Foundation

/// Зберігає рішення на диску в Application Support (у контейнері sandbox).
///
/// Формат — журнал JSON Lines: кожне рішення чи його скасування дописується одним рядком,
/// тож запис після кожної клавіші коштує O(1). Під час запуску журнал відтворюється
/// і стискається до одного рядка на елемент.
@MainActor
final class DecisionStore {
    /// Рядок журналу: `decision == nil` означає, що рішення скасовано.
    private struct Entry: Codable {
        var id: String
        var decision: Decision?
    }

    let fileURL: URL
    private(set) var decisions: [String: Decision] = [:]
    private var handle: FileHandle?
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    /// Помилка відкриття або читання; застосунок працює далі, але показує її.
    private(set) var loadError: String?

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultURL()
        load()
    }

    nonisolated static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "PhotoSwipe", directoryHint: .isDirectory)
            .appending(path: "decisions.jsonl")
    }

    func decision(for id: String) -> Decision? { decisions[id] }

    func set(_ decision: Decision) throws {
        decisions[decision.assetId] = decision
        try append(Entry(id: decision.assetId, decision: decision))
    }

    func clear(_ id: String) throws {
        decisions[id] = nil
        try append(Entry(id: id, decision: nil))
    }

    /// Прибирає рішення для багатьох елементів одним записом (після видалення черги).
    func clear(_ ids: [String]) throws {
        try write(ids.map { ($0, nil) })
    }

    /// Пакетна зміна одним записом: `decision == nil` прибирає рішення.
    func write(_ changes: [(id: String, decision: Decision?)]) throws {
        guard !changes.isEmpty else { return }
        for change in changes { decisions[change.id] = change.decision }
        try append(changes.map { Entry(id: $0.id, decision: $0.decision) })
    }

    // MARK: - Диск

    private func append(_ entry: Entry) throws {
        try append([entry])
    }

    private func append(_ entries: [Entry]) throws {
        guard let handle else { throw CocoaError(.fileWriteUnknown) }
        var data = Data()
        for entry in entries {
            data.append(try encoder.encode(entry))
            data.append(0x0A)
        }
        try handle.write(contentsOf: data)
    }

    private func load() {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            if let data = try? Data(contentsOf: fileURL) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                for line in data.split(separator: 0x0A) {
                    // Обірваний останній рядок (аварійне закриття) просто пропускається.
                    guard let entry = try? decoder.decode(Entry.self, from: line) else { continue }
                    decisions[entry.id] = entry.decision
                }
            }

            try compact()
            handle = try FileHandle(forWritingTo: fileURL)
            try handle?.seekToEnd()
        } catch {
            loadError = "Не вдалося відкрити файл прогресу: \(error.localizedDescription)"
        }
    }

    /// Переписує журнал: по одному рядку на кожне чинне рішення. Атомарна заміна файлу.
    private func compact() throws {
        var data = Data()
        for decision in decisions.values.sorted(by: { $0.decidedAt < $1.decidedAt }) {
            data.append(try encoder.encode(Entry(id: decision.assetId, decision: decision)))
            data.append(0x0A)
        }
        try data.write(to: fileURL, options: .atomic)
    }
}
