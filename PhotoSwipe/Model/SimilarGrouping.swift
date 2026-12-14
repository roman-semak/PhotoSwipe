import Foundation

/// Групи схожих кадрів по всій вибірці (як у PhotoSweeper): фото, відсортовані за датою,
/// обʼєднуються ланцюжком, якщо сусідні зняті майже одночасно або схожі за вмістом у межах інтервалу.
enum SimilarGrouping {
    /// Сусідні кадри з проміжком до цього — завжди одна група (серія, Burst).
    static let burstGap: TimeInterval = 3
    /// Найбільша група: довші ланцюжки ріжуться, щоб сітка лишалась оглядовою.
    static let maxGroupSize = 60

    enum Level: String, Codable, CaseIterable, Sendable {
        case strict, normal, loose

        var title: String {
            switch self {
            case .strict: "Майже однакові"
            case .normal: "Схожі"
            case .loose: "Подібні"
            }
        }

        /// Найбільша відстань Vision feature print між сусідами однієї групи.
        var threshold: Float {
            switch self {
            case .strict: 0.3
            case .normal: 0.5
            case .loose: 0.7
            }
        }

        init(from decoder: Decoder) throws {
            self = Level(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .normal
        }
    }

    struct Settings: Codable, Equatable, Sendable {
        var level: Level = .normal
        /// Найбільший проміжок між сусідніми кадрами групи, секунди.
        var window: TimeInterval = 300
        var rule: AutoMark.Rule = .smart
        /// Ваги комбінованого правила.
        var weights = AutoMark.Weights()
        var keepFavorites = true
        /// Не показувати групи, де всі кадри вже мають рішення.
        var skipDecided = true

        static let windowPresets: [TimeInterval] = [60, 300, 900, 3600]

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let defaults = Settings()
            level = try c.decodeIfPresent(Level.self, forKey: .level) ?? defaults.level
            window = try c.decodeIfPresent(TimeInterval.self, forKey: .window) ?? defaults.window
            // Налаштування, збережені до появи комбінованого правила, переходять на нього.
            if let saved = try c.decodeIfPresent(AutoMark.Weights.self, forKey: .weights) {
                weights = saved
                rule = try c.decodeIfPresent(AutoMark.Rule.self, forKey: .rule) ?? defaults.rule
            }
            keepFavorites = try c.decodeIfPresent(Bool.self, forKey: .keepFavorites) ?? defaults.keepFavorites
            skipDecided = try c.decodeIfPresent(Bool.self, forKey: .skipDecided) ?? defaults.skipDecided
        }
    }

    /// Пари (i, i+1), для яких треба порахувати схожість: проміжок більший за серію, але в межах інтервалу.
    /// `dates` — за зростанням.
    static func pairsNeedingDistance(dates: [Date], window: TimeInterval) -> [Int] {
        guard dates.count >= 2 else { return [] }
        return (0..<(dates.count - 1)).filter { i in
            let gap = dates[i + 1].timeIntervalSince(dates[i])
            return gap > burstGap && gap <= window
        }
    }

    /// Групи (≥ 2 кадри) як діапазони індексів у `dates`.
    /// `distance(i)` — відстань між кадрами i та i+1 (nil — невідома, тоді не обʼєднуються).
    static func groups(
        dates: [Date], window: TimeInterval, threshold: Float,
        maxSize: Int = maxGroupSize, distance: (Int) -> Float?
    ) -> [Range<Int>] {
        guard !dates.isEmpty else { return [] }
        var result: [Range<Int>] = []
        var start = 0
        for i in 0..<dates.count {
            let isLast = i == dates.count - 1
            var joins = false
            if !isLast, i + 1 - start < maxSize {
                let gap = dates[i + 1].timeIntervalSince(dates[i])
                if gap <= burstGap {
                    joins = true
                } else if gap <= window, let d = distance(i) {
                    joins = d < threshold
                }
            }
            if !joins {
                if i - start >= 1 { result.append(start..<(i + 1)) }
                start = i + 1
            }
        }
        return result
    }
}
