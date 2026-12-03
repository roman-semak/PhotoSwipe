import Foundation
import Testing

/// Групування схожих кадрів за часом і відстанню відбитків.
@Suite("SimilarGrouping")
struct SimilarGroupingTests {
    private func dates(_ seconds: [TimeInterval]) -> [Date] {
        seconds.map { Date(timeIntervalSinceReferenceDate: $0) }
    }

    @Test("серія з проміжком до 3 с групується без відбитків")
    func burst() {
        let d = dates([0, 1, 2, 100, 500])
        let groups = SimilarGrouping.groups(dates: d, window: 60, threshold: 0.5) { _ in nil }
        #expect(groups == [0..<3])
    }

    @Test("у межах інтервалу вирішує відстань")
    func distance() {
        let d = dates([0, 30, 60, 90])
        // 0–1 схожі, 1–2 ні, 2–3 схожі.
        let distances: [Int: Float] = [0: 0.2, 1: 0.9, 2: 0.4]
        let groups = SimilarGrouping.groups(dates: d, window: 60, threshold: 0.5) { distances[$0] }
        #expect(groups == [0..<2, 2..<4])
    }

    @Test("поза інтервалом не групується навіть схоже")
    func window() {
        let d = dates([0, 120])
        let groups = SimilarGrouping.groups(dates: d, window: 60, threshold: 0.5) { _ in 0 }
        #expect(groups.isEmpty)
    }

    @Test("довгий ланцюжок ріжеться за maxSize")
    func maxSize() {
        let d = dates((0..<7).map(Double.init))
        let groups = SimilarGrouping.groups(dates: d, window: 60, threshold: 0.5, maxSize: 3) { _ in nil }
        #expect(groups == [0..<3, 3..<6])
    }

    @Test("відбитки потрібні лише парам між серією й інтервалом")
    func pairs() {
        let d = dates([0, 1, 30, 200])
        #expect(SimilarGrouping.pairsNeedingDistance(dates: d, window: 60) == [1])
        #expect(SimilarGrouping.pairsNeedingDistance(dates: [], window: 60).isEmpty)
    }

    @Test("пороги рівнів зростають, старі налаштування читаються")
    func settings() throws {
        #expect(SimilarGrouping.Level.strict.threshold < SimilarGrouping.Level.normal.threshold)
        #expect(SimilarGrouping.Level.normal.threshold < SimilarGrouping.Level.loose.threshold)
        let decoded = try JSONDecoder().decode(SimilarGrouping.Settings.self, from: Data(#"{"level":"future"}"#.utf8))
        #expect(decoded.level == .normal)
        #expect(decoded.window == 300)
        #expect(decoded.rule == .quality)
    }
}
