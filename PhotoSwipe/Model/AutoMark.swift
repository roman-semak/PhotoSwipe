import Foundation

/// Автовибір найкращого кадру в групі схожих (як Auto Mark у PhotoSweeper).
/// «Комбінований» зважує кілька атрибутів одразу; інші правила дивляться на один,
/// а нічию розбивають наступні у фіксованому порядку.
enum AutoMark {
    enum Rule: String, Codable, CaseIterable, Sendable {
        case smart, quality, resolution, fileSize, oldest, newest

        var title: String {
            switch self {
            case .smart: "Комбінований"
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
        /// Відредаговане в Photos.
        var isEdited = false
        var hasLocation = false
    }

    /// Ваги атрибутів комбінованого правила (0…100 кожна, важить лише співвідношення).
    struct Weights: Codable, Sendable, Equatable {
        var faces = 30.0
        var sharpness = 30.0
        var aesthetics = 15.0
        var edited = 10.0
        var exposure = 10.0
        var resolution = 10.0
        var location = 5.0
        var size = 5.0

        /// Для копій із різних джерел: у файлів із папки немає позначки редагування й геолокації.
        static var crossSource: Weights {
            var weights = Weights()
            weights.edited = 0
            weights.location = 0
            return weights
        }
    }

    enum Attribute: CaseIterable, Sendable {
        case faces, sharpness, aesthetics, edited, exposure, resolution, location, size

        var title: String {
            switch self {
            case .faces: "Обличчя"
            case .sharpness: "Різкість"
            case .aesthetics: "Естетика"
            case .edited: "Відредаговане"
            case .exposure: "Експозиція"
            case .resolution: "Роздільність"
            case .location: "Геолокація"
            case .size: "Розмір файлу"
            }
        }

        /// Чим кадр поступається найкращому.
        var drawback: String {
            switch self {
            case .faces: "гірші обличчя"
            case .sharpness: "менш різке"
            case .aesthetics: "гірший кадр"
            case .edited: "без редагувань"
            case .exposure: "гірша експозиція"
            case .resolution: "менша роздільність"
            case .location: "без геолокації"
            case .size: "менший файл"
            }
        }

        var weight: WritableKeyPath<Weights, Double> & Sendable {
            switch self {
            case .faces: \.faces
            case .sharpness: \.sharpness
            case .aesthetics: \.aesthetics
            case .edited: \.edited
            case .exposure: \.exposure
            case .resolution: \.resolution
            case .location: \.location
            case .size: \.size
            }
        }
    }

    /// Оцінка кадру відносно своєї групи.
    struct Score: Sendable, Equatable {
        /// 0…100.
        var value: Double
        /// Значення атрибутів 0…1, лише тих, що враховувались у цій групі.
        var components: [Attribute: Double]
    }

    /// Комбіновані оцінки всієї групи. Атрибут, якого немає в жодного кадру (облич, редагувань,
    /// геолокації), не враховується; невідоме значення окремого кадру — середнє (0,5).
    static func scores(_ candidates: [Candidate], weights: Weights) -> [String: Score] {
        let metrics = candidates.compactMap(\.quality)
        let maxPixels = candidates.map(\.pixels).max() ?? 0
        let maxBytes = candidates.map(\.bytes).max() ?? 0
        let maxSharpness = metrics.map(\.sharpness).max() ?? 0
        let maxAesthetics = metrics.compactMap(\.aesthetics).max()
        let maxFaces = metrics.compactMap(\.faceCount).max() ?? 0
        let maxFaceQuality = metrics.compactMap(\.faceQuality).max() ?? 0

        let available = Attribute.allCases.filter { attribute in
            guard weights[keyPath: attribute.weight] > 0 else { return false }
            return switch attribute {
            case .faces: maxFaces > 0 && maxFaceQuality > 0
            case .sharpness, .exposure: !metrics.isEmpty
            case .aesthetics: maxAesthetics != nil
            case .edited: candidates.contains(where: \.isEdited)
            case .location: candidates.contains(where: \.hasLocation)
            case .resolution: maxPixels > 0
            case .size: maxBytes > 0
            }
        }
        let total = available.reduce(0) { $0 + weights[keyPath: $1.weight] }

        var result: [String: Score] = [:]
        for candidate in candidates {
            var components: [Attribute: Double] = [:]
            for attribute in available {
                let quality = candidate.quality
                let value: Double = switch attribute {
                case .faces:
                    if let count = quality?.faceCount {
                        (quality?.faceQuality ?? 0) / maxFaceQuality * Double(count) / Double(maxFaces)
                    } else {
                        0.5
                    }
                case .sharpness:
                    quality.map { maxSharpness > 0 ? ($0.sharpness / maxSharpness).squareRoot() : 1 } ?? 0.5
                case .aesthetics:
                    quality?.aesthetics.map { max(0, 1 - ((maxAesthetics ?? $0) - $0) / 0.5) } ?? 0.5
                case .exposure:
                    quality.map { 1 - min(1, $0.exposurePenalty) } ?? 0.5
                case .edited: candidate.isEdited ? 1 : 0
                case .location: candidate.hasLocation ? 1 : 0
                case .resolution: Double(candidate.pixels) / Double(maxPixels)
                case .size: Double(candidate.bytes) / Double(maxBytes)
                }
                components[attribute] = value
            }
            let sum = components.reduce(0) { $0 + weights[keyPath: $1.key.weight] * $1.value }
            result[candidate.id] = Score(value: total > 0 ? 100 * sum / total : 0, components: components)
        }
        return result
    }

    /// Головний недолік кадру порівняно з найкращим.
    static func drawback(_ score: Score, against best: Score, weights: Weights) -> String {
        guard best.value - score.value >= 1 else { return "майже однакове" }
        var worst: (attribute: Attribute, gap: Double)?
        for attribute in Attribute.allCases {
            guard let mine = score.components[attribute], let theirs = best.components[attribute] else { continue }
            let gap = weights[keyPath: attribute.weight] * (theirs - mine)
            if gap > (worst?.gap ?? 0) { worst = (attribute, gap) }
        }
        return worst?.attribute.drawback ?? "майже однакове"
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
        // Комбіноване правило вже врахувало якість; нічию розбивають лише однозначні ознаки.
        if primary == .smart { return [.resolution, .fileSize, .oldest] }
        return [primary] + [.quality, .resolution, .fileSize, .oldest].filter { $0 != primary }
    }

    /// true, якщо `a` кращий за `b` за правилом; nil — рівні.
    static func compare(_ a: Candidate, _ b: Candidate, by rule: Rule) -> Bool? {
        switch rule {
        case .smart:
            return nil // потребує всієї групи, див. scores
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
    static func best(_ candidates: [Candidate], rule: Rule, weights: Weights = Weights()) -> Candidate? {
        let chain = ruleChain(primary: rule)
        let combined = rule == .smart ? scores(candidates, weights: weights) : [:]
        return candidates.reduce(nil as Candidate?) { leader, next in
            guard let leader else { return next }
            if let a = combined[next.id]?.value, let b = combined[leader.id]?.value, abs(a - b) >= 0.5 {
                return a > b ? next : leader
            }
            for r in chain {
                if let better = compare(next, leader, by: r) { return better ? next : leader }
            }
            return leader
        }
    }

    /// Що залишити: найкращий і, якщо треба, усе, що вже в обраному.
    static func keep(_ candidates: [Candidate], rule: Rule, keepFavorites: Bool,
                     weights: Weights = Weights()) -> Set<String> {
        var result = Set<String>()
        if let best = best(candidates, rule: rule, weights: weights) { result.insert(best.id) }
        if keepFavorites { result.formUnion(candidates.filter(\.isFavorite).map(\.id)) }
        return result
    }
}
