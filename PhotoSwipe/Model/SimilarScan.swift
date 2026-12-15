import Foundation
import Observation
import Photos

/// Стан вкладки «Схожі кадри»: налаштування пошуку, нерозібрані групи і що в кожній залишити.
/// Сам пошук і запис рішень робить ReviewModel.
@MainActor
@Observable
final class SimilarScan {
    struct Group: Identifiable {
        /// localIdentifier першого кадру.
        let id: String
        var items: [ReviewModel.SeriesItem]
        var keep: Set<String>
        /// Кадр, який автовибір вважає найкращим (зірочка).
        var bestId: String?
        /// Відстані Vision між кадрами групи (пара в будь-якому порядку).
        var distances: [CrossMatch.Pair: Float] = [:]
        /// Комбіновані оцінки кадрів за чинними вагами.
        var scores: [String: AutoMark.Score] = [:]
        /// Вибір змінено вручну.
        var isEdited = false
        /// Автовибір достатньо певний для пакетного підтвердження.
        var isConfident = false

        var date: Date? { items.first?.asset.creationDate }
        var deleteItems: [ReviewModel.SeriesItem] { items.filter { !keep.contains($0.id) } }
        var deleteBytes: Int64 { deleteItems.reduce(0) { $0 + $1.bytes } }

        func distance(_ a: String, _ b: String) -> Float? {
            distances[CrossMatch.Pair(library: a, folder: b)] ?? distances[CrossMatch.Pair(library: b, folder: a)]
        }
    }

    /// Прибрана зі списку група і місце, де вона була.
    struct Removed {
        let index: Int
        let group: Group
    }

    /// Підтверджені групи: щоб ⌘Z повернув їх у список і відкотив лічильники.
    struct Confirmation: Identifiable {
        let id = UUID()
        let generation: Int
        let removed: [Removed]
        let queued: Int
        let bytes: Int64
    }

    enum Phase: Equatable {
        case idle
        case scanning(String, Double?)
        case done
    }

    private static let settingsKey = "similarSettings"

    var settings: SimilarGrouping.Settings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: Self.settingsKey)
            }
        }
    }

    var phase: Phase = .idle
    var groups: [Group] = []
    var selection: Group.ID?
    /// Скільки фото переглянуто під час останнього пошуку.
    var scannedCount = 0
    /// Скільки груп знайшов останній пошук.
    var foundCount = 0
    /// Підтверджені кроки цього пошуку (найновіший останній): з них можна повернути будь-який із останніх.
    private(set) var history: [Confirmation] = []
    /// Скільки останніх кроків показує «Кроки назад».
    static let visibleSteps = 3
    private static let historyLimit = 20
    /// Розібрано за цей запуск застосунку.
    private(set) var confirmedGroups = 0
    private(set) var confirmedQueued = 0
    private(set) var confirmedBytes: Int64 = 0
    /// Для якого фільтра знайдено групи.
    @ObservationIgnored var scannedFilter: FilterState?
    /// Номер пошуку: ⌘Z не повертає групи в список іншого пошуку.
    @ObservationIgnored var generation = 0
    @ObservationIgnored var task: Task<Void, Never>?

    init() {
        settings = UserDefaults.standard.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(SimilarGrouping.Settings.self, from: $0) } ?? .init()
    }

    var isScanning: Bool {
        if case .scanning = phase { true } else { false }
    }

    /// Останні кроки, найновіший першим.
    var recentSteps: [Confirmation] { Array(history.suffix(Self.visibleSteps).reversed()) }

    var selectedIndex: Int? {
        selection.flatMap { id in groups.firstIndex { $0.id == id } }
    }

    var itemCount: Int { groups.reduce(0) { $0 + $1.items.count } }
    var deleteCount: Int { groups.reduce(0) { $0 + $1.deleteItems.count } }
    var deleteBytes: Int64 { groups.reduce(0) { $0 + $1.deleteBytes } }

    var selectedGroup: Group? { selectedIndex.map { groups[$0] } }
    /// Групи над вибраною в списку.
    var groupsAboveSelection: [Group] { selectedIndex.map { Array(groups[..<$0]) } ?? [] }
    var confidentGroups: [Group] { groups.filter(\.isConfident) }

    func toggle(_ id: String, in groupId: Group.ID) {
        edit(groupId) { group in
            if group.keep.contains(id) { group.keep.remove(id) } else { group.keep.insert(id) }
        }
    }

    func autoMark(groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        autoMark(at: g)
    }

    func autoMarkAll() {
        // Одним присвоєнням, щоб тисячі груп не перемальовували список по одній.
        groups = groups.map(autoMarked)
    }

    func keepAll(groupId: Group.ID) {
        edit(groupId) { $0.keep = Set($0.items.map(\.id)) }
    }

    func setKeep(_ keep: Set<String>, groupId: Group.ID) {
        edit(groupId) { $0.keep = keep }
    }

    /// Прибирає групу зі списку без рішення («пропустити») і виділяє наступну.
    func dismiss(groupId: Group.ID) {
        remove([groupId])
    }

    /// Прибирає групи. Виділення лишається на вибраній, а якщо її прибрано — на наступній.
    @discardableResult
    func remove(_ ids: Set<Group.ID>) -> [Removed] {
        let old = selectedIndex ?? 0
        var removed: [Removed] = []
        var rest: [Group] = []
        for (index, group) in groups.enumerated() {
            if ids.contains(group.id) { removed.append(Removed(index: index, group: group)) } else { rest.append(group) }
        }
        groups = rest
        if selectedIndex == nil {
            let next = old - removed.count { $0.index < old }
            selection = rest.isEmpty ? nil : rest[min(max(next, 0), rest.count - 1)].id
        }
        return removed
    }

    func record(_ confirmation: Confirmation) {
        confirmedGroups += confirmation.removed.count
        confirmedQueued += confirmation.queued
        confirmedBytes += confirmation.bytes
        history.append(confirmation)
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
    }

    /// Новий пошук: кроки старого вже не можна повернути в список.
    func resetHistory() { history = [] }

    /// ⌘Z: лічильники назад, а групи — на свої місця (якщо пошук той самий).
    func restore(_ confirmation: Confirmation) {
        confirmedGroups -= confirmation.removed.count
        confirmedQueued -= confirmation.queued
        confirmedBytes -= confirmation.bytes
        history.removeAll { $0.id == confirmation.id }
        guard confirmation.generation == generation, phase == .done else { return }
        var result = groups
        for removed in confirmation.removed {
            result.insert(removed.group, at: min(removed.index, result.count))
        }
        groups = result
        selection = confirmation.removed.first?.group.id ?? selection
    }

    /// Прибирає кадри, яких уже немає в бібліотеці, і групи, де лишилось менше двох.
    func prune(gone: Set<String>) {
        remove(Set(groups.filter { $0.items.count { !gone.contains($0.id) } < 2 }.map(\.id)))
        groups = groups.map { group in
            guard group.items.contains(where: { gone.contains($0.id) }) else { return group }
            var group = group
            group.items.removeAll { gone.contains($0.id) }
            group.keep.subtract(gone)
            return group.isEdited ? group : autoMarked(group)
        }
    }

    func selectNext(_ step: Int) {
        guard !groups.isEmpty else { return }
        let current = selectedIndex ?? (step > 0 ? -1 : groups.count)
        let next = min(max(current + step, 0), groups.count - 1)
        selection = groups[next].id
    }

    private func edit(_ groupId: Group.ID, _ change: (inout Group) -> Void) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        var group = groups[g]
        change(&group)
        group.isEdited = true
        group.isConfident = false
        groups[g] = group
    }

    private func autoMark(at g: Int) {
        groups[g] = autoMarked(groups[g])
    }

    private func autoMarked(_ group: Group) -> Group {
        var group = group
        let candidates = group.items.map(\.candidate)
        group.scores = AutoMark.scores(candidates, weights: settings.weights)
        group.bestId = AutoMark.best(candidates, rule: settings.rule, weights: settings.weights)?.id
        group.keep = AutoMark.keep(candidates, rule: settings.rule, keepFavorites: settings.keepFavorites,
                                   weights: settings.weights)
        group.isEdited = false
        group.isConfident = group.items.allSatisfy { $0.quality != nil }
            && SimilarReview.isConfident(best: group.bestId, rejected: group.deleteItems.map(\.id),
                                         scores: group.scores, distance: group.distance)
        return group
    }
}
