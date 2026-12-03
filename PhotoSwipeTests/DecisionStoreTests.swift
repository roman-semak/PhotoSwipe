import Foundation
import Testing

/// Журнал рішень: збереження між запусками, скасування, стискання, пошкоджені рядки, помилки диска.
@MainActor
@Suite("DecisionStore")
struct DecisionStoreTests {
    /// Окрема тимчасова папка на кожен тест.
    let directory: URL
    var fileURL: URL { directory.appending(path: "decisions.jsonl") }

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "PhotoSwipeTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func decision(_ id: String, _ kind: Decision.Kind, bytes: Int64? = nil,
                          at date: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> Decision {
        Decision(assetId: id, kind: kind, decidedAt: date, bytes: bytes)
    }

    private func lines() throws -> [Substring] {
        try String(contentsOf: fileURL, encoding: .utf8).split(separator: "\n")
    }

    private func appendRaw(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    @Test("новий файл: порожньо, без помилок, файл створено")
    func emptyStore() throws {
        let store = DecisionStore(fileURL: fileURL)
        #expect(store.decisions.isEmpty)
        #expect(store.loadError == nil)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test("створює відсутні папки")
    func createsDirectories() throws {
        let nested = directory.appending(path: "a/b/decisions.jsonl")
        let store = DecisionStore(fileURL: nested)
        #expect(store.loadError == nil)
        try store.set(decision("A", .keep))
        #expect(DecisionStore(fileURL: nested).decision(for: "A")?.kind == .keep)
    }

    @Test("рішення переживають перезапуск з усіма полями")
    func persistsAllFields() throws {
        let store = DecisionStore(fileURL: fileURL)
        let date = Date(timeIntervalSince1970: 1_712_345_678)
        try store.set(decision("A", .delete, bytes: 4_200_000, at: date))
        try store.set(decision("B", .favorite))
        try store.set(decision("C", .skip))

        let reloaded = DecisionStore(fileURL: fileURL)
        #expect(reloaded.decisions.count == 3)
        let a = try #require(reloaded.decision(for: "A"))
        #expect(a.kind == .delete)
        #expect(a.bytes == 4_200_000)
        #expect(a.decidedAt == date) // ISO 8601 до секунди; дата без дробової частини
        #expect(reloaded.decision(for: "B")?.kind == .favorite)
        #expect(reloaded.decision(for: "C")?.kind == .skip)
        #expect(reloaded.decision(for: "C")?.bytes == nil)
    }

    @Test("усі види рішень зберігаються", arguments: Decision.Kind.allCases)
    func everyKindRoundTrips(kind: Decision.Kind) throws {
        try DecisionStore(fileURL: fileURL).set(decision("X", kind))
        #expect(DecisionStore(fileURL: fileURL).decision(for: "X")?.kind == kind)
    }

    @Test("нове рішення для того самого фото замінює старе")
    func lastWriteWins() throws {
        let store = DecisionStore(fileURL: fileURL)
        try store.set(decision("A", .keep))
        try store.set(decision("A", .delete, bytes: 10))
        #expect(store.decision(for: "A")?.kind == .delete)
        #expect(DecisionStore(fileURL: fileURL).decision(for: "A")?.kind == .delete)
    }

    @Test("скасування (clear) прибирає рішення і після перезапуску")
    func clearRemoves() throws {
        let store = DecisionStore(fileURL: fileURL)
        try store.set(decision("A", .keep))
        try store.set(decision("B", .keep))
        try store.clear("A")
        #expect(store.decision(for: "A") == nil)

        let reloaded = DecisionStore(fileURL: fileURL)
        #expect(reloaded.decision(for: "A") == nil)
        #expect(reloaded.decision(for: "B")?.kind == .keep)
    }

    @Test("пакетний запис і пакетне скасування (серії, масові дії)")
    func bulkWriteAndClear() throws {
        let store = DecisionStore(fileURL: fileURL)
        let ids = (0..<5000).map { "id\($0)" }
        try store.write(ids.map { ($0, decision($0, .delete, bytes: 1)) })
        try store.clear(Array(ids.prefix(2500)))

        let reloaded = DecisionStore(fileURL: fileURL)
        #expect(reloaded.decisions.count == 2500)
        #expect(reloaded.decision(for: "id0") == nil)
        #expect(reloaded.decision(for: "id4999")?.kind == .delete)
    }

    @Test("write з nil відновлює попередній стан (як ⌘Z)")
    func writeNilRestores() throws {
        let store = DecisionStore(fileURL: fileURL)
        let previous = decision("A", .skip)
        try store.set(previous)
        try store.write([("A", decision("A", .delete)), ("B", decision("B", .delete))])
        try store.write([("A", previous), ("B", nil)])

        let reloaded = DecisionStore(fileURL: fileURL)
        #expect(reloaded.decision(for: "A") == previous)
        #expect(reloaded.decision(for: "B") == nil)
    }

    @Test("порожні пакети нічого не пишуть")
    func emptyBatchesAreNoOps() throws {
        let store = DecisionStore(fileURL: fileURL)
        try store.write([])
        try store.clear([])
        #expect(try lines().isEmpty)
    }

    @Test("під час запуску журнал стискається до рядка на рішення")
    func compactsOnLoad() throws {
        let store = DecisionStore(fileURL: fileURL)
        for i in 0..<10 { try store.set(decision("A", i.isMultiple(of: 2) ? .keep : .delete)) }
        try store.set(decision("B", .keep))
        try store.clear("B")
        try store.set(decision("C", .favorite))
        #expect(try lines().count == 13)

        _ = DecisionStore(fileURL: fileURL)
        #expect(try lines().count == 2) // A і C
    }

    @Test("обірваний останній рядок після аварії пропускається")
    func truncatedLastLineIsIgnored() throws {
        let store = DecisionStore(fileURL: fileURL)
        try store.set(decision("A", .keep))
        try appendRaw(#"{"id":"B","decision":{"assetId":"B","ki"#)

        let reloaded = DecisionStore(fileURL: fileURL)
        #expect(reloaded.loadError == nil)
        #expect(reloaded.decisions.count == 1)
        #expect(reloaded.decision(for: "A")?.kind == .keep)
        // Після стискання сміття зникло, і нові записи читаються нормально.
        try reloaded.set(decision("C", .delete))
        #expect(DecisionStore(fileURL: fileURL).decisions.count == 2)
    }

    @Test("сміття посеред журналу не ламає решту")
    func garbageLinesAreSkipped() throws {
        let store = DecisionStore(fileURL: fileURL)
        try store.set(decision("A", .keep))
        try appendRaw("не json\n{}\n")
        try DecisionStore(fileURL: fileURL).set(decision("B", .delete))

        let reloaded = DecisionStore(fileURL: fileURL)
        #expect(reloaded.decision(for: "A")?.kind == .keep)
        #expect(reloaded.decision(for: "B")?.kind == .delete)
    }

    @Test("недоступне місце: помилка в loadError, запис кидає помилку")
    func unwritableLocation() throws {
        // Шлях проходить через звичайний файл, тож папку створити неможливо.
        let blocker = directory.appending(path: "blocker")
        try Data("x".utf8).write(to: blocker)
        let store = DecisionStore(fileURL: blocker.appending(path: "decisions.jsonl"))

        #expect(store.loadError != nil)
        #expect(throws: (any Error).self) { try store.set(decision("A", .keep)) }
    }

    @Test("типовий шлях — PhotoSwipe/decisions.jsonl в Application Support")
    func defaultLocation() {
        let url = DecisionStore.defaultURL()
        #expect(url.lastPathComponent == "decisions.jsonl")
        #expect(url.deletingLastPathComponent().lastPathComponent == "PhotoSwipe")
        #expect(url.path.contains("Application Support"))
    }
}
