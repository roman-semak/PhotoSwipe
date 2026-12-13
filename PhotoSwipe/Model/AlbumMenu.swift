import Foundation

/// Правила меню альбомів (↑): порядок, пошук, останні використані.
enum AlbumMenu {
    struct Album: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
    }

    /// Фото, для якого відкрито меню, і те, що меню про нього показує.
    struct Target: Equatable, Sendable {
        let assetId: String
        /// Порядок фіксується під час відкриття, щоб цифри не «стрибали» після вибору.
        var albums: [Album]
        var memberOf: Set<String>
        var isFavorite: Bool
        var error: String?
    }

    /// Скільки останніх використаних альбомів памʼятати і скільки рядків мають цифру.
    static let recentLimit = 9

    /// `id` стає першим у списку останніх.
    static func remember(_ id: String, in recent: [String]) -> [String] {
        Array(([id] + recent.filter { $0 != id }).prefix(recentLimit))
    }

    /// Спершу останні використані (від найсвіжішого), далі решта за абеткою.
    static func ordered(_ albums: [Album], recent: [String]) -> [Album] {
        let byId = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let first = recent.compactMap { byId[$0] }
        let used = Set(first.map(\.id))
        let rest = albums.filter { !used.contains($0.id) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return first + rest
    }

    /// Пошук за частиною назви без урахування регістру; порядок зберігається.
    static func matching(_ albums: [Album], query: String) -> [Album] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return albums }
        return albums.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    /// Чи отримує фото «залишити», коли з нього гортають далі (→): лише без рішення
    /// або відкладене в минулому проході. Інші рішення → не перезаписує.
    static func keepsOnAdvance(_ decision: Decision?, roundStart: Date) -> Bool {
        guard let decision else { return true }
        return decision.kind == .skip && decision.decidedAt < roundStart
    }
}
