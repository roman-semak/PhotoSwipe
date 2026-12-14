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

    private func shot(sharpness: Double = 500, faces: Int? = 0, faceQuality: Double? = nil) -> QualityMetrics {
        QualityMetrics(sharpness: sharpness, meanLuma: 0.5, clippedHigh: 0, aesthetics: 0.4,
                       faceCount: faces, faceQuality: faceQuality)
    }

    private func value(_ id: String, _ items: [AutoMark.Candidate],
                       _ weights: AutoMark.Weights = .init()) -> Double {
        AutoMark.scores(items, weights: weights)[id]?.value ?? -1
    }

    @Test("комбіноване: краще обличчя переважує більший файл і роздільність")
    func smartFaces() {
        let items = [
            candidate("a", pixels: 120, bytes: 130, quality: shot(faces: 1, faceQuality: 0.2)),
            candidate("b", quality: shot(faces: 1, faceQuality: 0.6)),
        ]
        #expect(AutoMark.best(items, rule: .smart)?.id == "b")
        #expect(AutoMark.best(items, rule: .resolution)?.id == "a")
    }

    @Test("комбіноване: атрибут, якого немає в групі, не знижує оцінок")
    func smartUnavailable() {
        let items = [candidate("a", quality: shot()), candidate("b", quality: shot())]
        #expect(value("a", items) == 100)
        #expect(value("b", items) == 100)
    }

    @Test("комбіноване: ваги вирішують, хто кращий")
    func smartWeights() {
        var edited = candidate("a", quality: shot(sharpness: 300))
        edited.isEdited = true
        let items = [edited, candidate("b", quality: shot(sharpness: 900))]
        #expect(AutoMark.best(items, rule: .smart)?.id == "b")
        var weights = AutoMark.Weights()
        weights.edited = 50
        #expect(AutoMark.best(items, rule: .smart, weights: weights)?.id == "a")
        // Для копій із різних джерел редагування не враховується зовсім.
        #expect(AutoMark.scores(items, weights: .crossSource)["a"]?.components[.edited] == nil)
    }

    @Test("комбіноване: нічию розбивають роздільність, розмір і вік")
    func smartTie() {
        let items = [candidate("a", at: 5), candidate("b", at: 0)]
        #expect(AutoMark.best(items, rule: .smart)?.id == "b")
        #expect(AutoMark.ruleChain(primary: .smart) == [.resolution, .fileSize, .oldest])
    }

    @Test("невідома оцінка кадру — середня")
    func smartUnknown() {
        let items = [candidate("a", quality: shot()), candidate("b")]
        #expect(AutoMark.scores(items, weights: .init())["b"]?.components[.sharpness] == 0.5)
        #expect(value("a", items) > value("b", items))
    }

    @Test("головний недолік")
    func drawback() throws {
        let weights = AutoMark.Weights()
        let items = [candidate("a", quality: shot(sharpness: 900)), candidate("b", quality: shot(sharpness: 90)),
                     candidate("c", quality: shot(sharpness: 900))]
        let scores = AutoMark.scores(items, weights: weights)
        let best = try #require(scores["a"])
        #expect(AutoMark.drawback(try #require(scores["b"]), against: best, weights: weights) == "менш різке")
        #expect(AutoMark.drawback(try #require(scores["c"]), against: best, weights: weights) == "майже однакове")
    }
}
