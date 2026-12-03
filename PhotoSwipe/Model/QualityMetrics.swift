import Foundation

/// Ознака ймовірно невдалого кадру.
enum QualityFlag: String, Codable, CaseIterable, Sendable {
    case blurry, dark, overexposed, lowScore, utility

    var title: String {
        switch self {
        case .blurry: "розмите"
        case .dark: "темне"
        case .overexposed: "пересвічене"
        case .lowScore: "невдалий кадр"
        case .utility: "документ чи чек"
        }
    }
}

/// Оцінка якості фото, порахована на мініатюрі 512 px. Пороги приблизні: це підказка, а не вирок.
struct QualityMetrics: Codable, Sendable, Equatable {
    /// Збільшується, коли змінюється алгоритм — тоді кеш перераховується.
    static let algorithmVersion = 1

    enum Threshold {
        /// Дисперсія лапласіана яскравості (0…255) нижче цієї — кадр розмитий.
        static let blurrySharpness = 40.0
        /// Середня яскравість (0…1) нижче цієї — кадр темний.
        static let darkLuma = 0.12
        /// Частка майже білих пікселів вище цієї — кадр пересвічений.
        static let overexposedFraction = 0.35
        /// Естетична оцінка Vision (−1…1) нижче цієї — невдалий кадр.
        static let lowAesthetics = -0.3
    }

    /// Різкість: дисперсія лапласіана яскравості в шкалі 0…255.
    var sharpness: Double
    /// Середня яскравість 0…1.
    var meanLuma: Double
    /// Частка пікселів з яскравістю понад 0,97.
    var clippedHigh: Double
    /// Загальна естетична оцінка Vision (macOS 15+), −1…1.
    var aesthetics: Double?
    /// Vision вважає кадр утилітарним: документ, чек, скріншот екрана.
    var isUtility: Bool?

    var flags: Set<QualityFlag> {
        var flags: Set<QualityFlag> = []
        if sharpness < Threshold.blurrySharpness { flags.insert(.blurry) }
        if meanLuma < Threshold.darkLuma { flags.insert(.dark) }
        if clippedHigh > Threshold.overexposedFraction { flags.insert(.overexposed) }
        if let aesthetics, aesthetics < Threshold.lowAesthetics { flags.insert(.lowScore) }
        if isUtility == true { flags.insert(.utility) }
        return flags
    }

    var isSuspicious: Bool { !flags.isEmpty }

    /// Більше — ймовірніше сміття. Для порядку «Спершу ймовірне сміття».
    var junkScore: Double {
        func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
        var score = clamp((Threshold.blurrySharpness * 3 - sharpness) / (Threshold.blurrySharpness * 3))
        score += 0.8 * clamp((Threshold.darkLuma * 1.6 - meanLuma) / (Threshold.darkLuma * 1.6))
        score += 0.6 * clamp((clippedHigh - 0.2) / 0.6)
        if let aesthetics { score += clamp(-aesthetics) }
        if isUtility == true { score += 0.5 }
        return score
    }

    /// «розмите · темне» для бейджа.
    var flagsText: String {
        QualityFlag.allCases.filter(flags.contains).map(\.title).joined(separator: " · ")
    }
}
