import Foundation
import Observation
import Photos

/// Стан вікна «Порівняти з папкою»: вибрана папка, налаштування, знайдені групи копій
/// і що в кожній лишити. Сам пошук і застосування рішень робить ReviewModel.
@MainActor
@Observable
final class FolderCompare {
    /// Копія в групі: фото з бібліотеки або файл із папки.
    struct Item: Identifiable {
        enum Source {
            case library(ReviewModel.SeriesItem)
            case folder(FolderItem)
        }

        let source: Source
        var quality: QualityMetrics?

        var id: String {
            switch source {
            case let .library(item): item.id
            case let .folder(file): file.key
            }
        }

        var isLibrary: Bool { if case .library = source { true } else { false } }

        var pixels: Int {
            switch source {
            case let .library(item): item.pixels
            case let .folder(file): file.pixels
            }
        }

        var bytes: Int64 {
            switch source {
            case let .library(item): item.bytes
            case let .folder(file): file.bytes
            }
        }

        var dimensions: String {
            switch source {
            case let .library(item): "\(item.asset.pixelWidth)×\(item.asset.pixelHeight)"
            case let .folder(file): "\(file.pixelWidth)×\(file.pixelHeight)"
            }
        }

        var date: Date? {
            switch source {
            case let .library(item): item.asset.creationDate
            case let .folder(file): file.date
            }
        }

        /// Підпис копії: ім'я файлу в Photos або шлях відносно вибраної папки.
        func location(root: URL?) -> String {
            switch source {
            case let .library(photo):
                photo.asset.value(forKey: "filename") as? String ?? "Бібліотека Photos"
            case let .folder(file):
                root.map { file.relativePath(to: $0) } ?? file.url.path
            }
        }

        var candidate: AutoMark.Candidate {
            switch source {
            case let .library(item):
                var c = item.candidate
                c.quality = quality
                return c
            case let .folder(file):
                var c = file.candidate
                c.quality = quality
                return c
            }
        }
    }

    struct Group: Identifiable {
        /// localIdentifier фото з бібліотеки.
        var id: String { library.id }
        var library: Item
        var folder: [Item]
        var keep: Set<String> = []
        var bestId: String?

        var items: [Item] { [library] + folder }
        var deleteItems: [Item] { items.filter { !keep.contains($0.id) } }
    }

    struct Settings: Codable, Equatable, Sendable {
        /// Для копій між джерелами за замовчуванням суворий поріг: серія схожих кадрів — не копія.
        var level: SimilarGrouping.Level = .strict
        var rule: AutoMark.Rule = .quality
        var priority: CrossMatch.SidePriority = .none
        var keepFavorites = true

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Settings()
            level = try c.decodeIfPresent(SimilarGrouping.Level.self, forKey: .level) ?? defaults.level
            rule = try c.decodeIfPresent(AutoMark.Rule.self, forKey: .rule) ?? defaults.rule
            priority = try c.decodeIfPresent(CrossMatch.SidePriority.self, forKey: .priority) ?? defaults.priority
            keepFavorites = try c.decodeIfPresent(Bool.self, forKey: .keepFavorites) ?? defaults.keepFavorites
        }
    }

    enum Phase: Equatable {
        case idle
        case scanning(String, Double?)
        case done
    }

    /// Що знайшов останній пошук (для підсумку у вікні).
    struct Summary: Equatable {
        var files = 0
        var undated = 0
        var unreadable = 0
        var libraryPhotos = 0
    }

    private static let settingsKey = "folderCompareSettings"

    var settings: Settings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: Self.settingsKey)
            }
        }
    }

    var isPresented = false
    private(set) var folder: URL?
    /// Чому папка недоступна (диск відключено тощо).
    var folderProblem: String?
    var phase: Phase = .idle
    var groups: [Group] = [] {
        didSet {
            // Ручні правки лишаються лише для груп, які досі є. Нові групи (з ReviewModel або порожній список
            // перед пошуком) стирають їх, бо id — це localIdentifier фото, і він може повторитися.
            let ids = Set(groups.map(\.id))
            if ids.isSubset(of: Set(oldValue.map(\.id))) { edited.formIntersection(ids) } else { edited = [] }
        }
    }
    /// Групи, де користувач вручну змінив рішення: автовибір при зміні налаштувань їх не чіпає.
    @ObservationIgnored private(set) var edited: Set<Group.ID> = []
    var selection: Group.ID?
    var summary = Summary()
    var isApplyConfirmPresented = false
    /// Сухий прогін не зберігається: після запуску завжди увімкнено, як у черзі.
    var dryRun = true
    /// Рішення застосовуються (файли переміщуються в Кошик): новий пошук і повторне «Застосувати» заборонені.
    var isApplying = false
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored private var accessing: URL?

    init() {
        settings = UserDefaults.standard.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? .init()
    }

    /// Відкриває доступ sandbox до нової папки і закриває до попередньої.
    func setFolder(_ url: URL?) {
        if let accessing { accessing.stopAccessingSecurityScopedResource() }
        accessing = nil
        folder = url
        folderProblem = nil
        groups = []
        selection = nil
        phase = .idle
        if let url {
            if url.startAccessingSecurityScopedResource() {
                accessing = url
            } else if !FileManager.default.isReadableFile(atPath: url.path) {
                folderProblem = "Немає доступу до папки «\(url.lastPathComponent)». Виберіть її знову."
            }
        }
    }

    var isScanning: Bool {
        if case .scanning = phase { true } else { false }
    }

    /// Групи, де всі копії позначено на видалення. Застосування їх не блокує, але попереджає.
    var emptyGroups: [Group] { groups.filter { $0.keep.isEmpty } }

    var selectedIndex: Int? {
        selection.flatMap { id in groups.firstIndex { $0.id == id } }
    }

    var libraryDeletes: [Item] { groups.flatMap { $0.deleteItems.filter(\.isLibrary) } }
    var folderDeletes: [Item] { groups.flatMap { $0.deleteItems.filter { !$0.isLibrary } } }
    var folderDeleteBytes: Int64 { folderDeletes.reduce(0) { $0 + $1.bytes } }
    var libraryDeleteBytes: Int64 { libraryDeletes.reduce(0) { $0 + $1.bytes } }

    func toggle(_ id: String, in groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        if groups[g].keep.contains(id) { groups[g].keep.remove(id) } else { groups[g].keep.insert(id) }
        edited.insert(groupId)
    }

    func autoMark(groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        autoMark(at: g)
        edited.remove(groupId)
    }

    /// Автовибір у всіх групах, включно з вручну зміненими.
    func autoMarkAll() {
        for g in groups.indices { autoMark(at: g) }
        edited.removeAll()
    }

    /// Автовибір для груп без ручних правок: після зміни налаштувань не губимо вибір користувача.
    func autoMarkUnedited() {
        for g in groups.indices where !edited.contains(groups[g].id) { autoMark(at: g) }
    }

    func keepAll(groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        groups[g].keep = Set(groups[g].items.map(\.id))
        edited.insert(groupId)
    }

    func setKeep(_ keep: Set<String>, groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        groups[g].keep = keep
        edited.insert(groupId)
    }

    /// Прибирає групу зі списку без рішення і виділяє наступну.
    func dismiss(groupId: Group.ID) {
        guard let g = groups.firstIndex(where: { $0.id == groupId }) else { return }
        groups.remove(at: g)
        selection = groups.indices.contains(g) ? groups[g].id : groups.last?.id
    }

    func selectNext(_ step: Int) {
        guard !groups.isEmpty else { return }
        let current = selectedIndex ?? (step > 0 ? -1 : groups.count)
        selection = groups[min(max(current + step, 0), groups.count - 1)].id
    }

    private func autoMark(at g: Int) {
        let result = CrossMatch.keep(
            library: [groups[g].library.candidate], folder: groups[g].folder.map(\.candidate),
            rule: settings.rule, keepFavorites: settings.keepFavorites, priority: settings.priority
        )
        groups[g].bestId = result.best
        groups[g].keep = result.keep
    }
}
