import Foundation
import Testing

/// Пошук копій між бібліотекою і папкою.
@Suite("CrossMatch")
struct CrossMatchTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func lib(_ id: String, _ seconds: TimeInterval) -> CrossMatch.LibraryEntry {
        .init(id: id, date: t0.addingTimeInterval(seconds))
    }

    private func file(_ id: String, _ seconds: TimeInterval, _ precision: CrossMatch.DatePrecision = .absolute) -> CrossMatch.FolderEntry {
        .init(id: id, date: t0.addingTimeInterval(seconds), precision: precision)
    }

    private func pairs(_ library: [CrossMatch.LibraryEntry], _ folder: [CrossMatch.FolderEntry]) -> Set<CrossMatch.Pair> {
        Set(CrossMatch.candidatePairs(library: library, folder: folder))
    }

    @Test("абсолютна дата: лише в межах кількох хвилин")
    func absolute() {
        let found = pairs([lib("a", 0), lib("b", 100), lib("c", 1000)], [file("f", 30)])
        #expect(found == [.init(library: "a", folder: "f"), .init(library: "b", folder: "f")])
    }

    @Test("EXIF без поясу: зсув на цілі години чи півгодини, а не будь-яка різниця")
    func localNoZone() {
        let library = [lib("utc+3", -3 * 3600), lib("utc-5:30", 5.5 * 3600), lib("random", 2 * 3600 + 900), lib("far", 20 * 3600)]
        let found = pairs(library, [file("f", 0, .localNoZone)])
        #expect(found == [.init(library: "utc+3", folder: "f"), .init(library: "utc-5:30", folder: "f")])
        // Невелика розбіжність годинника поверх зсуву поясу теж допускається.
        #expect(CrossMatch.datesMatch(library: t0, folder: t0.addingTimeInterval(3600 + 60), precision: .localNoZone))
    }

    @Test("дата з файлової системи: у межах доби")
    func approximate() {
        let found = pairs([lib("same day", 40_000), lib("too far", 90_000)], [file("f", 0, .approximate)])
        #expect(found == [.init(library: "same day", folder: "f")])
    }

    private func lib(_ id: String, _ seconds: TimeInterval, aspect: Double?) -> CrossMatch.LibraryEntry {
        .init(id: id, date: t0.addingTimeInterval(seconds), aspect: aspect)
    }

    private func file(_ id: String, _ seconds: TimeInterval, aspect: Double?) -> CrossMatch.FolderEntry {
        .init(id: id, date: t0.addingTimeInterval(seconds), precision: .absolute, aspect: aspect)
    }

    @Test("співвідношення сторін не залежить від орієнтації")
    func aspectNormalization() {
        #expect(CrossMatch.aspectRatio(width: 4000, height: 3000) == CrossMatch.aspectRatio(width: 3000, height: 4000))
        #expect(CrossMatch.aspectRatio(width: 0, height: 3000) == nil)
        // Портрет у бібліотеці й той самий кадр без EXIF-повороту у файлі проходять.
        let portrait = CrossMatch.aspectRatio(width: 3024, height: 4032)
        let landscape = CrossMatch.aspectRatio(width: 4032, height: 3024)
        #expect(pairs([lib("p", 0, aspect: portrait)], [file("f", 0, aspect: landscape)]).count == 1)
        // Невелике перемасштабування в межах допуску.
        #expect(CrossMatch.aspectsMatch(CrossMatch.aspectRatio(width: 4032, height: 3024), CrossMatch.aspectRatio(width: 4000, height: 3000)))
    }

    @Test("різні співвідношення сторін відсікають пару, невідоме — ні")
    func aspectFilter() {
        let r43 = CrossMatch.aspectRatio(width: 4, height: 3)
        let r169 = CrossMatch.aspectRatio(width: 16, height: 9)
        let found = pairs(
            [lib("a43", 0, aspect: r43), lib("a169", 1, aspect: r169), lib("unknown", 2, aspect: nil)],
            [file("f", 0, aspect: r43)]
        )
        #expect(found == [.init(library: "a43", folder: "f"), .init(library: "unknown", folder: "f")])
        // Невідоме співвідношення файлу не відсікає нічого.
        let open = pairs([lib("a43", 0, aspect: r43), lib("a169", 1, aspect: r169)], [file("f", 0, aspect: nil)])
        #expect(open.count == 2)
    }

    @Test("ліміт кандидатів на файл лишає найближчі за часом")
    func candidateCap() {
        let library = (0..<10).map { lib("l\($0)", Double($0) * 10) }
        let capped = CrossMatch.candidatePairs(library: library, folder: [file("f", 41)], maxCandidatesPerFile: 3)
        #expect(Set(capped.map(\.library)) == ["l4", "l3", "l5"])
        #expect(capped.map(\.library) == ["l3", "l4", "l5"])
        let all = CrossMatch.candidatePairs(library: library, folder: [file("f", 41)], maxCandidatesPerFile: nil)
        #expect(all.count == 10)
    }

    @Test("бібліотека не мусить бути відсортованою")
    func unsortedLibrary() {
        let found = pairs([lib("late", 5000), lib("hit", 10), lib("early", -5000)], [file("f", 0)])
        #expect(found == [.init(library: "hit", folder: "f")])
    }

    @Test("файл приєднується до найсхожішого фото, а не до всіх схожих")
    func bestMatchOnly() {
        let candidate = [CrossMatch.Pair(library: "a", folder: "f"), .init(library: "b", folder: "f")]
        let d: [CrossMatch.Pair: Float] = [candidate[0]: 0.4, candidate[1]: 0.1]
        let groups = CrossMatch.groups(pairs: candidate, threshold: 0.5) { d[$0] }
        #expect(groups == [.init(library: "b", folder: ["f"])])
    }

    @Test("кілька копій одного фото — одна група; поріг і невідома відстань відсікають")
    func grouping() {
        let p = [CrossMatch.Pair(library: "a", folder: "f1"), .init(library: "a", folder: "f2"),
                 .init(library: "b", folder: "f3"), .init(library: "c", folder: "f4")]
        let d: [CrossMatch.Pair: Float] = [p[0]: 0.1, p[1]: 0.2, p[2]: 0.9]
        let groups = CrossMatch.groups(pairs: p, threshold: 0.5) { d[$0] }
        #expect(groups == [.init(library: "a", folder: ["f1", "f2"])])
    }

    private func candidate(_ id: String, pixels: Int, favorite: Bool = false) -> AutoMark.Candidate {
        AutoMark.Candidate(id: id, pixels: pixels, bytes: 100, date: t0, isFavorite: favorite, quality: nil)
    }

    @Test("пріоритет боку обмежує переможця, без пріоритету — найкраща копія")
    func sidePriority() {
        let library = [candidate("photo", pixels: 100)]
        let folder = [candidate("file", pixels: 400)]
        let none = CrossMatch.keep(library: library, folder: folder, rule: .resolution, keepFavorites: false, priority: .none)
        #expect(none.best == "file" && none.keep == ["file"])
        let lib = CrossMatch.keep(library: library, folder: folder, rule: .resolution, keepFavorites: false, priority: .library)
        #expect(lib.best == "photo" && lib.keep == ["photo"])
        // Немає копій пріоритетного боку — обирається серед усіх.
        let empty = CrossMatch.keep(library: [], folder: folder, rule: .resolution, keepFavorites: false, priority: .library)
        #expect(empty.best == "file")
    }

    @Test("обране в Photos лишається разом із найкращою копією")
    func favorites() {
        let library = [candidate("fav", pixels: 100, favorite: true)]
        let folder = [candidate("file", pixels: 400)]
        let result = CrossMatch.keep(library: library, folder: folder, rule: .resolution, keepFavorites: true, priority: .none)
        #expect(result.keep == ["fav", "file"])
    }
}
