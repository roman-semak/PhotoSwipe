import Photos

/// Єдине місце, яке змінює бібліотеку Photos: «обране», альбом «PhotoSwipe Trash» і пакетне видалення.
@MainActor
final class ChangeService {
    struct DeleteReport: Sendable {
        /// Елементи, які є в бібліотеці (видалено або були б видалені).
        let found: [String]
        /// Ідентифікатори, яких у бібліотеці вже немає (видалені деінде).
        let missing: [String]
        let dryRun: Bool
    }

    /// Ставить або знімає «обране». Елемент шукається за localIdentifier всередині транзакції,
    /// тож у неї передається лише рядок.
    func setFavorite(assetId: String, _ isFavorite: Bool) async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil).firstObject else {
                return
            }
            PHAssetChangeRequest(for: asset).isFavorite = isFavorite
        }
    }

    struct AlbumReport: Sendable {
        let albumId: String
        let count: Int
    }

    enum AlbumError: LocalizedError {
        case notCreated
        var errorDescription: String? { "Не вдалося створити альбом у Photos." }
    }

    /// Робить так, щоб альбом «PhotoSwipe Trash» містив рівно `wanted`.
    /// Альбом шукається за збереженим ідентифікатором (перейменування в Photos не заважає),
    /// а якщо його немає — створюється. `removeAssets` лише прибирає фото з альбому, НЕ видаляє його з бібліотеки.
    /// Ідентифікатори, яких уже немає в бібліотеці, пропускаються.
    func syncAlbum(albumId: String?, wanted: Set<String>) async throws -> AlbumReport {
        var album = albumId.flatMap {
            PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil).firstObject
        }
        if album == nil {
            var createdId: String?
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: AlbumSync.albumTitle)
                createdId = request.placeholderForCreatedAssetCollection.localIdentifier
            }
            album = createdId.flatMap {
                PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [$0], options: nil).firstObject
            }
        }
        guard let album else { throw AlbumError.notCreated }

        let contents = PHAsset.fetchAssets(in: album, options: nil)
        var current = Set<String>()
        for i in 0..<contents.count { current.insert(contents.object(at: i).localIdentifier) }

        let existing = PHAsset.fetchAssets(withLocalIdentifiers: Array(wanted), options: nil)
        var present = Set<String>()
        for i in 0..<existing.count { present.insert(existing.object(at: i).localIdentifier) }

        let (add, remove) = AlbumSync.diff(current: current, wanted: present)
        if !add.isEmpty || !remove.isEmpty {
            let albumId = album.localIdentifier
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumId], options: nil).firstObject,
                      let request = PHAssetCollectionChangeRequest(for: album) else { return }
                if !add.isEmpty {
                    request.addAssets(PHAsset.fetchAssets(withLocalIdentifiers: add, options: nil))
                }
                if !remove.isEmpty {
                    request.removeAssets(PHAsset.fetchAssets(withLocalIdentifiers: remove, options: nil))
                }
            }
        }
        return AlbumReport(albumId: album.localIdentifier, count: present.count)
    }

    /// Видаляє всю чергу ОДНИМ викликом performChanges: macOS показує одне системне підтвердження,
    /// елементи йдуть у Recently Deleted (30 днів на відновлення).
    /// Перед видаленням перевіряє, що ідентифікатори ще існують.
    /// `dryRun == true` — лише звіт, бібліотека не змінюється.
    /// Якщо користувач відмовився в системному діалозі, кидає PHPhotosError.userCancelled.
    func deleteAssets(ids: [String], dryRun: Bool) async throws -> DeleteReport {
        let existing = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var foundSet = Set<String>()
        for i in 0..<existing.count {
            foundSet.insert(existing.object(at: i).localIdentifier)
        }
        let found = ids.filter(foundSet.contains)
        let missing = ids.filter { !foundSet.contains($0) }
        let report = DeleteReport(found: found, missing: missing, dryRun: dryRun)

        guard !dryRun, !found.isEmpty else { return report }

        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: found, options: nil)
            PHAssetChangeRequest.deleteAssets(assets)
        }
        return report
    }
}
