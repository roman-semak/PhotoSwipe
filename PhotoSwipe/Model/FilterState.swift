import Foundation
import Photos

/// Фільтр і порядок перегляду (бічна панель). Зберігається між запусками.
struct FilterState: Codable, Equatable, Sendable {
    enum MediaKind: String, Codable, CaseIterable, Sendable {
        case all, photos, videos, screenshots, livePhotos, selfies, panoramas, bursts, slomo, hidden

        var title: String {
            switch self {
            case .all: "Усе"
            case .photos: "Тільки фото"
            case .videos: "Тільки відео"
            case .screenshots: "Тільки скріншоти"
            case .livePhotos: "Тільки Live Photos"
            case .selfies: "Селфі"
            case .panoramas: "Панорами"
            case .bursts: "Серії Burst"
            case .slomo: "Сповільнені відео"
            case .hidden: "Приховані"
            }
        }

        var isVideoOnly: Bool { self == .videos || self == .slomo }

        /// Невідомий тип (з новішої версії) читається як «усе».
        init(from decoder: Decoder) throws {
            self = MediaKind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .all
        }
    }

    enum Period: Codable, Equatable, Hashable, Sendable {
        case any
        case year(Int)
        /// Включно з обома днями.
        case range(from: Date, to: Date)
    }

    enum Order: String, Codable, CaseIterable, Sendable {
        case oldestFirst, newestFirst, largestFirst, junkFirst

        var title: String {
            switch self {
            case .oldestFirst: "Від старих до нових"
            case .newestFirst: "Від нових до старих"
            case .largestFirst: "Від найбільших"
            case .junkFirst: "Спершу ймовірне сміття"
            }
        }

        init(from decoder: Decoder) throws {
            self = Order(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .oldestFirst
        }
    }

    /// Відбір за вже прийнятим рішенням: щоб перевірити себе перед видаленням.
    enum DecisionFilter: String, Codable, CaseIterable, Sendable {
        case all, queued, deferred, favorite, kept, reviewed

        var title: String {
            switch self {
            case .all: "Усі"
            case .queued: "У черзі"
            case .deferred: "Відкладені"
            case .favorite: "Обране"
            case .kept: "Залишені"
            case .reviewed: "Усі оцінені"
            }
        }

        func matches(_ kind: Decision.Kind?) -> Bool {
            switch self {
            case .all: true
            case .queued: kind == .delete
            case .deferred: kind == .skip
            case .favorite: kind == .favorite
            case .kept: kind == .keep
            case .reviewed: kind != nil && kind != .skip
            }
        }

        init(from decoder: Decoder) throws {
            self = DecisionFilter(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .all
        }
    }

    enum QualityFilter: String, Codable, CaseIterable, Sendable {
        case any, suspicious

        var title: String {
            switch self {
            case .any: "Будь-яка"
            case .suspicious: "Лише ймовірне сміття"
            }
        }

        init(from decoder: Decoder) throws {
            self = QualityFilter(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .any
        }
    }

    var kind: MediaKind = .all
    var period: Period = .any
    var order: Order = .oldestFirst
    /// Не менше за цей розмір (байти); nil — будь-який. Рахується з кешу розмірів.
    var minBytes: Int64?
    /// Не коротше за цю тривалість (секунди); nil — будь-яка. Фото мають тривалість 0, тож відпадають.
    var minDuration: Double?
    var decision: DecisionFilter = .all
    /// localIdentifier альбому користувача; nil — уся бібліотека.
    var albumId: String?
    var quality: QualityFilter = .any

    static let minBytesPresets: [Int64] = [10, 50, 100, 500, 1000].map { Int64($0) * 1_000_000 }
    static let minDurationPresets: [Double] = [30, 60, 180, 600]

    /// Чи потрібні розміри файлів, щоб побудувати список.
    var needsSizes: Bool { order == .largestFirst || minBytes != nil }

    /// Чи потрібен аналіз якості (різкість, експозиція), щоб побудувати список.
    var needsQuality: Bool { order == .junkFirst || quality == .suspicious }

    /// Короткий опис для підтверджень: «Тільки скріншоти · 2019».
    var summary: String {
        var parts = [kind.title]
        switch period {
        case .any: break
        case let .year(y): parts.append(String(y))
        case let .range(from, to):
            parts.append("\(from.formatted(date: .abbreviated, time: .omitted)) – \(to.formatted(date: .abbreviated, time: .omitted))")
        }
        if let minBytes { parts.append("від \(minBytes.formatted(.byteCount(style: .file)))") }
        if let minDuration { parts.append("від \(Self.formatDuration(minDuration))") }
        if decision != .all { parts.append(decision.title.lowercased()) }
        if quality == .suspicious { parts.append("ймовірне сміття") }
        return parts.joined(separator: " · ")
    }

    static func formatDuration(_ seconds: Double) -> String {
        seconds < 60 ? "\(Int(seconds)) с" : "\(Int(seconds / 60)) хв"
    }

    /// Спеціальні типи беруться з системних смарт-альбомів (надійніше за бітові предикати).
    var smartAlbum: PHAssetCollectionSubtype? {
        switch kind {
        case .screenshots: .smartAlbumScreenshots
        case .livePhotos: .smartAlbumLivePhotos
        case .selfies: .smartAlbumSelfPortraits
        case .panoramas: .smartAlbumPanoramas
        case .bursts: .smartAlbumBursts
        case .slomo: .smartAlbumSlomoVideos
        case .hidden: .smartAlbumAllHidden
        case .all, .photos, .videos: nil
        }
    }

    /// Підтип для відбору всередині альбому користувача (там смарт-альбом не підходить).
    /// Для селфі, Burst і прихованих такого підтипу немає — в альбомі вони показуються всі.
    var subtypeMask: PHAssetMediaSubtype? {
        switch kind {
        case .screenshots: .photoScreenshot
        case .livePhotos: .photoLive
        case .panoramas: .photoPanorama
        case .slomo: .videoHighFrameRate
        default: nil
        }
    }

    /// Предикат за типом і періодом, сортування за датою.
    /// Для «від найбільших» і «спершу сміття» спершу нові — так рівні йдуть від нових.
    func fetchOptions(calendar: Calendar = .current) -> PHFetchOptions {
        var predicates: [NSPredicate] = []
        let image = PHAssetMediaType.image.rawValue
        let video = PHAssetMediaType.video.rawValue

        switch kind {
        case .all, .hidden:
            predicates.append(NSPredicate(format: "mediaType == %d OR mediaType == %d", image, video))
        case .photos, .screenshots, .livePhotos, .selfies, .panoramas, .bursts:
            predicates.append(NSPredicate(format: "mediaType == %d", image))
        case .videos, .slomo:
            predicates.append(NSPredicate(format: "mediaType == %d", video))
        }

        if albumId != nil, let mask = subtypeMask {
            predicates.append(NSPredicate(format: "(mediaSubtypes & %d) != 0", mask.rawValue))
        }

        if let minDuration {
            predicates.append(NSPredicate(format: "duration >= %f", minDuration))
        }

        if let (start, end) = dateBounds(calendar: calendar) {
            predicates.append(NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                          start as NSDate, end as NSDate))
        }

        let options = PHFetchOptions()
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: order == .oldestFirst)]
        options.includeAllBurstAssets = kind == .bursts
        options.includeHiddenAssets = kind == .hidden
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

    /// Усі фото й відео від старих до нових — для спостереження за змінами, списку років і статистики.
    static func allMediaOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d",
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        return options
    }
}

extension FilterState {
    /// Поля, яких немає в старому збереженому фільтрі, отримують типові значення.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(MediaKind.self, forKey: .kind) ?? .all
        period = (try? c.decodeIfPresent(Period.self, forKey: .period)) ?? .any
        order = try c.decodeIfPresent(Order.self, forKey: .order) ?? .oldestFirst
        minBytes = try c.decodeIfPresent(Int64.self, forKey: .minBytes)
        minDuration = try c.decodeIfPresent(Double.self, forKey: .minDuration)
        decision = try c.decodeIfPresent(DecisionFilter.self, forKey: .decision) ?? .all
        albumId = try c.decodeIfPresent(String.self, forKey: .albumId)
        quality = try c.decodeIfPresent(QualityFilter.self, forKey: .quality) ?? .any
    }
}
