import AppKit
import AVFoundation
import CoreLocation
import Observation
import os
import Photos

/// Стан перегляду: поточний елемент, рішення, лічильники, undo, черга, фільтр,
/// відтворення відео й Live Photo і передзавантаження.
@MainActor
@Observable
final class ReviewModel {
    /// Скільки елементів тримати в кеші попереду й позаду поточного.
    static let preloadAhead = 10
    static let preloadBehind = 3
    static let undoLimit = 500
    private static let filterDefaultsKey = "filter"

    private struct UndoEntry {
        let assetId: String
        /// Рішення, яке було до цього (nil — не було).
        let previous: Decision?
        /// Чи було фото в обраному до натискання ↑ (nil — «обране» не змінювалось).
        let wasFavorite: Bool?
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

    // Знімок вибірки, з яким узгоджені order/ids. Міняється разом з ними в rebuild().
    @ObservationIgnored private var assets: PHFetchResult<PHAsset>?
    /// Позиція показу → індекс у вибірці (для «від найбільших» порядок інший, ніж у PhotoKit).
    @ObservationIgnored private var order: [Int] = []
    /// Позиція показу → localIdentifier.
    @ObservationIgnored private var ids: [String] = []
    @ObservationIgnored private var positionById: [String: Int] = [:]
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

    private(set) var reviewedCount = 0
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
            apply(assets: nil, order: [], ids: [])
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
        if targetFilter.order == .largestFirst {
            let sizes = await library.fileSizes(for: fresh) { [weak self] progress in
                guard let self, self.isPreparing else { return }
                self.preparingText = "Рахую розміри… \(Int(progress * 100))%"
            }
            guard !Task.isCancelled, sizes.count == freshIds.count else { return }
            freshOrder.sort { a, b in sizes[a] != sizes[b] ? sizes[a] > sizes[b] : a < b }
        }

        let previousId = filterChanged ? nil : currentAsset?.localIdentifier
        let previousPosition = filterChanged ? nil : index

        apply(assets: fresh, order: freshOrder, ids: freshOrder.map { freshIds[$0] })
        refreshQueue()
        builtFilter = targetFilter

        if let previousId, let position = positionById[previousId], isVisible(position) {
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

    private func apply(assets: PHFetchResult<PHAsset>?, order: [Int], ids: [String]) {
        self.assets = assets
        self.order = order
        self.ids = ids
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

    // MARK: - Рішення

    func decide(_ kind: Decision.Kind) {
        guard let index, let asset = currentAsset else { return }
        let id = ids[index]
        let previous = store.decision(for: id)

        var wasFavorite: Bool?
        if kind == .favorite {
            wasFavorite = asset.isFavorite
            if !asset.isFavorite { setFavorite(id, true) }
        }

        let decision = Decision(
            assetId: id, kind: kind, decidedAt: .now,
            bytes: kind == .delete ? LibraryService.fileSize(of: asset) : nil
        )
        save { try store.set(decision) }
        adjustCounters(removing: previous, adding: decision)

        undoStack.append(UndoEntry(assetId: id, previous: previous, wasFavorite: wasFavorite))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }

        self.index = nextVisible(from: index + 1)
        show()
    }

    /// ⌘Z: повертає попереднє рішення (або його відсутність) і показує той самий елемент.
    func undo() {
        guard let entry = undoStack.popLast() else { return }
        let current = store.decision(for: entry.assetId)

        save {
            if let previous = entry.previous {
                try store.set(previous)
            } else {
                try store.clear(entry.assetId)
            }
        }
        adjustCounters(removing: current, adding: entry.previous)

        if entry.wasFavorite == false {
            setFavorite(entry.assetId, false)
        }

        // Фото могло випасти з фільтра або зникнути з бібліотеки — тоді рішення все одно відкочено.
        if let position = positionById[entry.assetId] {
            index = position
        }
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
        adjustCounters(removing: previous, adding: keep)
        queueItems.removeAll { $0.id == id }
        if currentAsset?.localIdentifier == id { currentDecision = keep }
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

    /// «Переглянуто» — у межах поточного фільтра; черга — уся бібліотека.
    private func recomputeCounters() {
        reviewedCount = ids.reduce(0) { $0 + (store.decision(for: $1) == nil ? 0 : 1) }
        queueCount = queued.count
        queueBytes = queued.values.reduce(0, +)
    }

    private func adjustCounters(removing old: Decision?, adding new: Decision?) {
        if let old {
            if positionById[old.assetId] != nil { reviewedCount -= 1 }
            if old.kind == .delete, let bytes = queued.removeValue(forKey: old.assetId) {
                queueCount -= 1
                queueBytes -= bytes
            }
        }
        if let new {
            if positionById[new.assetId] != nil { reviewedCount += 1 }
            if new.kind == .delete, queued[new.assetId] == nil {
                queued[new.assetId] = new.bytes ?? 0
                queueCount += 1
                queueBytes += new.bytes ?? 0
            }
        }
    }

    // MARK: - Навігація

    private func isVisible(_ position: Int) -> Bool {
        !hideReviewed || store.decision(for: ids[position]) == nil
    }

    private func nextVisible(from start: Int) -> Int? {
        var i = max(start, 0)
        while i < ids.count {
            if isVisible(i) { return i }
            i += 1
        }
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
            index = undoStack.last.flatMap { positionById[$0.assetId] } ?? 0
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

        guard let index, let assets, index < order.count, order[index] < assets.count else {
            currentAsset = nil
            currentDecision = nil
            refreshInfo()
            loader.cacheWindow([])
            return
        }

        let asset = assets.object(at: order[index])
        let id = asset.localIdentifier
        currentAsset = asset
        currentDecision = store.decision(for: id)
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
        var positions = [index]
        var i = index + 1
        while positions.count <= Self.preloadAhead, let next = nextVisible(from: i) {
            positions.append(next)
            i = next + 1
        }
        positions += undoStack.suffix(Self.preloadBehind).compactMap { positionById[$0.assetId] }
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
