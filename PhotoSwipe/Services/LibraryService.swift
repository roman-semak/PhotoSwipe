import Foundation
import Observation
import os
import Photos

/// Доступ до бібліотеки Photos: статус дозволу, вибірка за фільтром, спостереження за змінами
/// (наприклад, фото видалили на iPhone) і кеш розмірів файлів для сортування «від найбільших».
/// Нічого не змінює в бібліотеці — це робить лише ChangeService.
@MainActor
@Observable
final class LibraryService {
    private(set) var status: PHAuthorizationStatus
    /// Лінива вибірка за поточним фільтром.
    private(set) var assets: PHFetchResult<PHAsset>?
    /// Збільшується, коли склад вибірки змінився (новий фільтр, елементи додано чи видалено).
    /// Зміна лише властивостей (наприклад, «обране») його не чіпає.
    private(set) var version = 0
    /// Роки, за які є фото, від нових до старих.
    private(set) var years: [Int] = []
    /// Альбоми користувача для фільтра «Альбом».
    private(set) var albums: [Album] = []

    typealias Album = AlbumMenu.Album

    /// Уся бібліотека (фото й відео), для статистики.
    @ObservationIgnored private(set) var allAssets: PHFetchResult<PHAsset>?
    @ObservationIgnored private var filter = FilterState()
    @ObservationIgnored private var observer: LibraryObserver?
    @ObservationIgnored private var pendingBump: Task<Void, Never>?
    @ObservationIgnored private var sizeCache: [String: Int64]?
    @ObservationIgnored private let log = Logger(subsystem: "local.photoswipe.PhotoSwipe", category: "library")

    init() {
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    var hasAccess: Bool { status == .authorized || status == .limited }

    /// Показує системний запит, якщо статус ще не визначено.
    func requestAccess() async {
        status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        reloadIfNeeded(statusChanged: true)
    }

    /// Перечитує статус (наприклад, після повернення з System Settings).
    /// Вибірку робить заново, лише якщо статус змінився або її ще немає.
    func refresh() {
        let newStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let changed = newStatus != status
        status = newStatus
        reloadIfNeeded(statusChanged: changed)
    }

    /// Робить вибірку заново (наприклад, після видалення черги).
    func reload() {
        reloadIfNeeded(statusChanged: true)
    }

    /// Новий фільтр: нова вибірка (якщо доступ уже є).
    func apply(_ filter: FilterState) {
        guard filter != self.filter else { return }
        self.filter = filter
        if hasAccess, assets != nil { fetch() }
    }

    private func reloadIfNeeded(statusChanged: Bool) {
        guard hasAccess else {
            assets = nil
            allAssets = nil
            years = []
            albums = []
            version += 1
            return
        }
        guard statusChanged || assets == nil else { return }
        registerObserver()
        fetch()
    }

    private func fetch() {
        let all = PHAsset.fetchAssets(with: FilterState.allMediaOptions())
        allAssets = all
        years = Self.years(in: all)
        albums = Self.userAlbums()
        assets = Self.fetch(filter)
        pendingBump?.cancel()
        version += 1
    }

    private static func fetch(_ filter: FilterState) -> PHFetchResult<PHAsset> {
        let options = filter.fetchOptions()
        if let albumId = filter.albumId {
            guard let album = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: [albumId], options: nil
            ).firstObject else {
                options.predicate = NSPredicate(value: false)
                return PHAsset.fetchAssets(with: options)
            }
            return PHAsset.fetchAssets(in: album, options: options)
        }
        if let subtype = filter.smartAlbum {
            guard let album = PHAssetCollection.fetchAssetCollections(
                with: .smartAlbum, subtype: subtype, options: nil
            ).firstObject else {
                // Альбому немає — порожня вибірка того ж типу.
                options.predicate = NSPredicate(value: false)
                return PHAsset.fetchAssets(with: options)
            }
            return PHAsset.fetchAssets(in: album, options: options)
        }
        return PHAsset.fetchAssets(with: options)
    }

    private static func userAlbums(editableOnly: Bool = false) -> [Album] {
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var result: [Album] = []
        collections.enumerateObjects { collection, _, _ in
            if editableOnly, !collection.canPerform(.addContent) { return }
            result.append(Album(id: collection.localIdentifier, title: collection.localizedTitle ?? "Без назви"))
        }
        return result.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Перечитує список альбомів (спостереження за бібліотекою нові альбоми не повідомляє).
    func reloadAlbums() {
        albums = Self.userAlbums()
    }

    /// Альбоми, куди можна додати фото. Читаються щоразу, щоб бачити створені в Photos.
    func editableAlbums() -> [Album] {
        reloadAlbums()
        return Self.userAlbums(editableOnly: true)
    }

    /// У яких альбомах користувача є це фото.
    func albumIds(containing assetId: String) -> Set<String> {
        guard let asset = Self.asset(assetId) else { return [] }
        var result: Set<String> = []
        PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil)
            .enumerateObjects { collection, _, _ in result.insert(collection.localIdentifier) }
        return result
    }

    /// Чинне «обране»: PHAsset, отриманий раніше, свого стану не оновлює.
    func isFavorite(_ assetId: String) -> Bool? {
        Self.asset(assetId)?.isFavorite
    }

    private static func asset(_ id: String) -> PHAsset? {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: options).firstObject
    }

    /// Рік і localIdentifier кожного елемента бібліотеки (для статистики за роками). Рахується у фоні.
    func yearsAndIds() async -> [(year: Int, id: String)] {
        guard let all = allAssets else { return [] }
        return await Task.detached(priority: .userInitiated) {
            let calendar = Calendar.current
            var result: [(year: Int, id: String)] = []
            result.reserveCapacity(all.count)
            for i in 0..<all.count {
                let asset = all.object(at: i)
                let year = asset.creationDate.map { calendar.component(.year, from: $0) } ?? 0
                result.append((year, asset.localIdentifier))
            }
            return result
        }.value
    }

    private static func years(in all: PHFetchResult<PHAsset>) -> [Int] {
        let calendar = Calendar.current
        let dates = [all.firstObject?.creationDate, all.lastObject?.creationDate].compactMap { $0 }
        guard let first = dates.min(), let last = dates.max() else { return [] }
        let a = calendar.component(.year, from: first)
        let b = calendar.component(.year, from: last)
        return Array((a...b).reversed())
    }

    // MARK: - Зміни ззовні (PHPhotoLibraryChangeObserver)

    private func registerObserver() {
        guard observer == nil else { return }
        let observer = LibraryObserver { [weak self] change in
            Task { @MainActor in self?.handle(change.value) }
        }
        PHPhotoLibrary.shared().register(observer)
        self.observer = observer
    }

    private func handle(_ change: PHChange) {
        var structural = false
        if let all = allAssets, let details = change.changeDetails(for: all) {
            allAssets = details.fetchResultAfterChanges
            structural = structural || Self.isStructural(details)
        }
        if let current = assets, let details = change.changeDetails(for: current) {
            // Свіжий результат одразу; перебудова моделі — лише якщо змінився склад.
            assets = details.fetchResultAfterChanges
            structural = structural || Self.isStructural(details)
        }
        guard structural else { return }

        if let allAssets { years = Self.years(in: allAssets) }
        // Синхронізація з iCloud приходить пачками: збираємо їх за пів секунди.
        pendingBump?.cancel()
        pendingBump = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            self.log.info("library changed, rebuilding")
            self.version += 1
        }
    }

    private static func isStructural(_ details: PHFetchResultChangeDetails<PHAsset>) -> Bool {
        !details.hasIncrementalChanges
            || details.hasMoves
            || !(details.removedIndexes?.isEmpty ?? true)
            || !(details.insertedIndexes?.isEmpty ?? true)
    }

    // MARK: - Розміри файлів

    /// Розмір кожного елемента вибірки (за її індексом). Рахується у фоні один раз і кешується на диску.
    /// "fileSize" — неофіційний ключ PHAssetResource; точність не гарантована, для сортування достатньо.
    func fileSizes(
        for assets: PHFetchResult<PHAsset>,
        progress: @escaping @MainActor (Double) -> Void
    ) async -> [Int64] {
        let cache = loadSizeCache()
        let started = ContinuousClock.now
        let (sizes, fresh) = await Task.detached(priority: .userInitiated) { () -> ([Int64], [String: Int64]) in
            let n = assets.count
            var sizes: [Int64] = []
            sizes.reserveCapacity(n)
            var fresh: [String: Int64] = [:]
            for i in 0..<n {
                let asset = assets.object(at: i)
                let id = asset.localIdentifier
                if let size = cache[id] {
                    sizes.append(size)
                } else {
                    let size = Self.fileSize(of: asset)
                    fresh[id] = size
                    sizes.append(size)
                }
                if i % 250 == 0, n > 0 {
                    await progress(Double(i) / Double(n))
                }
            }
            return (sizes, fresh)
        }.value

        if !fresh.isEmpty {
            sizeCache = cache.merging(fresh) { _, new in new }
            saveSizeCache()
            let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
            log.info("sizes: \(fresh.count, privacy: .public) computed in \(ms, privacy: .public) ms")
        }
        return sizes
    }

    /// Розмір одного елемента; Live Photo = фото + відео, тож сумуються всі ресурси.
    nonisolated static func fileSize(of asset: PHAsset) -> Int64 {
        PHAssetResource.assetResources(for: asset).reduce(0) { sum, resource in
            sum + ((resource.value(forKey: "fileSize") as? NSNumber)?.int64Value ?? 0)
        }
    }

    private static var sizeCacheURL: URL {
        DecisionStore.defaultURL().deletingLastPathComponent().appending(path: "sizes.json")
    }

    private func loadSizeCache() -> [String: Int64] {
        if let sizeCache { return sizeCache }
        let loaded = (try? Data(contentsOf: Self.sizeCacheURL))
            .flatMap { try? JSONDecoder().decode([String: Int64].self, from: $0) } ?? [:]
        sizeCache = loaded
        return loaded
    }

    private func saveSizeCache() {
        guard let sizeCache, let data = try? JSONEncoder().encode(sizeCache) else { return }
        let url = Self.sizeCacheURL
        Task.detached(priority: .utility) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Отримує зміни бібліотеки на фоновому потоці й передає їх далі.
private final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, Sendable {
    struct Box: @unchecked Sendable { let value: PHChange }

    private let handler: @Sendable (Box) -> Void

    init(handler: @escaping @Sendable (Box) -> Void) {
        self.handler = handler
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        handler(Box(value: changeInstance))
    }
}
