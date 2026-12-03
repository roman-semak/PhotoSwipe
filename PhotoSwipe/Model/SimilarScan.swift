import Foundation
import Observation
import Photos

/// Стан вікна «Схожі кадри»: налаштування пошуку, знайдені групи і що в кожній залишити.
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

        var date: Date? { items.first?.asset.creationDate }
        var deleteItems: [ReviewModel.SeriesItem] { items.filter { !keep.contains($0.id) } }
        var deleteBytes: Int64 { deleteItems.reduce(0) { $0 + $1.bytes } }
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

    var isPresented = false
    var phase: Phase = .idle
    var groups: [Group] = []
    var selection: Group.ID?
    /// Скільки фото переглянуто під час останнього пошуку.
    var scannedCount = 0
    /// Для якого фільтра й версії бібліотеки знайдено групи.
    @ObservationIgnored var scannedKey = ""
    @ObservationIgnored var task: Task<Void, Never>?

    init() {
        settings = UserDefaults.standard.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(SimilarGrouping.Settings.self, from: $0) } ?? .init()
    }

    var isScanning: Bool {
        if case .scanning = phase { true } else { false }
    }

    var selectedIndex: Int? {
        selection.flatMap { id in groups.firstIndex { $0.id == id } }
    }

    var itemCount: Int { groups.reduce(0) { $0 + $1.items.count } }
    var deleteCount: Int { groups.reduce(0) { $0 + $1.deleteItems.count } }
    var deleteBytes: Int64 { groups.reduce(0) { $0 + $1.deleteBytes } }

    func toggle(_ id: String, in groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        if groups[g].keep.contains(id) { groups[g].keep.remove(id) } else { groups[g].keep.insert(id) }
    }

    func autoMark(groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        autoMark(at: g)
    }

    func autoMarkAll() {
        for g in groups.indices { autoMark(at: g) }
    }

    func keepAll(groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        groups[g].keep = Set(groups[g].items.map(\.id))
    }

    func setKeep(_ keep: Set<String>, groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        groups[g].keep = keep
    }

    /// Прибирає групу зі списку без рішення («пропустити») і виділяє наступну.
    func dismiss(groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        groups.remove(at: g)
        selection = groups.indices.contains(g) ? groups[g].id : groups.last?.id
    }

    func selectNext(_ step: Int) {
        guard !groups.isEmpty else { return }
        let current = selectedIndex ?? (step > 0 ? -1 : groups.count)
        let next = min(max(current + step, 0), groups.count - 1)
        selection = groups[next].id
    }

    private func autoMark(at g: Int) {
        let candidates = groups[g].items.map(\.candidate)
        groups[g].bestId = AutoMark.best(candidates, rule: settings.rule)?.id
        groups[g].keep = AutoMark.keep(candidates, rule: settings.rule, keepFavorites: settings.keepFavorites)
    }
}
