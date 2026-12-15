import Foundation

/// Правила покрокового розбору груп схожих: що записати для кадру і чи можна підтвердити групу пакетом.
enum SimilarReview {
    /// Прибраний кадр має бути майже тим самим знімком, що й найкращий (відстань Vision feature print).
    static let sameShotDistance: Float = 0.35
    /// Практично ідентичні кадри: який із них лишити, майже байдуже.
    static let duplicateDistance: Float = 0.1
    /// На скільки балів зі 100 прибраний кадр має бути гіршим за найкращий.
    static let scoreMargin = 5.0

    /// Яке рішення записати для кадру; nil — чинне вже відповідає вибору (обране лишається обраним).
    static func decision(kept: Bool, current: Decision.Kind?) -> Decision.Kind? {
        if kept {
            current == .keep || current == .favorite ? nil : .keep
        } else {
            current == .delete ? nil : .delete
        }
    }

    /// Чи впевнений автовибір: кожен прибраний кадр — той самий знімок, що й найкращий, і явно гірший
    /// (або практично ідентичний і не кращий). Невідома відстань чи оцінка — не впевнений.
    static func isConfident(best: String?, rejected: [String], scores: [String: AutoMark.Score],
                            distance: (String, String) -> Float?) -> Bool {
        guard let best, let top = scores[best]?.value else { return false }
        return rejected.allSatisfy { id in
            guard let score = scores[id]?.value, let d = distance(best, id), d < sameShotDistance else { return false }
            return top - score >= scoreMargin || (d < duplicateDistance && score <= top + 0.5)
        }
    }
}
