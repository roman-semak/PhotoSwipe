import Foundation

/// Пошук копій між бібліотекою Photos і папкою (як порівняння двох джерел у PhotoSweeper).
/// Чиста логіка без Photos і файлової системи: на вході дати й ідентифікатори, на виході пари й групи.
enum CrossMatch {
    /// Наскільки точна дата файлу з папки.
    enum DatePrecision: Sendable, Equatable {
        /// EXIF-дата зі зміщенням часового поясу: абсолютний час, як у Photos.
        case absolute
        /// EXIF-дата без поясу: місцевий час зйомки, від абсолютного відрізняється на ціле число півгодин.
        case localNoZone
        /// Дата з файлової системи (EXIF немає): могла змінитися під час копіювання.
        case approximate
    }

    /// Фото бібліотеки: дата завжди абсолютна (PHAsset.creationDate).
    struct LibraryEntry: Sendable, Equatable {
        var id: String
        var date: Date
        /// Нормалізоване співвідношення сторін (`aspectRatio`); nil — невідоме, пара не відсікається.
        var aspect: Double? = nil
    }

    struct FolderEntry: Sendable, Equatable {
        var id: String
        var date: Date
        var precision: DatePrecision
        /// Нормалізоване співвідношення сторін (`aspectRatio`); nil — невідоме, пара не відсікається.
        var aspect: Double? = nil
    }

    struct Pair: Hashable, Sendable {
        var library: String
        var folder: String
    }

    /// Фото бібліотеки і всі файли папки, для яких воно найсхожіше.
    struct Group: Equatable, Sendable {
        var library: String
        var folder: [String]
    }

    /// Який бік лишати, коли копії однаково хороші або коли користувач так вирішив.
    enum SidePriority: String, Codable, CaseIterable, Sendable {
        case none, library, folder

        var title: String {
            switch self {
            case .none: "Найкращу копію"
            case .library: "Копію в Photos"
            case .folder: "Копію в папці"
            }
        }

        init(from decoder: Decoder) throws {
            self = SidePriority(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .none
        }
    }

    /// Допуск для абсолютних дат: годинник камери й імпорт можуть розходитися на секунди.
    static let absoluteTolerance: TimeInterval = 120
    /// Найбільше зміщення часового поясу (UTC−12 … UTC+14).
    static let zoneTolerance: TimeInterval = 14 * 3600
    /// Крок часових поясів: деякі пояси зміщені на пів години.
    static let zoneStep: TimeInterval = 1800
    /// Дата з файлової системи може бути датою копіювання в той самий день або сусідній.
    static let approximateTolerance: TimeInterval = 86400

    /// Допустима відносна різниця співвідношень сторін: копія може бути трохи перемасштабована
    /// чи округлена, але 4:3 і 16:9 — вже різні кадри.
    static let aspectTolerance = 0.02
    /// Скільки найближчих за часом кандидатів лишати на файл. Без обмеження файл з «приблизною» датою
    /// (±доба) у великій бібліотеці дає сотні пар, а мільйони пар — це пам'ять і години порівнянь.
    /// Справжня копія майже завжди найближча за часом, тож хвіст вікна відкидається без втрат.
    static let maxCandidatesPerFile = 300

    /// Співвідношення довшої сторони до коротшої. Не залежить від орієнтації, тож EXIF-поворот
    /// (його ігнорують `pixelWidth/Height` файлів) не має значення. nil — розмірів немає.
    static func aspectRatio(width: Int, height: Int) -> Double? {
        guard width > 0, height > 0 else { return nil }
        return Double(max(width, height)) / Double(min(width, height))
    }

    /// Чи сумісні співвідношення сторін. Якщо хоч одне невідоме — так.
    static func aspectsMatch(_ a: Double?, _ b: Double?) -> Bool {
        guard let a, let b else { return true }
        return abs(a - b) <= aspectTolerance * max(a, b)
    }

    static func window(for precision: DatePrecision) -> TimeInterval {
        switch precision {
        case .absolute: absoluteTolerance
        case .localNoZone: zoneTolerance + absoluteTolerance
        case .approximate: approximateTolerance
        }
    }

    /// Чи можуть фото бібліотеки й файл бути одним кадром, судячи з дат.
    static func datesMatch(library: Date, folder: Date, precision: DatePrecision) -> Bool {
        let diff = folder.timeIntervalSince(library)
        guard abs(diff) <= window(for: precision) else { return false }
        guard precision == .localNoZone else { return true }
        // Різниця має бути зсувом часового поясу: близько до цілого числа півгодин.
        let remainder = abs(diff).truncatingRemainder(dividingBy: zoneStep)
        return min(remainder, zoneStep - remainder) <= absoluteTolerance
    }

    /// Пари-кандидати за датою і співвідношенням сторін. Бібліотека сортується, для кожного файлу —
    /// бінарний пошук початку вікна, тож без перебору всіх пар N×M. `maxCandidatesPerFile` лишає
    /// для файлу найближчі за часом пари (nil — без обмеження); порядок результату — за датою бібліотеки.
    static func candidatePairs(
        library: [LibraryEntry], folder: [FolderEntry], maxCandidatesPerFile: Int? = CrossMatch.maxCandidatesPerFile
    ) -> [Pair] {
        let sorted = library.sorted { $0.date < $1.date }
        var result: [Pair] = []
        var hits: [(index: Int, gap: TimeInterval)] = []
        for file in folder {
            let w = window(for: file.precision)
            var i = lowerBound(sorted, file.date.addingTimeInterval(-w))
            let end = file.date.addingTimeInterval(w)
            hits.removeAll(keepingCapacity: true)
            while i < sorted.count, sorted[i].date <= end {
                if aspectsMatch(sorted[i].aspect, file.aspect),
                   datesMatch(library: sorted[i].date, folder: file.date, precision: file.precision) {
                    hits.append((i, abs(sorted[i].date.timeIntervalSince(file.date))))
                }
                i += 1
            }
            if let cap = maxCandidatesPerFile, hits.count > cap {
                // За однакової відстані — ранішій позиції, щоб результат був стабільним.
                hits.sort { $0.gap != $1.gap ? $0.gap < $1.gap : $0.index < $1.index }
                hits.removeSubrange(max(cap, 0)...)
                hits.sort { $0.index < $1.index }
            }
            for hit in hits { result.append(Pair(library: sorted[hit.index].id, folder: file.id)) }
        }
        return result
    }

    /// Групи: кожен файл приєднується до найсхожішого фото бібліотеки, якщо відстань нижче порогу.
    /// `distance` — відстань Vision feature print (nil — невідома, пара не рахується).
    /// Порядок груп і файлів у них — за першою появою в `pairs`.
    static func groups(pairs: [Pair], threshold: Float, distance: (Pair) -> Float?) -> [Group] {
        var best: [String: (library: String, distance: Float)] = [:]
        var fileOrder: [String] = []
        for pair in pairs {
            guard let d = distance(pair), d < threshold else { continue }
            if let current = best[pair.folder] {
                if d < current.distance { best[pair.folder] = (pair.library, d) }
            } else {
                best[pair.folder] = (pair.library, d)
                fileOrder.append(pair.folder)
            }
        }
        var index: [String: Int] = [:]
        var result: [Group] = []
        for file in fileOrder {
            let library = best[file]!.library
            if let g = index[library] {
                result[g].folder.append(file)
            } else {
                index[library] = result.count
                result.append(Group(library: library, folder: [file]))
            }
        }
        return result
    }

    /// Що лишити в групі. З пріоритетом боку переможець обирається лише серед копій цього боку
    /// (якщо вони є), інакше — серед усіх. Обране в Photos лишається, якщо `keepFavorites`.
    static func keep(
        library: [AutoMark.Candidate], folder: [AutoMark.Candidate],
        rule: AutoMark.Rule, keepFavorites: Bool, priority: SidePriority
    ) -> (best: String?, keep: Set<String>) {
        let pool: [AutoMark.Candidate]
        switch priority {
        case .library where !library.isEmpty: pool = library
        case .folder where !folder.isEmpty: pool = folder
        default: pool = library + folder
        }
        let best = AutoMark.best(pool, rule: rule, weights: .crossSource)?.id
        var keep = Set<String>()
        if let best { keep.insert(best) }
        if keepFavorites { keep.formUnion(library.filter(\.isFavorite).map(\.id)) }
        return (best, keep)
    }

    private static func lowerBound(_ items: [LibraryEntry], _ date: Date) -> Int {
        var lo = 0, hi = items.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if items[mid].date < date { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
