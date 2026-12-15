import AppKit
import AVFoundation
import CoreLocation
import Observation
import os
import Photos

/// Стан перегляду: поточний елемент, рішення, лічильники, undo, черга, фільтр, серії,
/// масові дії, відтворення відео й Live Photo і передзавантаження.
@MainActor
@Observable
final class ReviewModel {
    /// Скільки елементів тримати в кеші попереду й позаду поточного.
    static let preloadAhead = 10
    static let preloadBehind = 3
    static let undoLimit = 500
    /// Кадри, зняті з проміжком не більше за цей, вважаються однією серією.
    static let seriesGap: TimeInterval = 3
    static let seriesLimit = 40
    /// Схожі за вмістом кадри шукаються лише в межах цього проміжку.
    static let similarWindow: TimeInterval = 60
    private static let filterDefaultsKey = "filter"

    /// Одна дія користувача для ⌘Z: одне рішення, серія або масова дія.
    private struct UndoEntry {
        struct Change {
            let assetId: String
            /// Рішення, яке було до цього (nil — не було).
            let previous: Decision?
            /// Чи було фото в обраному до цієї дії (nil — «обране» не змінювалось).
            let wasFavorite: Bool?
        }

        /// Додавання фото в альбом чи прибирання з нього.
        struct AlbumChange {
            let albumId: String
            let assetId: String
            let added: Bool
        }

        let changes: [Change]
        /// Файли з папки, переміщені в Кошик цією ж дією: ⌘Z повертає їх на місце.
        var trashed: [FolderService.TrashedFile] = []
        /// Папка, з якої їх переміщено (bookmark): доступ sandbox до неї потрібен, щоб повернути файли.
        var trashScope: FolderService.Scope?
        var album: AlbumChange?
        /// Групи схожих, прибрані цією дією: ⌘Z повертає їх у список.
        var similar: SimilarScan.Confirmation?
        /// Елемент, який показати після скасування.
        let focusId: String
    }

    struct AssetInfo {
        var date: Date?
        var filename: String?
        var bytes: Int64
        var kind: String
        var dimensions: String
        var duration: String?
        var location: CLLocationCoordinate2D?
        var isFavorite: Bool
    }

    let library: LibraryService
    /// Зум великого фото (подвійний клік, щипок, Z).
    let zoom = ZoomState()
    @ObservationIgnored private let loader = ImageLoader()
    @ObservationIgnored private let changes = ChangeService()
    @ObservationIgnored private let store = DecisionStore()
    @ObservationIgnored private let quality = QualityService()
    @ObservationIgnored private let similarity = SimilarityService()
    @ObservationIgnored private var zoomRequestID: PHImageRequestID?
    @ObservationIgnored private var seriesTask: Task<Void, Never>?
    @ObservationIgnored private var qualityTask: Task<Void, Never>?
    @ObservationIgnored private var storyboardTask: Task<Void, Never>?
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    /// Момент, з якого почати відтворення (клік по кадру розкадровки).
    @ObservationIgnored private var pendingSeek: Double?
    private static let deletedCountKey = "deletedCount"
    private static let deletedBytesKey = "deletedBytes"
    @ObservationIgnored private var requestID: PHImageRequestID?
    @ObservationIgnored private var playbackRequestID: PHImageRequestID?
    @ObservationIgnored private var requestedAt: ContinuousClock.Instant?
    @ObservationIgnored private let log = Logger(subsystem: "local.photoswipe.PhotoSwipe", category: "perf")
    /// Відкладені до цього моменту повертаються в другому проході; відкладені знову — вже ні.
    @ObservationIgnored private let roundStart = Date.now
    /// Оцінені в цьому сеансі: лишаються доступними для гортання ← →, навіть коли переглянуті приховано.
    @ObservationIgnored private var sessionDecided: Set<String> = []

    // Знімок вибірки, з яким узгоджені order/ids. Міняється разом з ними в rebuild().
    @ObservationIgnored private var assets: PHFetchResult<PHAsset>?
    /// Позиція показу → індекс у вибірці (для «від найбільших» і фільтра за розміром порядок свій).
    @ObservationIgnored private var order: [Int] = []
    /// Позиція показу → localIdentifier.
    @ObservationIgnored private var ids: [String] = []
    @ObservationIgnored private var positionById: [String: Int] = [:]
    /// Позиція показу → розмір, якщо розміри вже рахувались для цього списку.
    @ObservationIgnored private var sizesByPosition: [Int64]?
    /// Елементи в черзі на видалення, які ще існують у бібліотеці (уся бібліотека, не лише фільтр).
    @ObservationIgnored private var queued: [String: Int64] = [:] {
        didSet { scheduleAlbumSync() }
    }
    /// Фільтр, з яким побудовано поточний список.
    @ObservationIgnored private var builtFilter: FilterState?

    private(set) var isPreparing = true
    private(set) var preparingText = "Готую бібліотеку…"
    private(set) var count = 0
    /// Позиція показу; nil — непереглянутих не лишилось.
    private(set) var index: Int?
    private(set) var currentAsset: PHAsset?
    private(set) var currentDecision: Decision?
    private(set) var image: NSImage?
    private(set) var isDegraded = false
    private(set) var cloudProgress: Double?
    private(set) var loadError: String?

    // Відтворення (пробіл)
    private(set) var player: AVPlayer?
    private(set) var livePhoto: PHLivePhoto?
    private(set) var isPlaying = false
    private(set) var isLoadingPlayback = false

    /// Швидкість відтворення відео ([ ]); лишається між відео.
    private(set) var playbackRate: Float = 1
    /// Коротка підказка: «1:23 / 4:56 · 2×» після перемотування, «Додано в «Дача»» після ↩.
    private(set) var hint: String?

    enum Tab: Hashable {
        case review, similar
    }

    /// Вкладка головного вікна.
    var tab = Tab.review {
        didSet {
            guard tab != oldValue else { return }
            tabChanged()
        }
    }

    /// Рішення поточного фото в мить переходу на «Схожі кадри».
    @ObservationIgnored private var decisionOnLeave: Decision.Kind?

    // Меню альбомів (↑)
    var isAlbumMenuPresented = false
    private(set) var albumMenu: AlbumMenu.Target?
    private static let recentAlbumsKey = "recentAlbumIds"
    @ObservationIgnored private var recentAlbums = UserDefaults.standard.stringArray(forKey: recentAlbumsKey) ?? []

    /// Розкадровка поточного відео.
    enum Storyboard {
        case none, loading, cloudOnly
        case frames([StoryboardFrame])
    }

    struct StoryboardFrame: Identifiable {
        let id: Int
        let time: Double
        let image: NSImage
    }

    private(set) var storyboard: Storyboard = .none

    // Зум: повна роздільність поточного фото, вантажиться лише після першого збільшення.
    private(set) var zoomImage: NSImage?
    private(set) var zoomProgress: Double?
    private(set) var isLoadingZoom = false

    /// Зсув фото за пальцями під час свайпу трекпадом.
    var swipeOffset: CGSize = .zero

    // Інформація (I)
    private(set) var showInfo = false
    private(set) var info: AssetInfo?

    /// Якість поточного фото (розмите, темне…), якщо вже пораховано.
    private(set) var currentQuality: QualityMetrics?
    /// Збільшується, коли зʼявились нові оцінки якості (для позначок у стрічці).
    private(set) var qualityVersion = 0

    // Вікна
    var isHelpPresented = false
    var isStatsPresented = false

    /// Темп перегляду в цьому сеансі.
    private(set) var stats = SessionStats()
    /// Скільки всього видалено цим застосунком (після реального видалення черги).
    private(set) var deletedCount = UserDefaults.standard.integer(forKey: deletedCountKey)
    private(set) var deletedBytes = Int64(UserDefaults.standard.integer(forKey: deletedBytesKey))

    /// keep / delete / favorite у межах фільтра.
    private(set) var reviewedCount = 0
    /// Відкладені (↓) у межах фільтра.
    private(set) var deferredCount = 0
    private(set) var queueCount = 0
    private(set) var queueBytes: Int64 = 0
    /// Остання помилка (збереження, «обране», відтворення), показується в рядку статусу.
    private(set) var message: String?

    private var undoStack: [UndoEntry] = []
    var canUndo: Bool { !undoStack.isEmpty }

    /// Фільтр і порядок з бічної панелі. Зберігається між запусками.
    var filter: FilterState {
        didSet {
            guard filter != oldValue else { return }
            if let data = try? JSONEncoder().encode(filter) {
                UserDefaults.standard.set(data, forKey: Self.filterDefaultsKey)
            }
            library.apply(filter)
        }
    }

    /// Приховувати вже переглянуті (типово увімкнено).
    var hideReviewed = true {
        didSet { hideReviewedChanged() }
    }

    init(library: LibraryService) {
        self.library = library
        let saved = UserDefaults.standard.data(forKey: Self.filterDefaultsKey)
            .flatMap { try? JSONDecoder().decode(FilterState.self, from: $0) }
        filter = saved ?? FilterState()
        library.apply(filter)
        message = store.loadError
    }

    var isLoading: Bool { currentAsset != nil && (image == nil || isDegraded) && loadError == nil }
    var availableYears: [Int] { library.years }

    // MARK: - Побудова списку

    /// Викликається, коли змінився склад вибірки: новий фільтр, видалення черги, зміни з iPhone.
    /// Якщо фільтр той самий, лишається на поточному фото (або на сусідньому, якщо його видалили).
    func rebuild() async {
        guard let fresh = library.assets else {
            apply(assets: nil, order: [], ids: [], sizes: nil)
            return
        }
        similarLibraryChanged()
        let filterChanged = builtFilter != filter
        let targetFilter = filter
        if filterChanged || assets == nil {
            isPreparing = true
            preparingText = "Готую бібліотеку…"
        }

        let freshIds = await Self.identifiers(of: fresh)
        guard !Task.isCancelled else { return }

        var freshOrder = Array(freshIds.indices)
        var allSizes: [Int64]?
        if targetFilter.needsSizes {
            let all = await library.fileSizes(for: fresh) { [weak self] progress in
                guard let self, self.isPreparing else { return }
                self.preparingText = "Рахую розміри… \(Int(progress * 100))%"
            }
            guard !Task.isCancelled, all.count == freshIds.count else { return }
            if let minBytes = targetFilter.minBytes {
                freshOrder = freshOrder.filter { all[$0] >= minBytes }
            }
            allSizes = all
        }

        var junk: [Double]?
        if targetFilter.needsQuality {
            if isPreparing { preparingText = "Аналізую якість…" }
            await quality.ensureAnalyzed(fresh) { [weak self] progress in
                guard let self, self.isPreparing else { return }
                self.preparingText = "Аналізую якість… \(Int(progress * 100))% (перший раз довго, далі з кешу)"
            }
            guard !Task.isCancelled else { return }
            let metrics = freshIds.map { quality.metrics(for: $0) }
            if targetFilter.quality == .suspicious {
                freshOrder = freshOrder.filter { metrics[$0]?.isSuspicious == true }
            }
            junk = metrics.map { $0?.junkScore ?? -1 }
            qualityVersion += 1
        }

        if targetFilter.decision != .all {
            freshOrder = freshOrder.filter { targetFilter.decision.matches(store.decision(for: freshIds[$0])?.kind) }
        }

        switch targetFilter.order {
        case .largestFirst:
            if let all = allSizes { freshOrder.sort { a, b in all[a] != all[b] ? all[a] > all[b] : a < b } }
        case .junkFirst:
            if let junk { freshOrder.sort { a, b in junk[a] != junk[b] ? junk[a] > junk[b] : a < b } }
        case .oldestFirst, .newestFirst:
            break
        }
        let sizes = allSizes.map { all in freshOrder.map { all[$0] } }

        let previousId = filterChanged ? nil : currentAsset?.localIdentifier
        let previousPosition = filterChanged ? nil : index

        apply(assets: fresh, order: freshOrder, ids: freshOrder.map { freshIds[$0] }, sizes: sizes)
        refreshQueue()
        builtFilter = targetFilter

        if let previousId, let position = positionById[previousId], isBrowsable(position) {
            index = position
        } else if let previousPosition {
            index = nextVisible(from: min(previousPosition, max(count - 1, 0)))
        } else {
            index = nextVisible(from: 0)
        }
        isPreparing = false
        if isQueuePresented { loadQueueItems() }
        show()
    }

    private func apply(assets: PHFetchResult<PHAsset>?, order: [Int], ids: [String], sizes: [Int64]?) {
        self.assets = assets
        self.order = order
        self.ids = ids
        sizesByPosition = sizes
        positionById = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        count = ids.count
        if assets == nil {
            index = nil
            show()
        }
    }

    /// Збирає localIdentifier усієї вибірки у фоні (17 тис. рядків — це кілька сотень КБ).
    private static func identifiers(of assets: PHFetchResult<PHAsset>) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            var result: [String] = []
            result.reserveCapacity(assets.count)
            for i in 0..<assets.count {
                result.append(assets.object(at: i).localIdentifier)
            }
            return result
        }.value
    }

    private func asset(at position: Int) -> PHAsset? {
        guard let assets, position >= 0, position < order.count, order[position] < assets.count else { return nil }
        return assets.object(at: order[position])
    }

    // MARK: - Рішення

    func decide(_ kind: Decision.Kind) {
        guard let index, let asset = currentAsset else { return }
        let id = ids[index]

        var wasFavorite: Bool?
        if kind == .favorite, !(library.isFavorite(id) ?? asset.isFavorite) {
            wasFavorite = false
            setFavorite(id, true)
        }

        let decision = Decision(
            assetId: id, kind: kind, decidedAt: .now,
            bytes: kind == .delete ? LibraryService.fileSize(of: asset) : nil
        )
        commit([(decision, wasFavorite)], focusId: id)
        stats.record()

        self.index = nextVisible(from: index + 1)
        show()
    }

    /// ↓: у чергу ↔ зняти з черги. Лишаємось на фото.
    func toggleQueue() {
        guard let index, let asset = currentAsset else { return }
        let id = ids[index]
        if store.decision(for: id)?.kind == .delete {
            commit([], cleared: [(id, nil)], focusId: id)
        } else {
            let decision = Decision(assetId: id, kind: .delete, decidedAt: .now, bytes: LibraryService.fileSize(of: asset))
            commit([(decision, nil)], focusId: id)
            stats.record()
        }
    }

    /// Записує рішення (і зняття рішень — `cleared`) одним пакетом і кладе все в стек undo як одну дію.
    private func commit(_ decisions: [(Decision, wasFavorite: Bool?)], cleared: [(id: String, wasFavorite: Bool?)] = [],
                        trashed: [FolderService.TrashedFile] = [], trashScope: FolderService.Scope? = nil,
                        album: UndoEntry.AlbumChange? = nil, similar: SimilarScan.Confirmation? = nil,
                        focusId: String) {
        guard !decisions.isEmpty || !cleared.isEmpty || !trashed.isEmpty || album != nil || similar != nil else { return }
        let changed: [(id: String, decision: Decision?, wasFavorite: Bool?)] =
            decisions.map { ($0.0.assetId, $0.0, $0.wasFavorite) } + cleared.map { ($0.id, nil, $0.wasFavorite) }
        var undoChanges: [UndoEntry.Change] = []
        undoChanges.reserveCapacity(changed.count)
        for change in changed {
            let previous = store.decision(for: change.id)
            undoChanges.append(.init(assetId: change.id, previous: previous, wasFavorite: change.wasFavorite))
            adjustCounters(removing: previous, adding: change.decision)
            sessionDecided.insert(change.id)
        }
        if !changed.isEmpty {
            save { try store.write(changed.map { ($0.id, $0.decision) }) }
            decisionsVersion += 1
        }
        if let id = currentAsset?.localIdentifier { currentDecision = store.decision(for: id) }

        undoStack.append(UndoEntry(changes: undoChanges, trashed: trashed, trashScope: trashScope,
                                   album: album, similar: similar, focusId: focusId))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
    }

    /// ⌘Z: повертає попередні рішення (або їх відсутність) і показує відповідний елемент.
    func undo() {
        guard let entry = undoStack.popLast() else { return }
        revert(entry)
    }

    /// Повертає один із останніх кроків «Схожих кадрів» (не обовʼязково найновіший), не чіпаючи решти.
    func undoSimilarStep(_ id: UUID) {
        guard let position = undoStack.lastIndex(where: { $0.similar?.id == id }) else { return }
        revert(undoStack.remove(at: position))
    }

    private func revert(_ entry: UndoEntry) {
        for change in entry.changes {
            adjustCounters(removing: store.decision(for: change.assetId), adding: change.previous)
            if let wasFavorite = change.wasFavorite {
                setFavorite(change.assetId, wasFavorite)
            }
        }
        if let album = entry.album { revert(album) }
        if let similar = entry.similar {
            similarScan.restore(similar)
            // Частину кадрів групи могли вже видалити з черги.
            pruneSimilar(checking: similar.removed.map(\.group))
        }
        if !entry.changes.isEmpty {
            save { try store.write(entry.changes.map { ($0.assetId, $0.previous) }) }
            decisionsVersion += 1
        }

        if !entry.trashed.isEmpty { restoreTrashed(entry) }

        // Фото могло випасти з фільтра або зникнути з бібліотеки — тоді рішення все одно відкочено.
        // Скасування групи у «Схожих кадрах» не зсуває місце в перегляді.
        if entry.similar == nil || tab == .review, let position = positionById[entry.focusId] {
            index = position
        } else if index == nil {
            index = nextVisible(from: 0)
        }
        if isQueuePresented { loadQueueItems() }
        show()
    }

    /// Повертає файли з Кошика у фоні. Рішення вже відкочено; файли, які повернути не вдалося,
    /// знову кладуться в стек undo (без рішень), щоб ⌘Z можна було повторити.
    private func restoreTrashed(_ entry: UndoEntry) {
        let files = entry.trashed
        let scope = entry.trashScope
        message = "Повертаю з Кошика \(files.count.formatted()) файлів…"
        Task { [weak self] in
            let outcome = await Self.restoreOffMain(files, scope: scope)
            guard let self else { return }
            if outcome.failed.isEmpty {
                message = "Повернуто з Кошика: \(outcome.restored.count.formatted()) файлів"
            } else {
                undoStack.append(UndoEntry(changes: [], trashed: outcome.failed, trashScope: scope, focusId: entry.focusId))
                if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
                var text = "Не вдалося повернути з Кошика \(outcome.failed.count.formatted()) із \(files.count.formatted()) файлів"
                if let reason = outcome.reason { text += " (\(reason))" }
                message = text + ". ⌘Z — спробувати ще раз, або у Finder: Кошик → правий клік → «Повернути»."
            }
            if !outcome.restored.isEmpty {
                folderCache = nil
                if folderCompare.isPresented, folderCompare.phase == .done { startFolderCompare() }
            }
        }
    }

    /// Файлові операції — поза головним потоком; замикання створюється тут, у nonisolated-контексті.
    private nonisolated static func restoreOffMain(_ files: [FolderService.TrashedFile],
                                                   scope: FolderService.Scope?) async -> FolderService.RestoreOutcome {
        await Task.detached(priority: .userInitiated) { FolderService.restore(files, scope: scope) }.value
    }

    private func save(_ write: () throws -> Void) {
        do {
            try write()
        } catch {
            message = "Не вдалося зберегти прогрес: \(error.localizedDescription)"
        }
    }

    private func setFavorite(_ id: String, _ value: Bool) {
        Task {
            do {
                try await changes.setFavorite(assetId: id, value)
                if currentAsset?.localIdentifier == id { refreshInfo() }
            } catch {
                message = "Не вдалося змінити «обране»: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Альбоми (↑, ↩)

    /// Альбоми для меню: останні використані спершу, без дзеркала черги «PhotoSwipe Trash».
    private func menuAlbums() -> [AlbumMenu.Album] {
        let trashId = UserDefaults.standard.string(forKey: Self.queueAlbumIdKey)
        let albums = library.editableAlbums().filter { $0.id != trashId && $0.title != AlbumSync.albumTitle }
        return AlbumMenu.ordered(albums, recent: recentAlbums)
    }

    func openAlbumMenu() {
        guard let index, currentAsset != nil else { return }
        let id = ids[index]
        albumMenu = AlbumMenu.Target(assetId: id, albums: menuAlbums(), memberOf: library.albumIds(containing: id),
                                     isFavorite: library.isFavorite(id) ?? false)
        isAlbumMenuPresented = true
    }

    /// Вибір альбому в меню: додати, а якщо фото вже там — прибрати.
    func toggleAlbum(_ album: AlbumMenu.Album) {
        guard let menu = albumMenu else { return }
        changeAlbum(album, assetId: menu.assetId, add: !menu.memberOf.contains(album.id))
    }

    /// ↩: додати в останній використаний альбом, не відкриваючи меню.
    func addToLastAlbum() {
        guard let index, currentAsset != nil else { return }
        let id = ids[index]
        guard let album = menuAlbums().first, recentAlbums.contains(album.id) else {
            flashHint("Спершу вибери альбом у меню ↑")
            return
        }
        guard !library.albumIds(containing: id).contains(album.id) else {
            flashHint("Уже в «\(album.title)»")
            return
        }
        changeAlbum(album, assetId: id, add: true)
    }

    func createAlbumAndAdd(_ title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let assetId = albumMenu?.assetId else { return }
        Task {
            do {
                let album = AlbumMenu.Album(id: try await changes.createAlbum(title: title), title: title)
                library.reloadAlbums()
                if albumMenu?.assetId == assetId { albumMenu?.albums.insert(album, at: 0) }
                changeAlbum(album, assetId: assetId, add: true)
            } catch {
                report("Не вдалося створити альбом: \(error.localizedDescription)")
            }
        }
    }

    /// Галочка в меню міняється одразу; запис у undo — лише після успішної зміни в Photos.
    private func changeAlbum(_ album: AlbumMenu.Album, assetId: String, add: Bool) {
        setMembership(album.id, assetId: assetId, add)
        albumMenu?.error = nil
        Task {
            do {
                try await changes.setAlbumMembership(assetId: assetId, albumId: album.id, add)
            } catch {
                setMembership(album.id, assetId: assetId, !add)
                report("Не вдалося змінити альбом «\(album.title)»: \(error.localizedDescription)")
                return
            }
            if add {
                recentAlbums = AlbumMenu.remember(album.id, in: recentAlbums)
                UserDefaults.standard.set(recentAlbums, forKey: Self.recentAlbumsKey)
            }
            // Фото, яке кладуть в альбом, не має лишатися в черзі на видалення.
            let unqueue = add && store.decision(for: assetId)?.kind == .delete
            commit([], cleared: unqueue ? [(assetId, nil)] : [],
                   album: .init(albumId: album.id, assetId: assetId, added: add), focusId: assetId)
            flashHint((add ? "Додано в «\(album.title)»" : "Прибрано з «\(album.title)»") + (unqueue ? " · знято з черги" : ""))
        }
    }

    private func setMembership(_ albumId: String, assetId: String, _ isMember: Bool) {
        guard albumMenu?.assetId == assetId else { return }
        if isMember { albumMenu?.memberOf.insert(albumId) } else { albumMenu?.memberOf.remove(albumId) }
    }

    private func revert(_ change: UndoEntry.AlbumChange) {
        Task {
            do {
                try await changes.setAlbumMembership(assetId: change.assetId, albumId: change.albumId, !change.added)
            } catch {
                message = "Не вдалося скасувати зміну альбому: \(error.localizedDescription)"
            }
        }
    }

    private func report(_ error: String) {
        message = error
        albumMenu?.error = error
    }

    /// Пункт «Обране» в меню: поставити чи зняти, без переходу далі.
    func toggleFavoriteInMenu() {
        guard let menu = albumMenu else { return }
        let id = menu.assetId
        let wasFavorite = menu.isFavorite
        albumMenu?.isFavorite = !wasFavorite
        setFavorite(id, !wasFavorite)
        let current = store.decision(for: id)
        if !wasFavorite {
            commit([(Decision(assetId: id, kind: .favorite, decidedAt: .now), false)], focusId: id)
            stats.record()
        } else if let current, current.kind != .favorite {
            commit([(current, true)], focusId: id)
        } else {
            commit([], cleared: [(id, true)], focusId: id)
        }
    }

    /// Пункт «Відкласти» в меню: відкласти чи зняти, без переходу далі.
    func toggleSkipInMenu() {
        guard let id = albumMenu?.assetId else { return }
        if store.decision(for: id)?.kind == .skip {
            commit([], cleared: [(id, nil)], focusId: id)
        } else {
            commit([(Decision(assetId: id, kind: .skip, decidedAt: .now), nil)], focusId: id)
            stats.record()
        }
    }

    // MARK: - Стрічка превʼю

    /// Місце в стрічці: лише позиція й ідентифікатор; PHAsset і мініатюру комірка бере сама, коли зʼявляється.
    struct FilmstripEntry: Identifiable {
        let id: String
        let position: Int
    }

    /// Скільки сусідів з кожного боку тримати в стрічці (її можна прокрутити в межах цього вікна).
    static let filmstripRadius = 200
    private(set) var filmstrip: [FilmstripEntry] = []
    /// Збільшується після кожної зміни рішень, щоб комірки стрічки оновили позначки.
    private(set) var decisionsVersion = 0

    /// Клік по мініатюрі: показати цей кадр (навіть якщо він уже оцінений).
    func jump(to position: Int) {
        guard position >= 0, position < count, position != index else { return }
        index = position
        show()
    }

    func filmstripAsset(at position: Int) -> PHAsset? { asset(at: position) }

    func decision(forAssetId id: String) -> Decision? { store.decision(for: id) }

    private func refreshFilmstrip(around index: Int?) {
        guard let index, count > 0 else {
            filmstrip = []
            return
        }
        let lower = max(0, index - Self.filmstripRadius)
        let upper = min(count - 1, index + Self.filmstripRadius)
        filmstrip = (lower...upper).map { FilmstripEntry(id: ids[$0], position: $0) }
    }

    // MARK: - Серії схожих кадрів

    struct SeriesItem: Identifiable {
        let id: String
        let asset: PHAsset
        let decision: Decision?
        var bytes: Int64 = 0
        var quality: QualityMetrics?
        var isEdited = false
        var hasLocation = false

        var pixels: Int { asset.pixelWidth * asset.pixelHeight }

        var candidate: AutoMark.Candidate {
            AutoMark.Candidate(id: id, pixels: pixels, bytes: bytes, date: asset.creationDate,
                               isFavorite: asset.isFavorite || decision?.kind == .favorite, quality: quality,
                               isEdited: isEdited, hasLocation: hasLocation)
        }
    }

    /// Вкладка «Схожі кадри» (пошук по всій вибірці).
    let similarScan = SimilarScan()

    /// Позиції серії, до якої належить поточний кадр (≥ 2 кадри), інакше порожньо.
    private(set) var series: [Int] = []
    var isSeriesPresented = false
    private(set) var seriesItems: [SeriesItem] = []
    /// Кадри серії, які залишаються; решта піде в чергу.
    var seriesKeep: Set<String> = []

    /// Сусідні фото (не відео), зняті з проміжком ≤ seriesGap. Лише для порядку за датою.
    private func detectSeries(around index: Int) -> [Int] {
        guard builtFilter?.order != .largestFirst,
              let current = asset(at: index), current.mediaType == .image,
              current.creationDate != nil else { return [] }

        func neighbours(step: Int) -> [Int] {
            var result: [Int] = []
            var previousDate = current.creationDate!
            var p = index + step
            while result.count < Self.seriesLimit, let a = asset(at: p), a.mediaType == .image,
                  let date = a.creationDate, abs(date.timeIntervalSince(previousDate)) <= Self.seriesGap {
                result.append(p)
                previousDate = date
                p += step
            }
            return result
        }

        let positions = neighbours(step: -1).reversed() + [index] + neighbours(step: 1)
        return positions.count >= 2 ? Array(positions) : []
    }

    /// Серія за вмістом: сусідні фото в межах `similarWindow`, схожі на попередній кадр серії.
    /// Рахується у фоні після показу кадру; бейдж зʼявляється, коли готово.
    private func detectSimilarSeries(around index: Int) async -> [Int] {
        guard builtFilter?.order == .oldestFirst || builtFilter?.order == .newestFirst,
              let current = asset(at: index), current.mediaType == .image,
              let currentDate = current.creationDate else { return [] }

        func neighbours(step: Int) async -> [Int] {
            var result: [Int] = []
            var previous = current
            var previousDate = currentDate
            var p = index + step
            while result.count < Self.seriesLimit, !Task.isCancelled,
                  let a = asset(at: p), a.mediaType == .image, let date = a.creationDate {
                let gap = abs(date.timeIntervalSince(previousDate))
                guard gap <= Self.similarWindow else { break }
                if gap > Self.seriesGap {
                    guard let distance = await similarity.distance(previous, a),
                          distance < SimilarityService.threshold else { break }
                }
                result.append(p)
                previous = a
                previousDate = date
                p += step
            }
            return result
        }

        let before = await neighbours(step: -1)
        let after = await neighbours(step: 1)
        let positions = before.reversed() + [index] + after
        return positions.count >= 2 ? Array(positions) : []
    }

    private func updateSeries(around index: Int) {
        seriesTask?.cancel()
        series = detectSeries(around: index)
        let id = ids[index]
        seriesTask = Task { [weak self] in
            guard let self else { return }
            let similar = await self.detectSimilarSeries(around: index)
            guard !Task.isCancelled, self.currentAsset?.localIdentifier == id,
                  similar.count > self.series.count else { return }
            self.series = similar
        }
    }

    /// B: відкрити серію. Типово залишається лише поточний кадр.
    func openSeries() {
        guard series.count >= 2, let current = currentAsset else { return }
        seriesItems = series.compactMap { position in
            asset(at: position).map(makeSeriesItem)
        }
        seriesKeep = [current.localIdentifier]
        seriesBestId = nil
        isSeriesPresented = true
        analyzeSeriesQuality()
    }

    /// Кадр, який автовибір вважає найкращим (зірочка в сітці).
    private(set) var seriesBestId: String?

    /// A: залишити найкращий кадр серії за правилом автовибору (і обране, якщо так налаштовано).
    func autoMarkSeries() {
        let candidates = seriesItems.map(\.candidate)
        let settings = similarScan.settings
        seriesBestId = AutoMark.best(candidates, rule: settings.rule, weights: settings.weights)?.id
        seriesKeep = AutoMark.keep(candidates, rule: settings.rule, keepFavorites: settings.keepFavorites,
                                   weights: settings.weights)
    }

    private func makeSeriesItem(_ asset: PHAsset) -> SeriesItem {
        let id = asset.localIdentifier
        return SeriesItem(id: id, asset: asset, decision: store.decision(for: id),
                          bytes: LibraryService.fileSize(of: asset), quality: quality.metrics(for: id),
                          isEdited: asset.hasAdjustments, hasLocation: asset.location != nil)
    }

    /// Дораховує якість кадрів серії, яких ще немає в кеші (для автовибору і порівняння).
    private func analyzeSeriesQuality() {
        let missing = seriesItems.filter { $0.quality?.faceCount == nil }.map(\.asset)
        guard !missing.isEmpty else { return }
        Task { [weak self] in
            for asset in missing {
                guard let self, self.isSeriesPresented else { return }
                guard let metrics = await self.quality.analyze(asset) else { continue }
                if let i = self.seriesItems.firstIndex(where: { $0.id == asset.localIdentifier }) {
                    self.seriesItems[i].quality = metrics
                }
            }
        }
    }

    func toggleSeriesKeep(_ id: String) {
        if seriesKeep.contains(id) { seriesKeep.remove(id) } else { seriesKeep.insert(id) }
    }

    /// Вибрані — «залишити» (обране не чіпається), решта — у чергу. Одна дія для ⌘Z.
    func applySeries() {
        guard !seriesItems.isEmpty else { return }
        var decisions: [(Decision, wasFavorite: Bool?)] = []
        for item in seriesItems {
            if seriesKeep.contains(item.id) {
                if item.decision?.kind == .favorite || item.decision?.kind == .keep { continue }
                decisions.append((Decision(assetId: item.id, kind: .keep, decidedAt: .now), nil))
            } else {
                if item.decision?.kind == .delete { continue }
                decisions.append((Decision(assetId: item.id, kind: .delete, decidedAt: .now,
                                           bytes: LibraryService.fileSize(of: item.asset)), nil))
            }
        }
        commit(decisions, focusId: seriesItems[0].id)

        let last = seriesItems.last.flatMap { positionById[$0.id] } ?? (index ?? 0)
        isSeriesPresented = false
        index = nextVisible(from: last + 1)
        show()
    }

    // MARK: - Схожі кадри по всій вибірці

    /// Скільки зображень аналізувати одночасно під час пошуку.
    private static let scanConcurrency = 4

    func openSimilar() {
        guard library.assets != nil, !isPreparing else { return }
        tab = .similar
    }

    private func tabChanged() {
        switch tab {
        case .similar:
            stopPlayback()
            isAlbumMenuPresented = false
            decisionOnLeave = currentDecision?.kind
            if similarScan.phase == .idle || similarScan.scannedFilter != filter { startSimilarScan() }
        case .review:
            // Поки були в «Схожих кадрах», поточне фото могло отримати рішення — тоді далі.
            if let index, store.decision(for: ids[index])?.kind != decisionOnLeave, !isVisible(index) {
                self.index = nextVisible(from: index)
            }
            show()
        }
    }

    /// Бібліотека змінилась: інший фільтр — новий пошук, той самий (видалили чергу, зміни з iPhone) —
    /// лише прибрати зниклі фото, не гублячи місце в списку.
    private func similarLibraryChanged() {
        guard similarScan.phase != .idle else { return }
        if similarScan.scannedFilter != filter {
            if tab == .similar { startSimilarScan() }
        } else {
            pruneSimilar(checking: similarScan.groups)
        }
    }

    /// Прибирає зі списку схожих кадри з `groups`, яких уже немає в бібліотеці.
    private func pruneSimilar(checking groups: [SimilarScan.Group]) {
        let ids = groups.flatMap { $0.items.map(\.id) }
        guard !ids.isEmpty else { return }
        var gone = Set(ids)
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            gone.remove(asset.localIdentifier)
        }
        if !gone.isEmpty { similarScan.prune(gone: gone) }
    }

    /// Шукає групи схожих фото в поточному фільтрі. Відбитки й оцінки якості кешуються,
    /// тож повторний пошук з іншими налаштуваннями майже миттєвий.
    func startSimilarScan() {
        similarScan.task?.cancel()
        guard let fetch = library.assets else { return }
        let settings = similarScan.settings
        similarScan.scannedFilter = filter
        similarScan.generation += 1
        similarScan.resetHistory()
        similarScan.foundCount = 0
        similarScan.groups = []
        similarScan.selection = nil
        similarScan.phase = .scanning("Збираю фото…", nil)
        similarScan.task = Task { [weak self] in
            await self?.runSimilarScan(fetch, settings: settings)
        }
    }

    func cancelSimilarScan() {
        similarScan.task?.cancel()
        similarScan.task = nil
        if similarScan.isScanning { similarScan.phase = .idle }
    }

    private func runSimilarScan(_ fetch: PHFetchResult<PHAsset>, settings: SimilarGrouping.Settings) async {
        let started = ContinuousClock.now
        let photos: [PHAsset] = await Task.detached(priority: .userInitiated) {
            var result: [PHAsset] = []
            result.reserveCapacity(fetch.count)
            for i in 0..<fetch.count {
                let asset = fetch.object(at: i)
                if asset.mediaType == .image, asset.creationDate != nil { result.append(asset) }
            }
            result.sort { $0.creationDate! < $1.creationDate! }
            return result
        }.value
        guard !Task.isCancelled else { return }
        similarScan.scannedCount = photos.count

        let dates = photos.map { $0.creationDate! }
        let pairs = SimilarGrouping.pairsNeedingDistance(dates: dates, window: settings.window)

        // 1. Відбитки для кадрів, які мають сусіда в межах інтервалу.
        var needed = Set<Int>()
        for i in pairs { needed.insert(i); needed.insert(i + 1) }
        let known = await similarity.knownIds()
        let missing = needed.sorted().map { photos[$0] }.filter { !known.contains($0.localIdentifier) }
        await analyzeForScan(missing.map(AnalysisJob.asset), prints: true, title: "Аналізую вміст", report: reportSimilar)
        guard !Task.isCancelled else { return }

        // 2. Схожість сусідніх пар.
        similarScan.phase = .scanning("Порівнюю сусідні кадри…", nil)
        var distances: [Int: Float] = [:]
        for (k, i) in pairs.enumerated() {
            if Task.isCancelled { return }
            distances[i] = await similarity.storedDistance(photos[i].localIdentifier, photos[i + 1].localIdentifier)
            if k % 500 == 0 { similarScan.phase = .scanning("Порівнюю сусідні кадри…", Double(k) / Double(pairs.count)) }
        }
        let ranges = SimilarGrouping.groups(dates: dates, window: settings.window,
                                            threshold: settings.level.threshold) { distances[$0] }

        // 3. Групи; за потреби без тих, де все вже вирішено.
        var members = ranges.map { Array(photos[$0]) }
        if settings.skipDecided {
            members = members.filter { group in
                group.contains { asset in
                    let kind = store.decision(for: asset.localIdentifier)?.kind
                    return kind == nil || kind == .skip
                }
            }
        }

        // 4. Відбитки й оцінки всіх кадрів груп, яких ще немає в кеші (для автовибору).
        let printed = await similarity.knownIds()
        let unscored = members.joined().filter { asset in
            let id = asset.localIdentifier
            return !printed.contains(id) || quality.metrics(for: id)?.faceCount == nil
        }
        await analyzeForScan(unscored.map(AnalysisJob.asset), prints: true, title: "Оцінюю якість", report: reportSimilar)
        guard !Task.isCancelled else { return }

        // 5. Відстані всередині груп: чи прибраний кадр — той самий знімок, що й найкращий.
        similarScan.phase = .scanning("Порівнюю кадри в групах…", nil)
        let groupPairs = members.map { group in
            let ids = group.map(\.localIdentifier)
            return ids.indices.flatMap { i in
                ids[(i + 1)...].map { CrossMatch.Pair(library: ids[i], folder: $0) }
            }
        }
        let inGroup = await similarity.distances(Array(groupPairs.joined()))
        guard !Task.isCancelled else { return }

        similarScan.phase = .scanning("Рахую розміри…", nil)
        let flat = Array(members.joined())
        let facts: [(bytes: Int64, isEdited: Bool, hasLocation: Bool)] = await Task.detached(priority: .userInitiated) {
            flat.map { (LibraryService.fileSize(of: $0), $0.hasAdjustments, $0.location != nil) }
        }.value
        guard !Task.isCancelled else { return }

        var offset = 0
        var groups: [SimilarScan.Group] = []
        for (g, group) in members.enumerated() {
            let items = group.enumerated().map { k, asset in
                let id = asset.localIdentifier
                let fact = facts[offset + k]
                return SeriesItem(id: id, asset: asset, decision: store.decision(for: id),
                                  bytes: fact.bytes, quality: quality.metrics(for: id),
                                  isEdited: fact.isEdited, hasLocation: fact.hasLocation)
            }
            offset += group.count
            let distances = groupPairs[g].reduce(into: [CrossMatch.Pair: Float]()) { $0[$1] = inGroup[$1] }
            groups.append(SimilarScan.Group(id: items[0].id, items: items, keep: [], distances: distances))
        }
        similarScan.groups = groups
        similarScan.autoMarkAll()
        similarScan.foundCount = groups.count
        similarScan.selection = groups.first?.id
        similarScan.phase = .done
        let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
        log.info("similar: \(groups.count, privacy: .public) groups from \(photos.count, privacy: .public) photos in \(ms, privacy: .public) ms")
    }

    /// Що аналізувати: фото з бібліотеки або файл із папки (ключ кешу — `FolderItem.key`).
    private enum AnalysisJob: Sendable {
        case asset(PHAsset)
        case file(key: String, url: URL)

        var id: String {
            switch self {
            case let .asset(asset): asset.localIdentifier
            case let .file(key, _): key
            }
        }

        func image() async -> CGImage? {
            switch self {
            case let .asset(asset): await ImageLoader.analysisImage(for: asset)
            case let .file(_, url): FolderService.thumbnail(url, side: QualityAnalyzer.side)
            }
        }
    }

    private func reportSimilar(_ text: String, _ progress: Double?) {
        similarScan.phase = .scanning(text, progress)
    }

    /// Одне зображення 512 px на кадр: з нього відбиток схожості (якщо треба) і оцінка якості (якщо її немає).
    private func analyzeForScan(_ jobs: [AnalysisJob], prints: Bool, title: String,
                                report: (String, Double?) -> Void) async {
        guard !jobs.isEmpty else { return }
        let needQuality = Set(jobs.map(\.id).filter { quality.metrics(for: $0)?.faceCount == nil })
        let total = jobs.count
        var done = 0
        report("\(title)… 0 із \(total.formatted())", 0)

        await withTaskGroup(of: (String, Data?, QualityMetrics?).self) { group in
            var next = 0
            func addNext() {
                guard next < jobs.count else { return }
                let job = jobs[next]
                let wantsQuality = needQuality.contains(job.id)
                next += 1
                group.addTask {
                    let id = job.id
                    guard !Task.isCancelled, let image = await job.image() else {
                        return (id, nil, nil)
                    }
                    let print = prints ? SimilarityService.makePrint(from: image) : nil
                    let metrics = wantsQuality ? await QualityAnalyzer.analyze(image) : nil
                    return (id, print, metrics)
                }
            }
            for _ in 0..<Self.scanConcurrency { addNext() }
            for await (id, print, metrics) in group {
                if let print { await similarity.store(id, print) }
                if let metrics { quality.store(id, metrics) }
                done += 1
                if done % 10 == 0 || done == total {
                    report("\(title)… \(done.formatted()) із \(total.formatted())", Double(done) / Double(total))
                }
                if done % 500 == 0 {
                    await similarity.flush()
                    quality.flush()
                }
                if Task.isCancelled { group.cancelAll() } else { addNext() }
            }
        }
        await similarity.flush(force: true)
        quality.flush()
        qualityVersion += 1
    }

    /// Записує рішення вибраних груп однією дією (⌘Z) і прибирає їх зі списку:
    /// залишені — «залишити», решта — у чергу на видалення.
    func confirmSimilar(_ groupIds: Set<SimilarScan.Group.ID>) {
        guard similarScan.phase == .done else { return }
        let groups = similarScan.groups.filter { groupIds.contains($0.id) }
        guard let first = groups.first?.items.first else { return }
        // «Обране» могли поставити вже після пошуку — такі кадри в чергу не йдуть, крім ручного вибору.
        let favorites = similarScan.settings.keepFavorites
            ? favoriteIds(groups.filter { !$0.isEdited }.flatMap { $0.deleteItems.map(\.id) })
            : []
        var decisions: [(Decision, wasFavorite: Bool?)] = []
        var queuedCount = 0
        var queuedSize: Int64 = 0
        let now = Date.now
        for group in groups {
            for item in group.items {
                let current = store.decision(for: item.id)?.kind
                let kept = group.keep.contains(item.id) || favorites.contains(item.id)
                guard let kind = SimilarReview.decision(kept: kept, current: current) else { continue }
                if kind == .delete {
                    queuedCount += 1
                    queuedSize += item.bytes
                }
                decisions.append((Decision(assetId: item.id, kind: kind, decidedAt: now,
                                           bytes: kind == .delete ? item.bytes : nil), nil))
            }
        }
        let confirmation = SimilarScan.Confirmation(
            generation: similarScan.generation, removed: similarScan.remove(groupIds),
            queued: queuedCount, bytes: queuedSize
        )
        similarScan.record(confirmation)
        commit(decisions, similar: confirmation, focusId: first.id)
        log.info("similar: confirmed \(groups.count, privacy: .public) groups, \(queuedCount, privacy: .public) queued")
    }

    /// Які з цих фото зараз в обраному: у Photos чи за рішенням.
    private func favoriteIds(_ ids: [String]) -> Set<String> {
        var result = Set(ids.filter { store.decision(for: $0)?.kind == .favorite })
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            if asset.isFavorite { result.insert(asset.localIdentifier) }
        }
        return result
    }

    // MARK: - Порівняння з папкою

    /// Вікно «Порівняти з папкою» (копії між бібліотекою і папкою на диску).
    let folderCompare = FolderCompare()

    /// Що знайшов останній пошук до порогу схожості: пари-кандидати з відстанями і все, щоб зібрати групи.
    /// Зміна «Схожості» перегруповує з нього, не читаючи папку й бібліотеку заново.
    private struct FolderScanCache {
        /// Папка + версія бібліотеки + фільтр (`folderKey`).
        let key: String
        let pairs: [CrossMatch.Pair]
        let distances: [CrossMatch.Pair: Float]
        let assetById: [String: PHAsset]
        let fileByKey: [String: FolderItem]
        let summary: FolderCompare.Summary
        /// Розміри фото бібліотеки, які вже порахували для груп.
        var sizes: [String: Int64] = [:]
    }

    @ObservationIgnored private var folderCache: FolderScanCache?
    /// Збільшується з кожним пошуком і скасуванням: запізнілі оновлення старого пошуку ігноруються.
    @ObservationIgnored private var folderGeneration = 0

    private func folderKey(_ root: URL) -> String {
        "\(root.standardizedFileURL.path)|\(library.version)|\(filter.summary)|\(filter.albumId ?? "")"
    }

    private func isCurrentFolderScan(_ generation: Int) -> Bool {
        generation == folderGeneration && !Task.isCancelled
    }

    func openFolderCompare() {
        guard library.assets != nil else { return }
        folderCompare.isPresented = true
        if folderCompare.folder == nil {
            switch FolderService.restoreFolder() {
            case .none: break
            case let .available(url): folderCompare.setFolder(url)
            case let .unavailable(reason): folderCompare.folderProblem = reason
            }
        }
        if folderCompare.folder != nil, folderCompare.phase == .idle { startFolderCompare() }
    }

    func chooseCompareFolder() {
        guard !folderCompare.isApplying,
              let url = FolderService.pickFolder(startingAt: folderCompare.folder) else { return }
        cancelFolderCompare()
        folderCompare.setFolder(url)
        startFolderCompare()
    }

    /// Повний пошук: читає папку, бібліотеку, відбитки, групує.
    func startFolderCompare() {
        let compare = folderCompare
        guard !compare.isApplying else { return }
        compare.task?.cancel()
        folderGeneration += 1
        let generation = folderGeneration
        folderCache = nil
        guard let root = compare.folder, let fetch = library.assets else { return }
        guard FileManager.default.fileExists(atPath: root.path) else {
            compare.folderProblem = "Папка «\(root.lastPathComponent)» зараз недоступна. Можливо, диск відключено."
            compare.phase = .idle
            return
        }
        compare.folderProblem = nil
        compare.groups = []
        compare.selection = nil
        compare.phase = .scanning("Читаю папку…", nil)
        let key = folderKey(root)
        compare.task = Task { [weak self] in
            await self?.runFolderCompare(root: root, fetch: fetch, key: key, generation: generation)
        }
    }

    /// Нова «Схожість»: групи з пар минулого пошуку (лише CrossMatch.groups, якість і розміри нових учасників).
    /// Якщо минулого пошуку немає або папка, бібліотека чи фільтр змінились — повний пошук.
    func regroupFolderCompare() {
        let compare = folderCompare
        // Пошук, що йде зараз, сам візьме поточний поріг (і перегрупує, якщо поріг змінився під час групування).
        guard !compare.isApplying, !compare.isScanning else { return }
        guard let root = compare.folder, let cache = folderCache, cache.key == folderKey(root) else {
            if compare.phase == .done { startFolderCompare() }
            return
        }
        compare.task?.cancel()
        folderGeneration += 1
        let generation = folderGeneration
        compare.groups = []
        compare.selection = nil
        compare.phase = .scanning("Групую…", nil)
        compare.task = Task { [weak self] in
            await self?.finishFolderCompare(cache, generation: generation, started: .now)
        }
    }

    func cancelFolderCompare() {
        guard !folderCompare.isApplying else { return }
        folderCompare.task?.cancel()
        folderCompare.task = nil
        folderGeneration += 1
        if folderCompare.isScanning { folderCompare.phase = .idle }
    }

    /// Звіт про хід пошуку; від застарілого пошуку ігнорується.
    private func folderReporter(_ generation: Int) -> (String, Double?) -> Void {
        { [weak self] text, progress in
            guard let self, self.folderGeneration == generation else { return }
            self.folderCompare.phase = .scanning(text, progress)
        }
    }

    private func runFolderCompare(root: URL, fetch: PHFetchResult<PHAsset>, key: String, generation: Int) async {
        let started = ContinuousClock.now
        let report = folderReporter(generation)

        // 1. Файли папки з датами зйомки.
        let scan = await Self.scanFolder(root, generation: generation, model: self)
        guard isCurrentFolderScan(generation) else { return }
        let dated = scan.items.filter { $0.date != nil }
        var summary = FolderCompare.Summary(files: scan.items.count, undated: scan.items.count - dated.count,
                                            unreadable: scan.unreadable)

        // 2. Фото бібліотеки (поточний фільтр) лише в діапазоні дат папки.
        report("Збираю фото бібліотеки…", nil)
        let dates = dated.compactMap(\.date)
        let margin = CrossMatch.approximateTolerance
        let photos: [PHAsset]
        if let low = dates.min(), let high = dates.max() {
            photos = await Self.libraryPhotos(fetch, from: low.addingTimeInterval(-margin), to: high.addingTimeInterval(margin))
        } else {
            photos = []
        }
        guard isCurrentFolderScan(generation) else { return }
        summary.libraryPhotos = photos.count
        let assetById = Dictionary(photos.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        let fileByKey = Dictionary(dated.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })

        // 3. Пари-кандидати за датою.
        let pairs = CrossMatch.candidatePairs(
            library: photos.map { .init(id: $0.localIdentifier, date: $0.creationDate!,
                                        aspect: CrossMatch.aspectRatio(width: $0.pixelWidth, height: $0.pixelHeight)) },
            folder: dated.map { .init(id: $0.key, date: $0.date!, precision: $0.precision,
                                      aspect: CrossMatch.aspectRatio(width: $0.pixelWidth, height: $0.pixelHeight)) }
        )

        // 4. Відбитки для всіх, хто має пару (з кешу, якщо вже пораховані).
        var neededAssets = Set<String>(), neededFiles = Set<String>()
        for pair in pairs { neededAssets.insert(pair.library); neededFiles.insert(pair.folder) }
        let known = await similarity.knownIds()
        let jobs = neededAssets.subtracting(known).compactMap { assetById[$0] }.map(AnalysisJob.asset)
            + neededFiles.subtracting(known).compactMap { fileByKey[$0] }.map { AnalysisJob.file(key: $0.key, url: $0.url) }
        await analyzeForScan(jobs, prints: true, title: "Аналізую вміст", report: report)
        guard isCurrentFolderScan(generation) else { return }

        // 5. Відстані пар (кешуються для зміни «Схожості»).
        report("Порівнюю…", nil)
        let distances = await similarity.distances(pairs)
        guard !Task.isCancelled, isCurrentFolderScan(generation) else { return }

        let cache = FolderScanCache(key: key, pairs: pairs, distances: distances, assetById: assetById,
                                    fileByKey: fileByKey, summary: summary)
        folderCache = cache
        log.info("folder compare: \(scan.items.count, privacy: .public) files, \(photos.count, privacy: .public) photos, \(pairs.count, privacy: .public) pairs")
        await finishFolderCompare(cache, generation: generation, started: started)
    }

    /// Групи з пар за поточним порогом, якість для автовибору, розміри фото бібліотеки.
    private func finishFolderCompare(_ cache: FolderScanCache, generation: Int, started: ContinuousClock.Instant) async {
        let compare = folderCompare
        let report = folderReporter(generation)
        let level = compare.settings.level
        let found = CrossMatch.groups(pairs: cache.pairs, threshold: level.threshold) { cache.distances[$0] }

        // 6. Якість (для автовибору) — лише тих, кого ще немає в кеші якості.
        let qualityJobs = found.flatMap { group in
            [cache.assetById[group.library].map(AnalysisJob.asset)]
                + group.folder.map { key in cache.fileByKey[key].map { AnalysisJob.file(key: key, url: $0.url) } }
        }
        .compactMap { $0 }
        .filter { quality.metrics(for: $0.id)?.faceCount == nil }
        await analyzeForScan(qualityJobs, prints: false, title: "Оцінюю якість", report: report)
        guard isCurrentFolderScan(generation) else { return }

        // 7. Розміри фото бібліотеки — лише нових учасників груп.
        var sizes = cache.sizes
        let missing = found.compactMap { cache.assetById[$0.library] }.filter { sizes[$0.localIdentifier] == nil }
        if !missing.isEmpty {
            report("Рахую розміри…", nil)
            let fresh = await Self.fileSizes(missing)
            guard isCurrentFolderScan(generation) else { return }
            sizes.merge(fresh) { a, _ in a }
            if folderCache?.key == cache.key { folderCache?.sizes = sizes }
        }

        var groups: [FolderCompare.Group] = []
        for group in found {
            guard let asset = cache.assetById[group.library] else { continue }
            let id = asset.localIdentifier
            let photo = SeriesItem(id: id, asset: asset, decision: store.decision(for: id), bytes: sizes[id] ?? 0)
            let files = group.folder.compactMap { cache.fileByKey[$0] }.map {
                FolderCompare.Item(source: .folder($0), quality: quality.metrics(for: $0.key))
            }
            groups.append(FolderCompare.Group(library: .init(source: .library(photo), quality: quality.metrics(for: id)),
                                              folder: files))
        }
        groups.sort { ($0.library.date ?? .distantPast) < ($1.library.date ?? .distantPast) }

        compare.summary = cache.summary
        compare.groups = groups
        compare.autoMarkAll()
        compare.selection = groups.first?.id
        compare.phase = .done
        compare.task = nil
        let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
        log.info("folder compare: \(groups.count, privacy: .public) groups at \(level.rawValue, privacy: .public) in \(ms, privacy: .public) ms")
        // «Схожість» змінили, поки групували, — перегрупувати з новим порогом.
        if compare.settings.level != level { regroupFolderCompare() }
    }

    // Фонова робота пошуку. Замикання для Dispatch/FileManager/PhotoKit створюються в nonisolated-функціях,
    // щоб не успадкувати MainActor. Скасування задачі пошуку передається у відʼєднану задачу.

    private nonisolated static func detachedCancellable<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        let handle = Task.detached(priority: .userInitiated) { work() }
        return await withTaskCancellationHandler { await handle.value } onCancel: { handle.cancel() }
    }

    private nonisolated static func scanFolder(_ root: URL, generation: Int, model: ReviewModel) async -> FolderService.ScanResult {
        await detachedCancellable {
            FolderService.scan(root) { count in
                Task { @MainActor in
                    let compare = model.folderCompare
                    guard model.folderGeneration == generation, compare.isScanning else { return }
                    compare.phase = .scanning("Читаю папку… \(count.formatted()) файлів", nil)
                }
            }
        }
    }

    private nonisolated static func libraryPhotos(_ fetch: PHFetchResult<PHAsset>, from: Date, to: Date) async -> [PHAsset] {
        await detachedCancellable {
            var result: [PHAsset] = []
            for i in 0..<fetch.count {
                if i % 500 == 0, Task.isCancelled { break }
                let asset = fetch.object(at: i)
                guard asset.mediaType == .image, let date = asset.creationDate, date >= from, date <= to else { continue }
                result.append(asset)
            }
            return result
        }
    }

    private nonisolated static func fileSizes(_ assets: [PHAsset]) async -> [String: Int64] {
        await detachedCancellable {
            var result: [String: Int64] = [:]
            for asset in assets {
                if Task.isCancelled { break }
                result[asset.localIdentifier] = LibraryService.fileSize(of: asset)
            }
            return result
        }
    }

    private nonisolated static func trashOffMain(_ files: [FolderItem]) async -> FolderService.TrashResult {
        await Task.detached(priority: .userInitiated) { FolderService.trash(files) }.value
    }

    /// Застосовує рішення всіх груп однією дією (⌘Z скасовує все, зокрема повертає файли з Кошика):
    /// фото бібліотеки — «залишити» або в чергу, файли папки — у Кошик Finder.
    /// Файли, які змінились чи зникли після пошуку, не чіпаються.
    func applyFolderCompare() async {
        let compare = folderCompare
        guard !compare.isApplying, compare.phase == .done, let root = compare.folder else { return }
        let groups = compare.groups
        guard let first = groups.first else { return }
        let now = Date.now

        var decisions: [(Decision, wasFavorite: Bool?)] = []
        var files: [FolderItem] = []
        for group in groups {
            for item in group.items {
                let kept = group.keep.contains(item.id)
                switch item.source {
                case let .library(photo):
                    if kept {
                        if photo.decision?.kind == .favorite || photo.decision?.kind == .keep { continue }
                        decisions.append((Decision(assetId: photo.id, kind: .keep, decidedAt: now), nil))
                    } else {
                        if photo.decision?.kind == .delete { continue }
                        decisions.append((Decision(assetId: photo.id, kind: .delete, decidedAt: now, bytes: photo.bytes), nil))
                    }
                case let .folder(file):
                    if !kept { files.append(file) }
                }
            }
        }

        // До await: новий пошук заборонено, а групи вже взято — ніщо не перезапише стан під час переміщення.
        compare.isApplying = true
        compare.task?.cancel()
        compare.task = nil
        folderGeneration += 1
        folderCache = nil
        compare.groups = []
        compare.selection = nil
        compare.phase = .scanning("Переміщую файли в Кошик…", nil)
        // Bookmark папки — поки доступ до неї відкрито: ⌘Z поверне файли й після «Інша папка…».
        let scope = files.isEmpty ? nil : FolderService.Scope(root: root)
        let result = files.isEmpty ? FolderService.TrashResult() : await Self.trashOffMain(files)
        compare.isApplying = false

        commit(decisions, trashed: result.moved, trashScope: scope, focusId: first.id)
        let queued = decisions.filter { $0.0.kind == .delete }.count
        log.info("folder compare: \(decisions.count, privacy: .public) decisions, \(result.moved.count, privacy: .public) files trashed, \(result.skipped.count, privacy: .public) skipped")

        var parts: [String] = []
        if queued > 0 { parts.append("у черзі \(queued.formatted()) фото") }
        if !result.moved.isEmpty { parts.append("у Кошику \(result.moved.count.formatted()) файлів") }
        if !result.skipped.isEmpty {
            parts.append("пропущено \(result.skipped.count.formatted()) файлів, змінених або зниклих після пошуку (напр. «\(result.skipped[0].lastPathComponent)»)")
        }
        if !result.failed.isEmpty {
            parts.append("не вдалося перемістити \(result.failed.count.formatted()) файлів: \(result.failed[0].reason)")
        }
        if !parts.isEmpty {
            let text = parts.joined(separator: " · ")
            message = text.prefix(1).uppercased() + text.dropFirst() + " (⌘Z — скасувати)"
        }

        compare.phase = .idle
        compare.isPresented = false
        if let index, !isVisible(index) { self.index = nextVisible(from: index) }
        show()
    }

    // MARK: - Масова дія: усе з фільтра в чергу

    var isBulkConfirmPresented = false
    private(set) var bulkCandidateCount = 0
    private(set) var isBulkWorking = false

    /// Непереглянуті й відкладені в поточному фільтрі. Рішення keep / favorite / delete не чіпаються.
    private var bulkCandidates: [Int] {
        ids.indices.filter { position in
            guard let decision = store.decision(for: ids[position]) else { return true }
            return decision.kind == .skip
        }
    }

    func prepareBulkQueue() {
        guard !isPreparing else { return }
        bulkCandidateCount = bulkCandidates.count
        isBulkConfirmPresented = true
    }

    /// Додає всі кандидати в чергу однією дією (⌘Z скасовує все) і відкриває чергу для перегляду.
    func queueAllInFilter() async {
        guard !isBulkWorking, let assets else { return }
        let positions = bulkCandidates
        guard !positions.isEmpty else { return }
        isBulkWorking = true
        defer { isBulkWorking = false }

        var sizes = sizesByPosition
        if sizes == nil {
            let all = await library.fileSizes(for: assets) { _ in }
            guard all.count == assets.count else { return }
            sizes = order.map { all[$0] }
            sizesByPosition = sizes
        }
        guard let sizes, assets === self.assets else { return } // вибірка змінилась поки рахувались розміри

        let now = Date.now
        let decisions = positions.map { position in
            (Decision(assetId: ids[position], kind: .delete, decidedAt: now, bytes: sizes[position]), wasFavorite: Bool?.none)
        }
        commit(decisions, focusId: ids[positions[0]])
        log.info("bulk: \(decisions.count, privacy: .public) queued from filter")

        if let index, !isVisible(index) { self.index = nextVisible(from: index) }
        show()
        openQueue()
    }

    // MARK: - Черга

    struct QueueItem: Identifiable {
        let id: String
        let asset: PHAsset
        let bytes: Int64
    }

    enum DeleteOutcome {
        case dryRun(count: Int, bytes: Int64, missing: Int)
        case deleted(count: Int, bytes: Int64, missing: Int)
        case cancelled
        case failed(String)
    }

    /// Сухий прогін: кнопка лише показує, що було б видалено. Типово увімкнено при кожному запуску.
    var dryRun = true

    // MARK: - Альбом «PhotoSwipe Trash» (дзеркало черги)

    enum AlbumState: Equatable {
        case off, syncing, synced(Int), failed(String)
    }

    private static let queueAlbumKey = "queueAlbum"
    private static let queueAlbumIdKey = "queueAlbumId"

    /// Тримати в Photos альбом з тими самими кадрами, що й у черзі.
    var queueAlbumEnabled = UserDefaults.standard.bool(forKey: queueAlbumKey) {
        didSet {
            UserDefaults.standard.set(queueAlbumEnabled, forKey: Self.queueAlbumKey)
            if queueAlbumEnabled { scheduleAlbumSync(delay: .zero) } else { albumState = .off }
        }
    }

    private(set) var albumState: AlbumState = .off
    @ObservationIgnored private var albumSyncPending = false
    @ObservationIgnored private var albumSyncAgain = false

    /// Синхронізація збирає зміни черги за 1,5 с і робить одну транзакцію.
    private func scheduleAlbumSync(delay: Duration = .milliseconds(1500)) {
        guard queueAlbumEnabled, library.hasAccess else { return }
        guard !albumSyncPending else {
            albumSyncAgain = true
            return
        }
        albumSyncPending = true
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            await self?.syncAlbum()
        }
    }

    private func syncAlbum() async {
        albumSyncAgain = false
        guard queueAlbumEnabled else {
            albumSyncPending = false
            return
        }
        albumState = .syncing
        let savedId = UserDefaults.standard.string(forKey: Self.queueAlbumIdKey)
        do {
            let report = try await changes.syncAlbum(albumId: savedId, wanted: Set(queued.keys))
            UserDefaults.standard.set(report.albumId, forKey: Self.queueAlbumIdKey)
            if queueAlbumEnabled { albumState = .synced(report.count) }
        } catch {
            log.error("album sync failed: \(error.localizedDescription, privacy: .public)")
            if queueAlbumEnabled { albumState = .failed(error.localizedDescription) }
        }
        albumSyncPending = false
        // Черга змінилась, поки йшла синхронізація, — ще раз.
        if albumSyncAgain { scheduleAlbumSync() }
    }

    func openPhotos() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
    var isQueuePresented = false
    private(set) var queueItems: [QueueItem] = []
    private(set) var isDeleting = false
    var deleteOutcome: DeleteOutcome?

    /// ⌘⌫: відкрити екран черги.
    func openQueue() {
        guard !isPreparing else { return }
        loadQueueItems()
        isQueuePresented = true
    }

    private func loadQueueItems() {
        let decisions = queued.keys
            .compactMap { store.decision(for: $0) }
            .sorted { $0.decidedAt < $1.decidedAt }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: decisions.map(\.assetId), options: nil)
        var assets: [String: PHAsset] = [:]
        for i in 0..<fetched.count {
            let asset = fetched.object(at: i)
            assets[asset.localIdentifier] = asset
        }
        queueItems = decisions.compactMap { decision in
            assets[decision.assetId].map { QueueItem(id: decision.assetId, asset: $0, bytes: decision.bytes ?? 0) }
        }
    }

    /// Перевіряє, які елементи черги ще існують (їх могли видалити на iPhone).
    private func refreshQueue() {
        let candidates = store.decisions.values.filter { $0.kind == .delete }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: candidates.map(\.assetId), options: nil)
        var existing = Set<String>()
        for i in 0..<fetched.count {
            existing.insert(fetched.object(at: i).localIdentifier)
        }
        queued = Dictionary(
            candidates.filter { existing.contains($0.assetId) }.map { ($0.assetId, $0.bytes ?? 0) },
            uniquingKeysWith: { a, _ in a }
        )
        recomputeCounters()
    }

    /// Клік по мініатюрі: фото повертається з черги як «залишити».
    func removeFromQueue(_ id: String) {
        let previous = store.decision(for: id)
        let keep = Decision(assetId: id, kind: .keep, decidedAt: .now)
        save { try store.set(keep) }
        decisionsVersion += 1
        adjustCounters(removing: previous, adding: keep)
        queueItems.removeAll { $0.id == id }
        if currentAsset?.localIdentifier == id { currentDecision = keep }
        refreshFilmstrip(around: index)
    }

    /// Кнопка «Видалити N елементів». У сухому прогоні нічого не змінює, лише звітує.
    func deleteQueue() async {
        guard !isDeleting, !queueItems.isEmpty else { return }
        isDeleting = true
        defer { isDeleting = false }

        let items = queueItems
        let bytesById = Dictionary(items.map { ($0.id, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        do {
            let report = try await changes.deleteAssets(ids: items.map(\.id), dryRun: dryRun)
            let bytes = report.found.reduce(Int64(0)) { $0 + (bytesById[$1] ?? 0) }

            if report.dryRun {
                for id in report.found { log.info("dry run: would delete \(id, privacy: .public)") }
                deleteOutcome = .dryRun(count: report.found.count, bytes: bytes, missing: report.missing.count)
                return
            }

            // Успіх: черга очищується, вибірка оновлюється.
            let gone = report.found + report.missing
            save { try store.clear(gone) }
            let goneSet = Set(gone)
            for id in gone { queued[id] = nil }
            recomputeCounters()
            queueItems.removeAll { goneSet.contains($0.id) }
            deleteOutcome = .deleted(count: report.found.count, bytes: bytes, missing: report.missing.count)
            deletedCount += report.found.count
            deletedBytes += bytes
            UserDefaults.standard.set(deletedCount, forKey: Self.deletedCountKey)
            UserDefaults.standard.set(Int(deletedBytes), forKey: Self.deletedBytesKey)
            library.reload() // ReviewView перезапустить rebuild() з новою вибіркою
        } catch let error as NSError
            where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.Code.userCancelled.rawValue {
            deleteOutcome = .cancelled
        } catch {
            deleteOutcome = .failed(error.localizedDescription)
        }
    }

    @discardableResult
    func requestThumbnail(for asset: PHAsset, side: CGFloat,
                          onImage: @escaping @MainActor (NSImage) -> Void) -> PHImageRequestID {
        loader.requestThumbnail(asset, side: side, onImage: onImage)
    }

    func cancelThumbnail(_ id: PHImageRequestID) {
        loader.cancelThumbnail(id)
    }

    /// Зображення під екран (2560 px) для порівняння серії.
    @discardableResult
    func requestDisplayImage(for asset: PHAsset, onImage: @escaping @MainActor (NSImage) -> Void) -> PHImageRequestID {
        loader.request(asset, onProgress: { _ in }, onDelivery: { result in
            if case let .success(delivery) = result { onImage(delivery.image) }
        })
    }

    func cancelDisplayImage(_ id: PHImageRequestID) {
        loader.cancel(id)
    }

    /// Оцінка якості для позначки в стрічці (лише з кешу).
    func qualityFlags(forAssetId id: String) -> Set<QualityFlag> {
        _ = qualityVersion
        return quality.metrics(for: id)?.flags ?? []
    }

    // MARK: - Лічильники

    /// «Переглянуто» і «відкладено» — у межах поточного фільтра; черга — уся бібліотека.
    private func recomputeCounters() {
        reviewedCount = 0
        deferredCount = 0
        for id in ids {
            switch store.decision(for: id)?.kind {
            case .skip: deferredCount += 1
            case .some: reviewedCount += 1
            case nil: break
            }
        }
        queueCount = queued.count
        queueBytes = queued.values.reduce(0, +)
    }

    private func adjustCounters(removing old: Decision?, adding new: Decision?) {
        if let old {
            if positionById[old.assetId] != nil {
                if old.kind == .skip { deferredCount -= 1 } else { reviewedCount -= 1 }
            }
            if old.kind == .delete, let bytes = queued.removeValue(forKey: old.assetId) {
                queueCount -= 1
                queueBytes -= bytes
            }
        }
        if let new {
            if positionById[new.assetId] != nil {
                if new.kind == .skip { deferredCount += 1 } else { reviewedCount += 1 }
            }
            if new.kind == .delete, queued[new.assetId] == nil {
                queued[new.assetId] = new.bytes ?? 0
                queueCount += 1
                queueBytes += new.bytes ?? 0
            }
        }
    }

    // MARK: - Навігація

    private func isUndecided(_ position: Int) -> Bool {
        store.decision(for: ids[position]) == nil
    }

    /// Відкладене раніше (до цього запуску або до початку другого проходу).
    private func isDeferred(_ position: Int) -> Bool {
        guard let decision = store.decision(for: ids[position]) else { return false }
        return decision.kind == .skip && decision.decidedAt < roundStart
    }

    /// Що можна гортати ← →: те, що показав би перегляд, плюс оцінене в цьому сеансі.
    private func isBrowsable(_ position: Int) -> Bool {
        isVisible(position) || sessionDecided.contains(ids[position])
    }

    /// →: фото без рішення отримує «залишити», далі наступний кадр.
    /// Якщо далі нічого — по колу до непереглянутих чи відкладених.
    /// `markKeep == false` (утримана клавіша) — лише гортання.
    func next(markKeep: Bool = true) {
        guard !ids.isEmpty, let index else { return }
        var marked = false
        if markKeep, currentAsset != nil,
           AlbumMenu.keepsOnAdvance(store.decision(for: ids[index]), roundStart: roundStart) {
            let id = ids[index]
            commit([(Decision(assetId: id, kind: .keep, decidedAt: .now), nil)], focusId: id)
            stats.record()
            marked = true
        }
        if let p = (index + 1..<ids.count).first(where: isBrowsable) {
            self.index = p
        } else if let p = nextVisible(from: index + 1), p != index {
            self.index = p
        } else if marked, !isVisible(index) {
            self.index = nil // щойно оцінене було останнім непереглянутим
        } else {
            return
        }
        show()
    }

    /// ←: попередній кадр без рішення (зокрема щойно оцінений, щоб переглянути чи змінити рішення).
    func previous() {
        guard !ids.isEmpty else { return }
        let start = index ?? ids.count
        guard let p = (0..<start).last(where: isBrowsable) else { return }
        index = p
        show()
    }

    /// Список відібрано за рішенням («У черзі», «Відкладені»…): «приховати переглянуті» не діє.
    var isDecisionMode: Bool { (builtFilter ?? filter).decision != .all }

    private func isVisible(_ position: Int) -> Bool {
        if let mode = builtFilter?.decision, mode != .all {
            return mode.matches(store.decision(for: ids[position])?.kind)
        }
        return !hideReviewed || isUndecided(position) || isDeferred(position)
    }

    /// Спершу непереглянуті (від `start` по колу), потім відкладені.
    private func nextVisible(from start: Int) -> Int? {
        guard !ids.isEmpty else { return nil }
        let start = min(max(start, 0), ids.count)
        if isDecisionMode { return scan(from: start, where: isVisible) }
        guard hideReviewed else { return start < ids.count ? start : nil }
        return scan(from: start, where: isUndecided) ?? scan(from: start, where: isDeferred)
    }

    private func scan(from start: Int, where test: (Int) -> Bool) -> Int? {
        for p in start..<ids.count where test(p) { return p }
        for p in 0..<start where test(p) { return p }
        return nil
    }

    private func hideReviewedChanged() {
        guard !isPreparing, !isDecisionMode else { return }
        if hideReviewed {
            if let index, !isVisible(index) {
                self.index = nextVisible(from: index)
                show()
            }
        } else if index == nil, !ids.isEmpty {
            // Усе переглянуто: показати останній оцінений елемент.
            index = undoStack.last.flatMap { positionById[$0.focusId] } ?? 0
            show()
        }
    }

    // MARK: - Відтворення (пробіл)

    func togglePlayback() {
        guard let asset = currentAsset else { return }
        if isPlaying {
            stopPlayback()
            return
        }
        let id = asset.localIdentifier
        if asset.mediaType == .video {
            isPlaying = true
            isLoadingPlayback = true
            playbackRequestID = loader.requestPlayerItem(asset) { [weak self] item in
                guard let self, self.isPlaying, self.currentAsset?.localIdentifier == id else { return }
                self.isLoadingPlayback = false
                guard let item else {
                    self.message = "Не вдалося відтворити відео"
                    self.isPlaying = false
                    return
                }
                let player = AVPlayer(playerItem: item)
                self.player = player
                if let seconds = self.pendingSeek {
                    player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                                toleranceBefore: .zero, toleranceAfter: .zero)
                    self.pendingSeek = nil
                }
                player.playImmediately(atRate: self.playbackRate)
            }
        } else if asset.mediaSubtypes.contains(.photoLive) {
            isPlaying = true
            isLoadingPlayback = true
            playbackRequestID = loader.requestLivePhoto(asset) { [weak self] livePhoto in
                guard let self, self.isPlaying, self.currentAsset?.localIdentifier == id else { return }
                self.isLoadingPlayback = false
                guard let livePhoto else {
                    self.message = "Не вдалося відтворити Live Photo"
                    self.isPlaying = false
                    return
                }
                self.livePhoto = livePhoto
            }
        }
    }

    // MARK: - Перемотування й швидкість відео

    static let seekStep: Double = 5
    static let rates: [Float] = [0.5, 1, 1.5, 2, 4]

    /// ⇧← ⇧→: перемотати відео. На відео, яке не грає, ⇧→ запускає відтворення.
    func seek(by seconds: Double) {
        guard let asset = currentAsset, asset.mediaType == .video else { return }
        guard let player else {
            if seconds > 0, !isPlaying { togglePlayback() }
            return
        }
        let duration = player.currentItem?.duration.seconds ?? asset.duration
        var target = player.currentTime().seconds + seconds
        if duration.isFinite { target = min(target, max(0, duration - 0.1)) }
        target = max(0, target)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        showHint(time: target, duration: duration)
    }

    /// [ ]: повільніше / швидше. Діє і на наступні відео.
    func changeRate(faster: Bool) {
        guard currentAsset?.mediaType == .video else { return }
        let i = Self.rates.firstIndex(of: playbackRate) ?? 1
        let j = min(max(i + (faster ? 1 : -1), 0), Self.rates.count - 1)
        playbackRate = Self.rates[j]
        if let player, player.rate != 0 { player.rate = playbackRate }
        showHint(time: player?.currentTime().seconds, duration: player?.currentItem?.duration.seconds ?? currentAsset?.duration)
    }

    /// Клік по кадру розкадровки: відтворити з цього моменту.
    func play(from seconds: Double) {
        if let player {
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            if player.rate == 0 { player.playImmediately(atRate: playbackRate) }
        } else {
            pendingSeek = seconds
            if !isPlaying { togglePlayback() }
        }
    }

    private func showHint(time: Double?, duration: Double?) {
        var parts: [String] = []
        if let time, time.isFinite {
            var text = Self.formatDuration(time)
            if let duration, duration.isFinite { text += " / " + Self.formatDuration(duration) }
            parts.append(text)
        }
        parts.append(playbackRate.formatted(.number.precision(.fractionLength(0...1))) + "×")
        flashHint(parts.joined(separator: " · "))
    }

    /// Показує коротку підказку на півтори секунди.
    private func flashHint(_ text: String) {
        hint = text
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.hint = nil
        }
    }

    // MARK: - Розкадровка

    static let storyboardFrames = 8

    private func loadStoryboard(for asset: PHAsset) {
        storyboardTask?.cancel()
        guard asset.mediaType == .video else {
            storyboard = .none
            return
        }
        storyboard = .loading
        let id = asset.localIdentifier
        loader.requestLocalAVAsset(asset) { [weak self] avAsset in
            guard let self, self.currentAsset?.localIdentifier == id else { return }
            guard let avAsset else {
                self.storyboard = .cloudOnly
                return
            }
            self.storyboardTask = Task { [weak self] in
                let generator = AVAssetImageGenerator(asset: avAsset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 240, height: 240)
                generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
                generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
                let duration = asset.duration
                let n = Self.storyboardFrames
                let times = (0..<n).map { CMTime(seconds: duration * (Double($0) + 0.5) / Double(n), preferredTimescale: 600) }
                var frames: [StoryboardFrame] = []
                for await result in generator.images(for: times) {
                    guard !Task.isCancelled else { return }
                    if case let .success(requested, image, _) = result {
                        let size = NSSize(width: image.width, height: image.height)
                        frames.append(StoryboardFrame(id: frames.count, time: requested.seconds,
                                                      image: NSImage(cgImage: image, size: size)))
                    }
                }
                guard let self, !Task.isCancelled, self.currentAsset?.localIdentifier == id else { return }
                self.storyboard = frames.isEmpty ? .cloudOnly : .frames(frames.sorted { $0.time < $1.time })
            }
        }
    }

    private func stopPlayback() {
        if let playbackRequestID { loader.cancel(playbackRequestID) }
        playbackRequestID = nil
        player?.pause()
        player = nil
        livePhoto = nil
        isPlaying = false
        isLoadingPlayback = false
        pendingSeek = nil
    }

    // MARK: - Інформація (I)

    func toggleInfo() {
        showInfo.toggle()
        refreshInfo()
    }

    private func refreshInfo() {
        guard showInfo, let asset = currentAsset else {
            info = nil
            return
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let primary = resources.first { [.photo, .video].contains($0.type) } ?? resources.first

        var kind = asset.mediaType == .video ? "Відео" : "Фото"
        if asset.mediaSubtypes.contains(.photoLive) { kind = "Live Photo" }
        if asset.mediaSubtypes.contains(.photoScreenshot) { kind = "Скріншот" }

        info = AssetInfo(
            date: asset.creationDate,
            filename: primary?.originalFilename,
            bytes: LibraryService.fileSize(of: asset),
            kind: kind,
            dimensions: "\(asset.pixelWidth)×\(asset.pixelHeight)",
            duration: asset.mediaType == .video ? Self.formatDuration(asset.duration) : nil,
            location: asset.location?.coordinate,
            isFavorite: asset.isFavorite
        )
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: - Зум

    /// Після першого збільшення фото вантажиться його повна версія (лише для цього фото).
    func loadZoomImageIfNeeded() {
        guard zoom.isZoomed, zoomImage == nil, !isLoadingZoom, let asset = currentAsset,
              asset.mediaType == .image, player == nil, livePhoto == nil else { return }
        let id = asset.localIdentifier
        isLoadingZoom = true
        zoomRequestID = loader.requestFull(asset, onProgress: { [weak self] progress in
            guard let self, self.currentAsset?.localIdentifier == id else { return }
            self.zoomProgress = progress
        }, onDelivery: { [weak self] result in
            guard let self, self.currentAsset?.localIdentifier == id else { return }
            self.isLoadingZoom = false
            self.zoomProgress = nil
            if case let .success(delivery) = result { self.zoomImage = delivery.image }
        })
    }

    private func resetZoom() {
        if let zoomRequestID { loader.cancelThumbnail(zoomRequestID) }
        zoomRequestID = nil
        zoomImage = nil
        zoomProgress = nil
        isLoadingZoom = false
        zoom.reset()
    }

    // MARK: - Свайпи трекпадом

    /// Кінець свайпу: вертикальний — рішення, горизонтальний — гортання; короткий — назад на місце.
    func endSwipe(_ total: CGSize, vertical: Bool, threshold: CGFloat) {
        swipeOffset = .zero
        if vertical {
            if total.height < -threshold { openAlbumMenu() } else if total.height > threshold { toggleQueue() }
        } else {
            if total.width < -threshold { next() } else if total.width > threshold { previous() }
        }
    }

    // MARK: - Якість

    private func updateQuality(for asset: PHAsset) {
        let id = asset.localIdentifier
        currentQuality = quality.metrics(for: id)
        guard currentQuality == nil, asset.mediaType == .image else { return }
        qualityTask = Task { [weak self] in
            guard let self else { return }
            let metrics = await self.quality.analyze(asset)
            guard !Task.isCancelled, self.currentAsset?.localIdentifier == id else { return }
            self.currentQuality = metrics
            self.qualityVersion += 1
        }
    }

    // MARK: - Статистика

    struct YearStat: Identifiable {
        let year: Int
        let total: Int
        let reviewed: Int
        var id: Int { year }
    }

    var libraryTotal: Int { library.allAssets?.count ?? 0 }

    /// Рішення за видами в усій бібліотеці (зокрема поза фільтром).
    func decisionCounts() -> (reviewed: Int, byKind: [Decision.Kind: Int]) {
        var byKind: [Decision.Kind: Int] = [:]
        for decision in store.decisions.values { byKind[decision.kind, default: 0] += 1 }
        let reviewed = byKind.filter { $0.key != .skip }.values.reduce(0, +)
        return (reviewed, byKind)
    }

    /// Переглянуто / усього за роками зйомки.
    func yearStats() async -> [YearStat] {
        let items = await library.yearsAndIds()
        var total: [Int: Int] = [:], reviewed: [Int: Int] = [:]
        for (year, id) in items where year > 0 {
            total[year, default: 0] += 1
            if let kind = store.decision(for: id)?.kind, kind != .skip { reviewed[year, default: 0] += 1 }
        }
        return total.keys.sorted().map { YearStat(year: $0, total: total[$0] ?? 0, reviewed: reviewed[$0] ?? 0) }
    }

    /// Скільки часу лишилось до кінця фільтра за поточного темпу.
    var etaText: String? {
        stats.eta(remaining: max(0, count - reviewedCount)).map(SessionStats.formatETA)
    }

    // MARK: - Завантаження зображення

    private func show() {
        stopPlayback()
        if let requestID { loader.cancel(requestID) }
        requestID = nil
        resetZoom()
        swipeOffset = .zero
        qualityTask?.cancel()
        seriesTask?.cancel()
        image = nil
        isDegraded = false
        cloudProgress = nil
        loadError = nil

        guard let index, let assets, let asset = asset(at: index) else {
            isAlbumMenuPresented = false
            currentAsset = nil
            currentDecision = nil
            currentQuality = nil
            storyboard = .none
            series = []
            refreshFilmstrip(around: nil)
            refreshInfo()
            loader.cacheWindow([])
            return
        }

        let id = asset.localIdentifier
        // Меню альбомів стосується одного фото: показано інше — закрити.
        if albumMenu?.assetId != id { isAlbumMenuPresented = false }
        currentAsset = asset
        currentDecision = store.decision(for: id)
        updateSeries(around: index)
        loadStoryboard(for: asset)
        updateQuality(for: asset)
        refreshFilmstrip(around: index)
        refreshInfo()
        requestedAt = .now

        requestID = loader.request(asset, onProgress: { [weak self] progress in
            guard let self, self.currentAsset?.localIdentifier == id else { return }
            self.cloudProgress = progress
        }, onDelivery: { [weak self] result in
            guard let self, self.currentAsset?.localIdentifier == id else { return }
            self.apply(result)
        })

        updateCacheWindow(around: index, in: assets)
    }

    private func apply(_ result: Result<ImageLoader.Delivery, ImageLoader.LoadError>) {
        switch result {
        case let .success(delivery):
            // Не замінювати якісну версію запізнілим превʼю.
            if delivery.isDegraded, image != nil, !isDegraded { return }
            image = delivery.image
            isDegraded = delivery.isDegraded
            if !delivery.isDegraded {
                cloudProgress = nil
                logTiming(fromCloud: delivery.isInCloud)
            }
        case let .failure(.failed(text)):
            if image == nil { loadError = text }
            isDegraded = false
            cloudProgress = nil
        }
    }

    /// Кеш: наступні видимі елементи (ті, що реально покажуться) і кілька останніх оцінених (для ⌘Z).
    private func updateCacheWindow(around index: Int, in assets: PHFetchResult<PHAsset>) {
        var positions: [Int] = [index]
        var seen: Set<Int> = [index]
        var i = index + 1
        while positions.count <= Self.preloadAhead, let next = nextVisible(from: i), seen.insert(next).inserted {
            positions.append(next)
            i = next + 1
        }
        positions += undoStack.suffix(Self.preloadBehind).compactMap { positionById[$0.focusId] }
        let fetchIndices = IndexSet(positions.map { order[$0] }.filter { $0 < assets.count })
        loader.cacheWindow(assets.objects(at: fetchIndices))
    }

    private func logTiming(fromCloud: Bool) {
        guard let requestedAt, let index else { return }
        let ms = Int((ContinuousClock.now - requestedAt) / .milliseconds(1))
        log.info("frame \(index, privacy: .public): \(ms, privacy: .public) ms\(fromCloud ? " (iCloud)" : "", privacy: .public)")
        self.requestedAt = nil
    }
}
