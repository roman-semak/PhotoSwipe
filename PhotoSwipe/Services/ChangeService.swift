import Photos

/// Єдине місце, яке змінює бібліотеку Photos: «обране» і пакетне видалення.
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
        try await PHPhotoLibrary.shared().performChanges {
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil).firstObject else {
                return
            }
            PHAssetChangeRequest(for: asset).isFavorite = isFavorite
        }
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

        try await PHPhotoLibrary.shared().performChanges {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: found, options: nil)
            PHAssetChangeRequest.deleteAssets(assets)
        }
        return report
    }
}
