import Foundation

/// Автовибір найкращого кадру в групі схожих (як Auto Mark у PhotoSweeper).
/// Головне правило вирішує, а нічию розбивають інші правила у фіксованому порядку.
enum AutoMark {
    enum Rule: String, Codable, CaseIterable, Sendable {
        case quality, resolution, fileSize, oldest, newest

        var title: String {
            switch self {
            case .quality: "Найкраща якість"
            case .resolution: "Найбільша роздільність"
            case .fileSize: "Найбільший файл"
            case .oldest: "Найстаріший"
            case .newest: "Найновіший"
            }
        }

        init(from decoder: Decoder) throws {
            self = Rule(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .quality
        }
    }

    struct Candidate: Sendable, Equatable {
        var id: String
        var pixels: Int
        var bytes: Int64
        var date: Date?
        var isFavorite: Bool
        var quality: QualityMetrics?
    }

    /// Порівнянна оцінка якості: штраф за ознаки сміття, бонус за естетику й різкість.
    /// Невідома якість — нейтральна (0).
    static func qualityScore(_ metrics: QualityMetrics?) -> Double {
        guard let metrics else { return 0 }
        let sharp = min(log10(metrics.sharpness + 1), 3) / 3
        return (metrics.aesthetics ?? 0) - metrics.junkScore + 0.3 * sharp
    }

    /// Порядок правил: головне, далі решта (якість → роздільність → розмір → старший).
    static func ruleChain(primary: Rule) -> [Rule] {
        [primary] + [.quality, .resolution, .fileSize, .oldest].filter { $0 != primary }
    }

    /// true, якщо `a` кращий за `b` за правилом; nil — рівні.
    static func compare(_ a: Candidate, _ b: Candidate, by rule: Rule) -> Bool? {
        switch rule {
        case .quality:
            let x = qualityScore(a.quality), y = qualityScore(b.quality)
            return abs(x - y) < 0.0001 ? nil : x > y
        case .resolution:
            return a.pixels == b.pixels ? nil : a.pixels > b.pixels
        case .fileSize:
            return a.bytes == b.bytes ? nil : a.bytes > b.bytes
        case .oldest, .newest:
            let x = a.date ?? .distantFuture, y = b.date ?? .distantFuture
            guard x != y else { return nil }
            return rule == .oldest ? x < y : x > y
        }
    }

    /// Найкращий кандидат; за повної нічиї — перший у списку.
    static func best(_ candidates: [Candidate], rule: Rule) -> Candidate? {
        let chain = ruleChain(primary: rule)
        return candidates.reduce(nil as Candidate?) { leader, next in
            guard let leader else { return next }
            for r in chain {
                if let better = compare(next, leader, by: r) { return better ? next : leader }
            }
            return leader
        }
    }

    /// Що залишити: найкращий і, якщо треба, усе, що вже в обраному.
    static func keep(_ candidates: [Candidate], rule: Rule, keepFavorites: Bool) -> Set<String> {
        var result = Set<String>()
        if let best = best(candidates, rule: rule) { result.insert(best.id) }
        if keepFavorites { result.formUnion(candidates.filter(\.isFavorite).map(\.id)) }
        return result
    }
}
