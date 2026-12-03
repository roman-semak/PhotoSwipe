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
    private static let filterDefaultsKey = "filter"

    /// Одна дія користувача для ⌘Z: одне рішення, серія або масова дія.
    private struct UndoEntry {
        struct Change {
            let assetId: String
            /// Рішення, яке було до цього (nil — не було).
            let previous: Decision?
            /// Чи було фото в обраному до натискання ↑ (nil — «обране» не змінювалось).
            let wasFavorite: Bool?
        }

        let changes: [Change]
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
    @ObservationIgnored private let loader = ImageLoader()
    @ObservationIgnored private let changes = ChangeService()
    @ObservationIgnored private let store = DecisionStore()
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
    @ObservationIgnored private var queued: [String: Int64] = [:]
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

    // Інформація (I)
    private(set) var showInfo = false
    private(set) var info: AssetInfo?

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
        let filterChanged = builtFilter != filter
        let targetFilter = filter
        if filterChanged || assets == nil {
            isPreparing = true
            preparingText = "Готую бібліотеку…"
        }

        let freshIds = await Self.identifiers(of: fresh)
        guard !Task.isCancelled else { return }

        var freshOrder = Array(freshIds.indices)
        var sizes: [Int64]?
        if targetFilter.needsSizes {
            let all = await library.fileSizes(for: fresh) { [weak self] progress in
                guard let self, self.isPreparing else { return }
                self.preparingText = "Рахую розміри… \(Int(progress * 100))%"
            }
            guard !Task.isCancelled, all.count == freshIds.count else { return }
            if let minBytes = targetFilter.minBytes {
                freshOrder = freshOrder.filter { all[$0] >= minBytes }
            }
            if targetFilter.order == .largestFirst {
                freshOrder.sort { a, b in all[a] != all[b] ? all[a] > all[b] : a < b }
            }
            sizes = freshOrder.map { all[$0] }
        }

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
        if kind == .favorite {
            wasFavorite = asset.isFavorite
            if !asset.isFavorite { setFavorite(id, true) }
        }

        let decision = Decision(
            assetId: id, kind: kind, decidedAt: .now,
            bytes: kind == .delete ? LibraryService.fileSize(of: asset) : nil
        )
        commit([(decision, wasFavorite)], focusId: id)

        self.index = nextVisible(from: index + 1)
        show()
    }

    /// Записує рішення одним пакетом і кладе їх у стек undo як одну дію.
    private func commit(_ decisions: [(Decision, wasFavorite: Bool?)], focusId: String) {
        guard !decisions.isEmpty else { return }
        var undoChanges: [UndoEntry.Change] = []
        undoChanges.reserveCapacity(decisions.count)
        for (decision, wasFavorite) in decisions {
            let previous = store.decision(for: decision.assetId)
            undoChanges.append(.init(assetId: decision.assetId, previous: previous, wasFavorite: wasFavorite))
            adjustCounters(removing: previous, adding: decision)
        }
        save { try store.write(decisions.map { ($0.0.assetId, $0.0) }) }

        for (decision, _) in decisions { sessionDecided.insert(decision.assetId) }
        decisionsVersion += 1

        undoStack.append(UndoEntry(changes: undoChanges, focusId: focusId))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
    }

    /// ⌘Z: повертає попередні рішення (або їх відсутність) і показує відповідний елемент.
    func undo() {
        guard let entry = undoStack.popLast() else { return }

        for change in entry.changes {
            adjustCounters(removing: store.decision(for: change.assetId), adding: change.previous)
            if change.wasFavorite == false {
                setFavorite(change.assetId, false)
            }
        }
        save { try store.write(entry.changes.map { ($0.assetId, $0.previous) }) }
        decisionsVersion += 1

        // Фото могло випасти з фільтра або зникнути з бібліотеки — тоді рішення все одно відкочено.
        if let position = positionById[entry.focusId] {
            index = position
        } else if index == nil {
            index = nextVisible(from: 0)
        }
        if isQueuePresented { loadQueueItems() }
        show()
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
            } catch {
                message = "Не вдалося змінити «обране»: \(error.localizedDescription)"
            }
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
    }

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

    /// B: відкрити серію. Типово залишається лише поточний кадр.
    func openSeries() {
        guard series.count >= 2, let current = currentAsset else { return }
        seriesItems = series.compactMap { position in
            asset(at: position).map { SeriesItem(id: $0.localIdentifier, asset: $0, decision: store.decision(for: $0.localIdentifier)) }
        }
        seriesKeep = [current.localIdentifier]
        isSeriesPresented = true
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

    /// →: наступний кадр без рішення. Якщо далі нічого — по колу до непереглянутих чи відкладених.
    func next() {
        guard !ids.isEmpty, let index else { return }
        if let p = (index + 1..<ids.count).first(where: isBrowsable) {
            self.index = p
        } else if let p = nextVisible(from: index + 1), p != index {
            self.index = p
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

    private func isVisible(_ position: Int) -> Bool {
        !hideReviewed || isUndecided(position) || isDeferred(position)
    }

    /// Спершу непереглянуті (від `start` по колу), потім відкладені.
    private func nextVisible(from start: Int) -> Int? {
        guard !ids.isEmpty else { return nil }
        let start = min(max(start, 0), ids.count)
        guard hideReviewed else { return start < ids.count ? start : nil }
        return scan(from: start, where: isUndecided) ?? scan(from: start, where: isDeferred)
    }

    private func scan(from start: Int, where test: (Int) -> Bool) -> Int? {
        for p in start..<ids.count where test(p) { return p }
        for p in 0..<start where test(p) { return p }
        return nil
    }

    private func hideReviewedChanged() {
        guard !isPreparing else { return }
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
                player.play()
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

    private func stopPlayback() {
        if let playbackRequestID { loader.cancel(playbackRequestID) }
        playbackRequestID = nil
        player?.pause()
        player = nil
        livePhoto = nil
        isPlaying = false
        isLoadingPlayback = false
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

    // MARK: - Завантаження зображення

    private func show() {
        stopPlayback()
        if let requestID { loader.cancel(requestID) }
        requestID = nil
        image = nil
        isDegraded = false
        cloudProgress = nil
        loadError = nil

        guard let index, let assets, let asset = asset(at: index) else {
            currentAsset = nil
            currentDecision = nil
            series = []
            refreshFilmstrip(around: nil)
            refreshInfo()
            loader.cacheWindow([])
            return
        }

        let id = asset.localIdentifier
        currentAsset = asset
        currentDecision = store.decision(for: id)
        series = detectSeries(around: index)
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
