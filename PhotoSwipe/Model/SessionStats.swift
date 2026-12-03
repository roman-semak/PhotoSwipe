import Foundation

/// Темп перегляду в цьому сеансі: скільки рішень на годину і скільки ще лишилось часу.
/// Паузи довші за `idleGap` (відійшов від Мака) не рахуються в активний час.
struct SessionStats: Sendable, Equatable {
    static let idleGap: TimeInterval = 120
    /// Менше рішень — темп ще ненадійний і не показується.
    static let minDecisions = 5

    let startedAt: Date
    private(set) var timestamps: [Date] = []

    init(startedAt: Date = .now) {
        self.startedAt = startedAt
    }

    var count: Int { timestamps.count }

    mutating func record(at date: Date = .now) {
        timestamps.append(date)
    }

    /// Сума проміжків між рішеннями, коротших за `idleGap`.
    var activeTime: TimeInterval {
        zip(timestamps, timestamps.dropFirst()).reduce(0) { sum, pair in
            let gap = pair.1.timeIntervalSince(pair.0)
            return gap > 0 && gap <= Self.idleGap ? sum + gap : sum
        }
    }

    /// Скільки проміжків увійшло в активний час.
    private var activeIntervals: Int {
        zip(timestamps, timestamps.dropFirst()).filter { pair in
            let gap = pair.1.timeIntervalSince(pair.0)
            return gap > 0 && gap <= Self.idleGap
        }.count
    }

    /// Рішень на годину активної роботи; nil — ще замало даних.
    var ratePerHour: Double? {
        let time = activeTime
        guard count >= Self.minDecisions, time >= 10, activeIntervals > 0 else { return nil }
        return Double(activeIntervals) / time * 3600
    }

    /// Скільки ще часу на `remaining` елементів за поточного темпу.
    func eta(remaining: Int) -> TimeInterval? {
        guard remaining > 0, let rate = ratePerHour, rate > 0 else { return remaining == 0 ? 0 : nil }
        return Double(remaining) / rate * 3600
    }

    /// «≈2 год 15 хв», «≈40 хв», «<1 хв».
    static func formatETA(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "<1 хв" }
        if minutes < 60 { return "≈\(minutes) хв" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 || hours >= 10 ? "≈\(hours) год" : "≈\(hours) год \(rest) хв"
    }
}
