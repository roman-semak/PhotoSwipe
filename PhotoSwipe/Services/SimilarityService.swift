import CoreGraphics
import Photos
import Vision

/// Наскільки схожі два кадри за вмістом (Vision feature print), щоб знаходити серії,
/// зняті з проміжком більшим за кілька секунд. Відбитки тримаються в памʼяті (LRU).
actor SimilarityService {
    /// Відстань нижче цієї — кадри вважаються однією серією.
    static let threshold: Float = 0.5
    static let cacheLimit = 600

    private var prints: [String: VNFeaturePrintObservation] = [:]
    private var recent: [String] = []

    /// Відстань між кадрами (0 — однакові). nil — не вдалося порахувати.
    func distance(_ a: PHAsset, _ b: PHAsset) async -> Float? {
        guard let pa = await featurePrint(for: a), let pb = await featurePrint(for: b) else { return nil }
        var distance: Float = 0
        do {
            try pa.computeDistance(&distance, to: pb)
            return distance
        } catch {
            return nil
        }
    }

    private func featurePrint(for asset: PHAsset) async -> VNFeaturePrintObservation? {
        let id = asset.localIdentifier
        if let known = prints[id] {
            touch(id)
            return known
        }
        guard let image = await ImageLoader.analysisImage(for: asset, side: 360) else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        request.imageCropAndScaleOption = .scaleFill
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first else { return nil }
        prints[id] = observation
        touch(id)
        if recent.count > Self.cacheLimit {
            let evicted = recent.removeFirst()
            prints[evicted] = nil
        }
        return observation
    }

    private func touch(_ id: String) {
        if let i = recent.lastIndex(of: id) { recent.remove(at: i) }
        recent.append(id)
    }
}
