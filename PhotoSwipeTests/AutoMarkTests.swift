import Foundation
import Testing

/// Автовибір найкращого кадру в групі.
@Suite("AutoMark")
struct AutoMarkTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 0)

    private func candidate(_ id: String, pixels: Int = 100, bytes: Int64 = 100, at seconds: TimeInterval = 0,
                           favorite: Bool = false, quality: QualityMetrics? = nil) -> AutoMark.Candidate {
        AutoMark.Candidate(id: id, pixels: pixels, bytes: bytes, date: t0.addingTimeInterval(seconds),
                           isFavorite: favorite, quality: quality)
    }

    private let sharp = QualityMetrics(sharpness: 900, meanLuma: 0.5, clippedHigh: 0, aesthetics: 0.4)
    private let blurry = QualityMetrics(sharpness: 5, meanLuma: 0.5, clippedHigh: 0, aesthetics: 0.4)

    @Test("якість: різкий кадр кращий за розмитий")
    func quality() {
        let best = AutoMark.best([candidate("a", quality: blurry), candidate("b", quality: sharp)], rule: .quality)
        #expect(best?.id == "b")
    }

    @Test("роздільність і розмір")
    func resolutionAndSize() {
        let items = [candidate("a", pixels: 200, bytes: 10), candidate("b", pixels: 100, bytes: 50)]
        #expect(AutoMark.best(items, rule: .resolution)?.id == "a")
        #expect(AutoMark.best(items, rule: .fileSize)?.id == "b")
    }

    @Test("дата: найстаріший і найновіший")
    func dates() {
        let items = [candidate("a", at: 10), candidate("b", at: 0), candidate("c", at: 5)]
        #expect(AutoMark.best(items, rule: .oldest)?.id == "b")
        #expect(AutoMark.best(items, rule: .newest)?.id == "a")
    }

    @Test("нічию за головним правилом розбивають наступні")
    func tieBreak() {
        // Однакова роздільність — вирішує якість (друга в ланцюжку).
        let items = [candidate("a", pixels: 100, quality: blurry), candidate("b", pixels: 100, quality: sharp)]
        #expect(AutoMark.best(items, rule: .resolution)?.id == "b")
        #expect(AutoMark.ruleChain(primary: .fileSize) == [.fileSize, .quality, .resolution, .oldest])
    }

    @Test("повна нічия — перший кадр")
    func fullTie() {
        #expect(AutoMark.best([candidate("a"), candidate("b")], rule: .quality)?.id == "a")
        #expect(AutoMark.best([], rule: .quality) == nil)
    }

    @Test("обране лишається, якщо так налаштовано")
    func favorites() {
        let items = [candidate("a", quality: sharp), candidate("b", favorite: true, quality: blurry), candidate("c")]
        #expect(AutoMark.keep(items, rule: .quality, keepFavorites: true) == ["a", "b"])
        #expect(AutoMark.keep(items, rule: .quality, keepFavorites: false) == ["a"])
    }

    @Test("невідома якість нейтральна")
    func unknownQuality() {
        #expect(AutoMark.qualityScore(nil) == 0)
        #expect(AutoMark.qualityScore(sharp) > AutoMark.qualityScore(nil))
        #expect(AutoMark.qualityScore(blurry) < AutoMark.qualityScore(nil))
    }
}
