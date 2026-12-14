import Foundation
import Testing

/// Покроковий розбір груп: які рішення записати і які групи можна підтвердити пакетом.
@Suite("SimilarReview")
struct SimilarReviewTests {
    private func scores(_ values: [String: Double]) -> [String: AutoMark.Score] {
        values.mapValues { AutoMark.Score(value: $0, components: [:]) }
    }

    private func confident(_ values: [String: Double], distance: Float?) -> Bool {
        SimilarReview.isConfident(best: "a", rejected: values.keys.filter { $0 != "a" },
                                  scores: scores(values)) { _, _ in distance }
    }

    @Test("рішення пишеться лише тоді, коли чинне інше")
    func decisions() {
        #expect(SimilarReview.decision(kept: true, current: nil) == .keep)
        #expect(SimilarReview.decision(kept: true, current: .delete) == .keep)
        #expect(SimilarReview.decision(kept: true, current: .favorite) == nil)
        #expect(SimilarReview.decision(kept: true, current: .keep) == nil)
        #expect(SimilarReview.decision(kept: false, current: nil) == .delete)
        #expect(SimilarReview.decision(kept: false, current: .keep) == .delete)
        #expect(SimilarReview.decision(kept: false, current: .delete) == nil)
    }

    @Test("впевнена: той самий знімок і помітно гірший")
    func clearWinner() {
        #expect(confident(["a": 90, "b": 80], distance: 0.3))
        #expect(!confident(["a": 90, "b": 88], distance: 0.3))
    }

    @Test("інший кадр пакетом не прибирається, хоч би який слабкий")
    func differentShot() {
        #expect(!confident(["a": 90, "b": 20], distance: 0.5))
        #expect(!confident(["a": 90, "b": 20], distance: nil))
    }

    @Test("ідентичні кадри впевнені навіть за однакової оцінки, але не коли прибраний кращий")
    func duplicates() {
        #expect(confident(["a": 90, "b": 90], distance: 0.05))
        #expect(!confident(["a": 80, "b": 90], distance: 0.05))
    }

    @Test("одного непевного кадру досить, щоб група лишилась на ручний перегляд")
    func oneDoubtful() {
        #expect(!confident(["a": 90, "b": 40, "c": 89], distance: 0.2))
    }

    @Test("старі налаштування переходять на комбіноване, нові зберігають вибране правило")
    func settingsMigration() throws {
        let old = try JSONDecoder().decode(SimilarGrouping.Settings.self, from: Data(#"{"rule":"quality"}"#.utf8))
        #expect(old.rule == .smart)
        var settings = SimilarGrouping.Settings()
        settings.rule = .oldest
        settings.weights.faces = 45
        let decoded = try JSONDecoder().decode(SimilarGrouping.Settings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }

    @Test("запис кешу якості без облич читається")
    func oldQualityCache() throws {
        let json = #"{"sharpness":100,"meanLuma":0.5,"clippedHigh":0}"#
        let metrics = try JSONDecoder().decode(QualityMetrics.self, from: Data(json.utf8))
        #expect(metrics.faceCount == nil)
        #expect(metrics.exposurePenalty == 0)
    }
}
