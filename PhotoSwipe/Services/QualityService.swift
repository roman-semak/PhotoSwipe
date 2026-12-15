import CoreGraphics
import Foundation
import os
import Photos
import Vision

/// Оцінка якості фото (розмите, темне, пересвічене, невдалий кадр) на мініатюрах 512 px.
/// Рахується у фоні один раз і кешується на диску в quality.json. Відео не аналізуються.
@MainActor
final class QualityService {
    private struct CacheFile: Codable {
        var version: Int
        var items: [String: QualityMetrics]
    }

    /// Скільки фото аналізувати одночасно.
    static let concurrency = 4

    private var cache: [String: QualityMetrics]?
    private var savePending = false
    private let log = Logger(subsystem: "local.photoswipe.PhotoSwipe", category: "quality")

    func metrics(for id: String) -> QualityMetrics? {
        loadCache()[id]
    }

    /// Аналізує всі фото вибірки, яких ще немає в кеші. Скасування зберігає вже пораховане.
    func ensureAnalyzed(_ assets: PHFetchResult<PHAsset>, progress: @escaping @MainActor (Double) -> Void) async {
        let known = Set(loadCache().keys)
        let missing: [PHAsset] = await Task.detached(priority: .userInitiated) {
            var result: [PHAsset] = []
            for i in 0..<assets.count {
                let asset = assets.object(at: i)
                if asset.mediaType == .image, !known.contains(asset.localIdentifier) { result.append(asset) }
            }
            return result
        }.value
        guard !missing.isEmpty else { return }

        let started = ContinuousClock.now
        var done = 0
        await withTaskGroup(of: (String, QualityMetrics?).self) { group in
            var next = 0
            func addNext() {
                guard next < missing.count else { return }
                let asset = missing[next]
                next += 1
                group.addTask {
                    guard !Task.isCancelled, let image = await ImageLoader.analysisImage(for: asset) else {
                        return (asset.localIdentifier, nil)
                    }
                    return (asset.localIdentifier, await QualityAnalyzer.analyze(image))
                }
            }
            for _ in 0..<Self.concurrency { addNext() }
            for await (id, metrics) in group {
                if let metrics { cache?[id] = metrics }
                done += 1
                if done % 20 == 0 { progress(Double(done) / Double(missing.count)) }
                if done % 300 == 0 { save() }
                if Task.isCancelled { group.cancelAll() } else { addNext() }
            }
        }
        save()
        let ms = Int((ContinuousClock.now - started) / .milliseconds(1))
        log.info("quality: \(done, privacy: .public) analyzed in \(ms, privacy: .public) ms")
    }

    /// Аналіз одного фото (поточного), якщо його ще немає в кеші.
    func analyze(_ asset: PHAsset) async -> QualityMetrics? {
        guard asset.mediaType == .image else { return nil }
        let id = asset.localIdentifier
        if let known = metrics(for: id), known.faceCount != nil { return known }
        guard let image = await ImageLoader.analysisImage(for: asset) else { return nil }
        let metrics = await QualityAnalyzer.analyze(image)
        log.debug("quality \(id, privacy: .public): sharp \(metrics.sharpness, privacy: .public) luma \(metrics.meanLuma, privacy: .public) clip \(metrics.clippedHigh, privacy: .public) aes \(metrics.aesthetics ?? .nan, privacy: .public)")
        cache?[id] = metrics
        scheduleSave()
        return metrics
    }

    /// Записує оцінку, пораховану ззовні (наприклад, під час пошуку схожих: одне зображення на обидва аналізи).
    func store(_ id: String, _ metrics: QualityMetrics) {
        loadCache()
        cache?[id] = metrics
    }

    /// Записує кеш на диск зараз.
    func flush() {
        save()
    }

    // MARK: - Кеш на диску

    private static var url: URL {
        DecisionStore.defaultURL().deletingLastPathComponent().appending(path: "quality.json")
    }

    @discardableResult
    private func loadCache() -> [String: QualityMetrics] {
        if let cache { return cache }
        let file = (try? Data(contentsOf: Self.url)).flatMap { try? JSONDecoder().decode(CacheFile.self, from: $0) }
        let loaded = file?.version == QualityMetrics.algorithmVersion ? file?.items ?? [:] : [:]
        cache = loaded
        return loaded
    }

    /// Окремі аналізи поточного фото записуються пачкою, не частіше ніж раз на 5 с.
    private func scheduleSave() {
        guard !savePending else { return }
        savePending = true
        Task {
            try? await Task.sleep(for: .seconds(5))
            savePending = false
            save()
        }
    }

    private func save() {
        guard let cache,
              let data = try? JSONEncoder().encode(CacheFile(version: QualityMetrics.algorithmVersion, items: cache))
        else { return }
        let url = Self.url
        Task.detached(priority: .utility) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Обчислення метрик: різкість (дисперсія лапласіана), яскравість, пересвітка, естетика й обличчя (Vision).
enum QualityAnalyzer {
    static let side = 512

    static func analyze(_ image: CGImage) async -> QualityMetrics {
        var metrics = measure(image)
        measureFaces(image, into: &metrics)
        if #available(macOS 15.0, *) {
            if let observation = try? await CalculateImageAestheticsScoresRequest().perform(on: image) {
                metrics.aesthetics = Double(observation.overallScore)
                metrics.isUtility = observation.isUtility
            }
        }
        return metrics
    }

    /// Кількість облич і середня якість їх знімка (різкість, очі, вираз, світло).
    private static func measureFaces(_ image: CGImage, into metrics: inout QualityMetrics) {
        let request = VNDetectFaceCaptureQualityRequest()
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            // Скасований аналіз повториться, непридатне для Vision фото — ні.
            if !Task.isCancelled { metrics.faceCount = 0 }
            return
        }
        let faces = request.results ?? []
        let qualities = faces.compactMap(\.faceCaptureQuality)
        metrics.faceCount = faces.count
        metrics.faceQuality = qualities.isEmpty ? nil : Double(qualities.reduce(0, +)) / Double(qualities.count)
    }

    /// Яскравість і різкість на сірій копії не більше 512 px.
    static func measure(_ image: CGImage) -> QualityMetrics {
        let scale = min(1, Double(side) / Double(max(image.width, image.height, 1)))
        let w = max(3, Int(Double(image.width) * scale))
        let h = max(3, Int(Double(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return QualityMetrics(sharpness: 1000, meanLuma: 0.5, clippedHigh: 0) }

        return pixels.withUnsafeBufferPointer { p in
            var lumaSum = 0, clipped = 0
            for v in p {
                lumaSum += Int(v)
                if v >= 248 { clipped += 1 }
            }
            var sum = 0.0, sumSq = 0.0
            for y in 1..<(h - 1) {
                let row = y * w
                for x in 1..<(w - 1) {
                    let c = row + x
                    let lap = 4 * Int(p[c]) - Int(p[c - 1]) - Int(p[c + 1]) - Int(p[c - w]) - Int(p[c + w])
                    let d = Double(lap)
                    sum += d
                    sumSq += d * d
                }
            }
            let n = Double((w - 2) * (h - 2))
            let mean = sum / n
            return QualityMetrics(
                sharpness: max(0, sumSq / n - mean * mean),
                meanLuma: Double(lumaSum) / Double(w * h) / 255,
                clippedHigh: Double(clipped) / Double(w * h)
            )
        }
    }
}
