import CoreGraphics
import Foundation
import os
import Photos
import Vision

/// Наскільки схожі два кадри за вмістом (Vision feature print): для серій поточного кадру
/// і для пошуку схожих по всій вибірці. Відбитки зберігаються на диску (prints.plist),
/// розпаковані тримаються в памʼяті (LRU).
actor SimilarityService {
    /// Відстань нижче цієї — кадри вважаються однією серією (бейдж серії під час перегляду).
    static let threshold: Float = 0.5
    static let cacheLimit = 600
    /// LRU чиститься не на кожне додавання, а коли перевищено ліміт на цю величину (амортизована O(1)).
    private static let evictionSlack = 200
    /// `flush()` без `force` пише на диск, лише коли назбиралось стільки нових відбитків…
    static let flushItemInterval = 2000
    /// …або минуло стільки секунд від попереднього запису.
    static let flushTimeInterval: TimeInterval = 60
    /// Збільшується, коли змінюється спосіб рахувати відбиток — тоді кеш перераховується.
    static let printVersion = 1

    private struct CacheFile: Codable {
        var version: Int
        var items: [String: Data]
    }

    private var stored: [String: Data]?
    private var dirty = false
    private var prints: [String: VNFeaturePrintObservation] = [:]
    /// Лічильник останнього доступу до розпакованого відбитка: що менший, то давніше.
    private var lastAccess: [String: Int] = [:]
    private var accessTick = 0
    private var unsavedCount = 0
    private var lastWrite = Date()
    private let log = Logger(subsystem: "local.photoswipe.PhotoSwipe", category: "similarity")

    /// Відстань між кадрами (0 — однакові). nil — не вдалося порахувати. Рахує відбиток, якщо його немає.
    func distance(_ a: PHAsset, _ b: PHAsset) async -> Float? {
        guard let pa = await featurePrint(for: a), let pb = await featurePrint(for: b) else { return nil }
        return Self.distance(pa, pb)
    }

    /// Відстань лише за вже порахованими відбитками (для пошуку по вибірці).
    func storedDistance(_ a: String, _ b: String) -> Float? {
        guard let pa = cachedPrint(a), let pb = cachedPrint(b) else { return nil }
        return Self.distance(pa, pb)
    }

    /// Відстані для всіх пар за один виклик актора: кожен відбиток розпаковується один раз
    /// (LRU на 600 записів при довільному доступі по всій бібліотеці постійно витіснявся б).
    /// Пари без відбитка в результат не потрапляють. Скасування перевіряється кожні 1024 пари;
    /// після нього результат неповний, і викликач має перевірити `Task.isCancelled`.
    func distances(_ pairs: [CrossMatch.Pair]) -> [CrossMatch.Pair: Float] {
        let stored = loadStored()
        var decoded: [String: VNFeaturePrintObservation] = [:]
        var missing = Set<String>()
        func observation(_ id: String) -> VNFeaturePrintObservation? {
            if let known = decoded[id] { return known }
            if missing.contains(id) { return nil }
            if let known = prints[id] { decoded[id] = known; return known }
            guard let data = stored[id],
                  let observation = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
            else { missing.insert(id); return nil }
            decoded[id] = observation
            return observation
        }
        var result: [CrossMatch.Pair: Float] = [:]
        result.reserveCapacity(pairs.count)
        for (k, pair) in pairs.enumerated() {
            if k % 1024 == 0, Task.isCancelled { break }
            guard let a = observation(pair.library), let b = observation(pair.folder),
                  let d = Self.distance(a, b) else { continue }
            result[pair] = d
        }
        return result
    }

    /// Групи копій за порогом (найсхожіше фото бібліотеки для кожного файлу) — `distances` + `CrossMatch.groups`.
    func bestMatches(_ pairs: [CrossMatch.Pair], threshold: Float) -> [CrossMatch.Group] {
        let d = distances(pairs)
        return CrossMatch.groups(pairs: pairs, threshold: threshold) { d[$0] }
    }

    func knownIds() -> Set<String> {
        Set(loadStored().keys)
    }

    /// Записує відбиток, порахований ззовні (`makePrint`).
    func store(_ id: String, _ data: Data) {
        _ = loadStored()
        stored?[id] = data
        dirty = true
        unsavedCount += 1
    }

    /// Записує кеш на диск, якщо щось змінилось. Запис переписує весь файл, тож без `force`
    /// він відбувається лише після `flushItemInterval` нових відбитків або `flushTimeInterval` секунд
    /// від попереднього запису; `force` (наприкінці аналізу) пише завжди.
    func flush(force: Bool = false) {
        guard dirty, let stored else { return }
        if !force, unsavedCount < Self.flushItemInterval,
           Date().timeIntervalSince(lastWrite) < Self.flushTimeInterval { return }
        guard let data = try? PropertyListEncoder.binary.encode(CacheFile(version: Self.printVersion, items: stored))
        else { return }
        dirty = false
        unsavedCount = 0
        lastWrite = Date()
        do {
            try data.write(to: Self.url, options: .atomic)
        } catch {
            log.error("prints save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Відбиток зображення в запакованому вигляді (для кешу). Виконується на потоці виклику.
    nonisolated static func makePrint(from image: CGImage) -> Data? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        request.imageCropAndScaleOption = .scaleFill
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: observation, requiringSecureCoding: true)
    }

    private static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Float? {
        var distance: Float = 0
        do {
            try a.computeDistance(&distance, to: b)
            return distance
        } catch {
            return nil
        }
    }

    private func featurePrint(for asset: PHAsset) async -> VNFeaturePrintObservation? {
        let id = asset.localIdentifier
        if let known = cachedPrint(id) { return known }
        guard let image = await ImageLoader.analysisImage(for: asset),
              let data = Self.makePrint(from: image) else { return nil }
        store(id, data)
        return cachedPrint(id)
    }

    private func cachedPrint(_ id: String) -> VNFeaturePrintObservation? {
        if let known = prints[id] {
            touch(id)
            return known
        }
        guard let data = loadStored()[id],
              let observation = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
        else { return nil }
        prints[id] = observation
        touch(id)
        if prints.count > Self.cacheLimit + Self.evictionSlack { evict() }
        return observation
    }

    private func touch(_ id: String) {
        accessTick += 1
        lastAccess[id] = accessTick
    }

    /// Лишає `cacheLimit` найсвіжіших за доступом відбитків.
    private func evict() {
        let stale = lastAccess.sorted { $0.value < $1.value }.prefix(max(prints.count - Self.cacheLimit, 0))
        for (id, _) in stale {
            prints[id] = nil
            lastAccess[id] = nil
        }
    }

    // MARK: - Кеш на диску

    private static var url: URL {
        DecisionStore.defaultURL().deletingLastPathComponent().appending(path: "prints.plist")
    }

    private func loadStored() -> [String: Data] {
        if let stored { return stored }
        let file = (try? Data(contentsOf: Self.url))
            .flatMap { try? PropertyListDecoder().decode(CacheFile.self, from: $0) }
        let loaded = file?.version == Self.printVersion ? file?.items ?? [:] : [:]
        stored = loaded
        return loaded
    }
}

private extension PropertyListEncoder {
    static var binary: PropertyListEncoder {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }
}
