import Foundation
import Photos

/// Фільтр і порядок перегляду (бічна панель). Зберігається між запусками.
struct FilterState: Codable, Equatable, Sendable {
    enum MediaKind: String, Codable, CaseIterable, Sendable {
        case all, photos, videos, screenshots, livePhotos

        var title: String {
            switch self {
            case .all: "Усе"
            case .photos: "Тільки фото"
            case .videos: "Тільки відео"
            case .screenshots: "Тільки скріншоти"
            case .livePhotos: "Тільки Live Photos"
            }
        }
    }

    enum Period: Codable, Equatable, Hashable, Sendable {
        case any
        case year(Int)
        /// Включно з обома днями.
        case range(from: Date, to: Date)
    }

    enum Order: String, Codable, CaseIterable, Sendable {
        case oldestFirst, newestFirst, largestFirst

        var title: String {
            switch self {
            case .oldestFirst: "Від старих до нових"
            case .newestFirst: "Від нових до старих"
            case .largestFirst: "Від найбільших"
            }
        }
    }

    var kind: MediaKind = .all
    var period: Period = .any
    var order: Order = .oldestFirst

    /// Скріншоти й Live Photos беруться з системних смарт-альбомів (надійніше за бітові предикати).
    var smartAlbum: PHAssetCollectionSubtype? {
        switch kind {
        case .screenshots: .smartAlbumScreenshots
        case .livePhotos: .smartAlbumLivePhotos
        default: nil
        }
    }

    /// Предикат за типом і періодом, сортування за датою.
    /// Для «від найбільших» спершу нові — так рівні за розміром ідуть від нових.
    func fetchOptions(calendar: Calendar = .current) -> PHFetchOptions {
        var predicates: [NSPredicate] = []
        let image = PHAssetMediaType.image.rawValue
        let video = PHAssetMediaType.video.rawValue

        switch kind {
        case .all:
            predicates.append(NSPredicate(format: "mediaType == %d OR mediaType == %d", image, video))
        case .photos, .screenshots, .livePhotos:
            predicates.append(NSPredicate(format: "mediaType == %d", image))
        case .videos:
            predicates.append(NSPredicate(format: "mediaType == %d", video))
        }

        if let (start, end) = dateBounds(calendar: calendar) {
            predicates.append(NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                          start as NSDate, end as NSDate))
        }

        let options = PHFetchOptions()
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: order == .oldestFirst)]
        return options
    }

    /// Напіввідкритий інтервал [start, end).
    func dateBounds(calendar: Calendar = .current) -> (Date, Date)? {
        switch period {
        case .any:
            return nil
        case let .year(year):
            guard let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)),
                  let end = calendar.date(byAdding: .year, value: 1, to: start) else { return nil }
            return (start, end)
        case let .range(from, to):
            let start = calendar.startOfDay(for: min(from, to))
            guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(from, to))) else {
                return nil
            }
            return (start, end)
        }
    }

    /// Усі фото й відео від старих до нових — для спостереження за змінами й списку років.
    static func allMediaOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        return options
    }
}
