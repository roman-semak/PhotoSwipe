import Testing

/// Оцінка якості: прапорці на межах порогів і порядок «спершу ймовірне сміття».
@Suite("QualityMetrics")
struct QualityMetricsTests {
    typealias T = QualityMetrics.Threshold

    private func metrics(sharpness: Double = 500, luma: Double = 0.5, clipped: Double = 0,
                         aesthetics: Double? = nil, utility: Bool? = nil) -> QualityMetrics {
        QualityMetrics(sharpness: sharpness, meanLuma: luma, clippedHigh: clipped,
                       aesthetics: aesthetics, isUtility: utility)
    }

    @Test("нормальний кадр без прапорців")
    func goodPhoto() {
        let good = metrics(aesthetics: 0.4, utility: false)
        #expect(good.flags.isEmpty)
        #expect(!good.isSuspicious)
        #expect(good.flagsText.isEmpty)
    }

    @Test("розмите: строго нижче порогу різкості")
    func blurryThreshold() {
        #expect(metrics(sharpness: T.blurrySharpness - 0.01).flags == [.blurry])
        #expect(metrics(sharpness: T.blurrySharpness).flags.isEmpty)
    }

    @Test("темне: строго нижче порогу яскравості")
    func darkThreshold() {
        #expect(metrics(luma: T.darkLuma - 0.001).flags == [.dark])
        #expect(metrics(luma: T.darkLuma).flags.isEmpty)
    }

    @Test("пересвічене: частка білих пікселів понад поріг")
    func overexposedThreshold() {
        #expect(metrics(clipped: T.overexposedFraction + 0.01).flags == [.overexposed])
        #expect(metrics(clipped: T.overexposedFraction).flags.isEmpty)
    }

    @Test("естетика і документи — лише коли Vision їх порахував")
    func visionFlags() {
        #expect(metrics(aesthetics: T.lowAesthetics - 0.1).flags == [.lowScore])
        #expect(metrics(aesthetics: T.lowAesthetics).flags.isEmpty)
        #expect(metrics(utility: true).flags == [.utility])
        #expect(metrics(aesthetics: nil, utility: nil).flags.isEmpty)
    }

    @Test("текст бейджа в сталому порядку")
    func flagsText() {
        let bad = metrics(sharpness: 1, luma: 0.01)
        #expect(bad.flagsText == "розмите · темне")
    }

    @Test("чим гірший кадр, тим вищий junkScore")
    func junkScoreOrders() {
        let good = metrics(sharpness: 800, luma: 0.5, aesthetics: 0.5)
        let soft = metrics(sharpness: 60, luma: 0.5, aesthetics: 0)
        let blurry = metrics(sharpness: 5, luma: 0.5, aesthetics: -0.2)
        let awful = metrics(sharpness: 2, luma: 0.02, clipped: 0, aesthetics: -0.8, utility: true)
        #expect(good.junkScore < soft.junkScore)
        #expect(soft.junkScore < blurry.junkScore)
        #expect(blurry.junkScore < awful.junkScore)
        #expect(good.junkScore == 0)
    }
}
