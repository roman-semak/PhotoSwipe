import Foundation
import Testing

/// Темп сеансу: активний час без пауз, рішень на годину, скільки лишилось.
@Suite("SessionStats")
struct SessionStatsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    private func stats(gaps: [TimeInterval]) -> SessionStats {
        var stats = SessionStats(startedAt: start)
        var t = start
        stats.record(at: t)
        for gap in gaps {
            t = t.addingTimeInterval(gap)
            stats.record(at: t)
        }
        return stats
    }

    @Test("порожній сеанс: ні темпу, ні прогнозу")
    func empty() {
        let stats = SessionStats(startedAt: start)
        #expect(stats.count == 0)
        #expect(stats.activeTime == 0)
        #expect(stats.ratePerHour == nil)
        #expect(stats.eta(remaining: 100) == nil)
        #expect(stats.eta(remaining: 0) == 0)
    }

    @Test("замало рішень — темп ще не показується")
    func tooFewDecisions() {
        #expect(stats(gaps: [2, 2, 2]).ratePerHour == nil)
    }

    @Test("рішення кожні 2 с — 1800 на годину")
    func steadyRate() throws {
        let s = stats(gaps: Array(repeating: 2, count: 20))
        #expect(s.activeTime == 40)
        let rate = try #require(s.ratePerHour)
        #expect(abs(rate - 1800) < 0.001)
    }

    @Test("довгі паузи не рахуються в активний час")
    func idleGapsExcluded() throws {
        let s = stats(gaps: [2, 2, 2, 600, 2, 2, 2, 2, 2, 2])
        #expect(s.activeTime == 18)
        let rate = try #require(s.ratePerHour)
        #expect(abs(rate - 1800) < 0.001)
    }

    @Test("прогноз: залишок / темп")
    func eta() throws {
        let s = stats(gaps: Array(repeating: 2, count: 20))
        let eta = try #require(s.eta(remaining: 1800))
        #expect(abs(eta - 3600) < 0.01)
    }

    @Test("формат прогнозу", arguments: [(20.0, "<1 хв"), (40 * 60.0, "≈40 хв"), (7200.0, "≈2 год"),
                                         (8100.0, "≈2 год 15 хв"), (12 * 3600.0 + 600, "≈12 год")])
    func formatETA(seconds: TimeInterval, text: String) {
        #expect(SessionStats.formatETA(seconds) == text)
    }
}
