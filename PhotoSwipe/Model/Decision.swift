import Foundation

/// Рішення щодо одного елемента бібліотеки. Ключ — PHAsset.localIdentifier.
struct Decision: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case keep, delete, favorite, skip

        var title: String {
            switch self {
            case .keep: "Залишити"
            case .delete: "У черзі на видалення"
            case .favorite: "В обраному"
            case .skip: "Відкладено"
            }
        }

        var icon: String {
            switch self {
            case .keep: "checkmark.circle.fill"
            case .delete: "trash.fill"
            case .favorite: "heart.fill"
            case .skip: "clock.arrow.circlepath"
            }
        }
    }

    /// `skip` — «відкласти»: фото повернеться після всіх непереглянутих і при наступному запуску.
    var assetId: String
    var kind: Kind
    var decidedAt: Date
    /// Розмір файлів елемента в байтах; рахується лише для черги на видалення.
    var bytes: Int64?
}
