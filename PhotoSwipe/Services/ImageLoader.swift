import AppKit
import AVFoundation
import Photos

/// Завантаження зображень під екран через PHCachingImageManager.
/// Ніколи не запитує оригінал: лише версію до 2560 px по довшій стороні.
@MainActor
final class ImageLoader {
    struct Delivery {
        let image: NSImage
        /// true — швидке превʼю низької якості, якісна версія ще в дорозі.
        let isDegraded: Bool
        let isInCloud: Bool
    }

    enum LoadError: Error {
        case failed(String)
    }

    static let targetSize = CGSize(width: 2560, height: 2560)

    private let manager = PHCachingImageManager()
    /// Елементи, які зараз тримаються в кеші, за localIdentifier.
    private var cached: [String: PHAsset] = [:]

    init() {
        manager.allowsCachingHighQualityImages = true
    }

    /// Ті самі параметри для кешу й запитів — інакше PhotoKit не бере з кешу.
    private static func makeOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isNetworkAccessAllowed = true
        options.resizeMode = .fast
        options.version = .current
        return options
    }

    /// Тримає в кеші саме ці елементи: нові починає вантажити (зокрема з iCloud), зайві відпускає.
    func cacheWindow(_ assets: [PHAsset]) {
        let wanted = Set(assets.map(\.localIdentifier))
        let toStop = cached.filter { !wanted.contains($0.key) }.map(\.value)
        let toStart = assets.filter { cached[$0.localIdentifier] == nil }
        let options = Self.makeOptions()

        if !toStop.isEmpty {
            manager.stopCachingImages(for: toStop, targetSize: Self.targetSize,
                                      contentMode: .aspectFit, options: options)
        }
        if !toStart.isEmpty {
            manager.startCachingImages(for: toStart, targetSize: Self.targetSize,
                                       contentMode: .aspectFit, options: options)
        }
        cached = Dictionary(assets.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Запит зображення. `onDelivery` може спрацювати кілька разів: спершу превʼю, потім якісна версія.
    /// `onProgress` — прогрес завантаження з iCloud (0…1). Обидва колбеки виконуються на головному потоці.
    @discardableResult
    func request(
        _ asset: PHAsset,
        onProgress: @escaping @MainActor (Double) -> Void,
        onDelivery: @escaping @MainActor (Result<Delivery, LoadError>) -> Void
    ) -> PHImageRequestID {
        let options = Self.makeOptions()
        options.progressHandler = { progress, _, _, _ in
            Task { @MainActor in onProgress(progress) }
        }

        return manager.requestImage(
            for: asset, targetSize: Self.targetSize, contentMode: .aspectFit, options: options
        ) { image, info in
            let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            if cancelled { return }
            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            let isInCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
            let errorText = (info?[PHImageErrorKey] as? NSError)?.localizedDescription

            let outcome: SendableResult
            if let image {
                outcome = .success(Unchecked(value: image), isDegraded: isDegraded, isInCloud: isInCloud)
            } else {
                outcome = .failure(errorText ?? "Не вдалося завантажити зображення")
            }
            Self.onMain {
                switch outcome {
                case let .success(box, isDegraded, isInCloud):
                    onDelivery(.success(Delivery(image: box.value, isDegraded: isDegraded, isInCloud: isInCloud)))
                case let .failure(text):
                    onDelivery(.failure(.failed(text)))
                }
            }
        }
    }

    func cancel(_ id: PHImageRequestID) {
        manager.cancelImageRequest(id)
    }

    // MARK: - Відео й Live Photo

    /// Відео для відтворення (з iCloud, якщо треба). nil — не вдалося.
    @discardableResult
    func requestPlayerItem(
        _ asset: PHAsset,
        onItem: @escaping @MainActor (AVPlayerItem?) -> Void
    ) -> PHImageRequestID {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        return manager.requestPlayerItem(forVideo: asset, options: options) { item, _ in
            let box = Unchecked(value: item)
            Self.onMain { onItem(box.value) }
        }
    }

    /// Live Photo під розмір екрана (з iCloud, якщо треба). nil — не вдалося.
    @discardableResult
    func requestLivePhoto(
        _ asset: PHAsset,
        onLivePhoto: @escaping @MainActor (PHLivePhoto?) -> Void
    ) -> PHImageRequestID {
        let options = PHLivePhotoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        return manager.requestLivePhoto(
            for: asset, targetSize: Self.targetSize, contentMode: .aspectFit, options: options
        ) { livePhoto, info in
            if (info?[PHImageCancelledKey] as? Bool) == true { return }
            let box = Unchecked(value: livePhoto)
            Self.onMain { onLivePhoto(box.value) }
        }
    }

    // MARK: - Мініатюри (екран черги)

    private let thumbnails = PHCachingImageManager()

    @discardableResult
    func requestThumbnail(
        _ asset: PHAsset, side: CGFloat,
        onImage: @escaping @MainActor (NSImage) -> Void
    ) -> PHImageRequestID {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isNetworkAccessAllowed = true
        options.resizeMode = .fast
        return thumbnails.requestImage(
            for: asset, targetSize: CGSize(width: side, height: side),
            contentMode: .aspectFill, options: options
        ) { image, _ in
            guard let image else { return }
            let box = Unchecked(value: image)
            Self.onMain { onImage(box.value) }
        }
    }

    func cancelThumbnail(_ id: PHImageRequestID) {
        thumbnails.cancelImageRequest(id)
    }

    // MARK: - Перенесення результату на головний потік

    /// NSImage, AVPlayerItem, PHLivePhoto не Sendable; після отримання від PhotoKit
    /// ми лише передаємо їх на головний потік і більше ніде не чіпаємо.
    private struct Unchecked<T>: @unchecked Sendable {
        let value: T
    }

    private enum SendableResult: Sendable {
        case success(Unchecked<NSImage>, isDegraded: Bool, isInCloud: Bool)
        case failure(String)
    }

    /// Виконує одразу, якщо вже на головному потоці (щоб зберегти порядок превʼю → якісна версія).
    nonisolated private static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(work) }
        }
    }
}
