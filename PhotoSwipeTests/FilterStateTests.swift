import Foundation
import Photos
import Testing

/// Фільтр: межі періодів, предикати PhotoKit, сортування, збереження між запусками.
@Suite("FilterState")
struct FilterStateTests {
    /// Фіксований календар, щоб тести не залежали від часового поясу Мака.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Kyiv")!
        return calendar
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        Self.calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    /// Предикат перевіряється на словнику з тими ж ключами, що й у PHAsset.
    private func matches(_ filter: FilterState, mediaType: PHAssetMediaType,
                         duration: Double = 0, created: Date) -> Bool {
        let predicate = filter.fetchOptions(calendar: Self.calendar).predicate!
        let object: NSDictionary = [
            "mediaType": mediaType.rawValue,
            "duration": duration,
            "creationDate": created,
        ]
        return predicate.evaluate(with: object)
    }

    // MARK: - Типові значення

    @Test("типовий фільтр: усе, увесь час, від старих, без порогів")
    func defaults() {
        let filter = FilterState()
        #expect(filter.kind == .all)
        #expect(filter.period == .any)
        #expect(filter.order == .oldestFirst)
        #expect(filter.minBytes == nil)
        #expect(filter.minDuration == nil)
        #expect(!filter.needsSizes)
        #expect(filter.smartAlbum == nil)
    }

    // MARK: - Періоди

    @Test("увесь час — без меж")
    func anyPeriodHasNoBounds() {
        #expect(FilterState().dateBounds(calendar: Self.calendar) == nil)
    }

    @Test("рік — з 1 січня до 1 січня наступного")
    func yearBounds() throws {
        var filter = FilterState()
        filter.period = .year(2019)
        let (start, end) = try #require(filter.dateBounds(calendar: Self.calendar))
        #expect(start == date(2019, 1, 1))
        #expect(end == date(2020, 1, 1))
    }

    @Test("діапазон включає обидва дні повністю")
    func rangeIsInclusive() throws {
        var filter = FilterState()
        filter.period = .range(from: date(2024, 3, 10, 15, 30), to: date(2024, 3, 12, 9))
        let (start, end) = try #require(filter.dateBounds(calendar: Self.calendar))
        #expect(start == date(2024, 3, 10))
        #expect(end == date(2024, 3, 13))
    }

    @Test("переплутані дати діапазону впорядковуються")
    func reversedRangeIsNormalized() throws {
        var filter = FilterState()
        filter.period = .range(from: date(2024, 3, 12), to: date(2024, 3, 10))
        let (start, end) = try #require(filter.dateBounds(calendar: Self.calendar))
        #expect(start == date(2024, 3, 10))
        #expect(end == date(2024, 3, 13))
    }

    @Test("один день: від початку до кінця доби")
    func singleDayRange() throws {
        var filter = FilterState()
        filter.period = .range(from: date(2024, 2, 29, 23, 59), to: date(2024, 2, 29, 0, 1))
        let (start, end) = try #require(filter.dateBounds(calendar: Self.calendar))
        #expect(start == date(2024, 2, 29))
        #expect(end == date(2024, 3, 1))
    }

    // MARK: - Предикат

    @Test("тип: усе / фото / відео відбирають правильні mediaType")
    func mediaTypePredicate() {
        let now = date(2024, 5, 1)
        var filter = FilterState()

        filter.kind = .all
        #expect(matches(filter, mediaType: .image, created: now))
        #expect(matches(filter, mediaType: .video, created: now))
        #expect(!matches(filter, mediaType: .audio, created: now))

        filter.kind = .photos
        #expect(matches(filter, mediaType: .image, created: now))
        #expect(!matches(filter, mediaType: .video, created: now))

        filter.kind = .videos
        #expect(!matches(filter, mediaType: .image, created: now))
        #expect(matches(filter, mediaType: .video, created: now))
    }

    @Test("скріншоти й Live Photos — з смарт-альбому, лише фото",
          arguments: [(FilterState.MediaKind.screenshots, PHAssetCollectionSubtype.smartAlbumScreenshots),
                      (.livePhotos, .smartAlbumLivePhotos)])
    func smartAlbumKinds(kind: FilterState.MediaKind, album: PHAssetCollectionSubtype) {
        var filter = FilterState()
        filter.kind = kind
        #expect(filter.smartAlbum == album)
        #expect(matches(filter, mediaType: .image, created: date(2024, 5, 1)))
        #expect(!matches(filter, mediaType: .video, created: date(2024, 5, 1)))
    }

    @Test("рік у предикаті: межі напіввідкриті")
    func yearPredicate() {
        var filter = FilterState()
        filter.period = .year(2019)
        #expect(!matches(filter, mediaType: .image, created: date(2018, 12, 31, 23, 59)))
        #expect(matches(filter, mediaType: .image, created: date(2019, 1, 1)))
        #expect(matches(filter, mediaType: .image, created: date(2019, 12, 31, 23, 59)))
        #expect(!matches(filter, mediaType: .image, created: date(2020, 1, 1)))
    }

    @Test("тривалість від: коротші відео й фото відпадають")
    func minDurationPredicate() {
        var filter = FilterState()
        filter.minDuration = 60
        let now = date(2024, 5, 1)
        #expect(matches(filter, mediaType: .video, duration: 60, created: now))
        #expect(matches(filter, mediaType: .video, duration: 600, created: now))
        #expect(!matches(filter, mediaType: .video, duration: 59.9, created: now))
        #expect(!matches(filter, mediaType: .image, duration: 0, created: now))
    }

    @Test("розмір не потрапляє в предикат (PhotoKit його не вміє), але вимагає розмірів")
    func minBytesNeedsSizes() {
        var filter = FilterState()
        filter.minBytes = FilterState.minBytesPresets[0]
        #expect(filter.needsSizes)
        #expect(!filter.fetchOptions(calendar: Self.calendar).predicate!.predicateFormat.contains("size"))
    }

    // MARK: - Сортування

    @Test("сортування за датою відповідає порядку",
          arguments: [(FilterState.Order.oldestFirst, true), (.newestFirst, false), (.largestFirst, false), (.junkFirst, false)])
    func sortDescriptor(order: FilterState.Order, ascending: Bool) throws {
        var filter = FilterState()
        filter.order = order
        let sort = try #require(filter.fetchOptions(calendar: Self.calendar).sortDescriptors?.first)
        #expect(sort.key == "creationDate")
        #expect(sort.ascending == ascending)
        #expect(filter.needsSizes == (order == .largestFirst))
    }

    @Test("усі фото й відео — від старих, без звуку")
    func allMediaOptions() throws {
        let options = FilterState.allMediaOptions()
        #expect(options.sortDescriptors?.first?.ascending == true)
        let predicate = try #require(options.predicate)
        #expect(predicate.evaluate(with: ["mediaType": PHAssetMediaType.video.rawValue] as NSDictionary))
        #expect(!predicate.evaluate(with: ["mediaType": PHAssetMediaType.audio.rawValue] as NSDictionary))
    }

    // MARK: - Збереження між запусками

    @Test("кодування й декодування зберігає всі поля")
    func codableRoundTrip() throws {
        var filter = FilterState()
        filter.kind = .videos
        filter.period = .range(from: date(2023, 1, 1), to: date(2023, 6, 30))
        filter.order = .largestFirst
        filter.minBytes = 500_000_000
        filter.minDuration = 180

        let data = try JSONEncoder().encode(filter)
        #expect(try JSONDecoder().decode(FilterState.self, from: data) == filter)
    }

    @Test("рік кодується й декодується", arguments: [FilterState.Period.any, .year(2015)])
    func periodRoundTrip(period: FilterState.Period) throws {
        var filter = FilterState()
        filter.period = period
        let data = try JSONEncoder().encode(filter)
        #expect(try JSONDecoder().decode(FilterState.self, from: data).period == period)
    }

    @Test("старий збережений фільтр без порогів читається")
    func decodesLegacyJSON() throws {
        let json = #"{"kind":"videos","period":{"any":{}},"order":"largestFirst"}"#
        let filter = try JSONDecoder().decode(FilterState.self, from: Data(json.utf8))
        #expect(filter.kind == .videos)
        #expect(filter.order == .largestFirst)
        #expect(filter.minBytes == nil)
        #expect(filter.minDuration == nil)
    }

    @Test("фільтр без нових полів (рішення, альбом, якість) читається з типовими значеннями")
    func decodesFilterWithoutNewFields() throws {
        let json = #"{"kind":"photos","period":{"year":{"_0":2019}},"order":"newestFirst","minBytes":10000000}"#
        let filter = try JSONDecoder().decode(FilterState.self, from: Data(json.utf8))
        #expect(filter.kind == .photos)
        #expect(filter.period == .year(2019))
        #expect(filter.minBytes == 10_000_000)
        #expect(filter.decision == .all)
        #expect(filter.albumId == nil)
        #expect(filter.quality == .any)
    }

    @Test("невідомі значення з новішої версії читаються як типові")
    func decodesUnknownValues() throws {
        let json = #"{"kind":"holograms","order":"byMood","decision":"maybe","quality":"great"}"#
        let filter = try JSONDecoder().decode(FilterState.self, from: Data(json.utf8))
        #expect(filter == FilterState())
    }

    @Test("нові поля кодуються й декодуються")
    func newFieldsRoundTrip() throws {
        var filter = FilterState()
        filter.kind = .bursts
        filter.decision = .queued
        filter.albumId = "ABC/L0/040"
        filter.quality = .suspicious
        filter.order = .junkFirst
        let data = try JSONEncoder().encode(filter)
        #expect(try JSONDecoder().decode(FilterState.self, from: data) == filter)
    }

    // MARK: - Нові типи

    @Test("нові типи беруться з відповідних смарт-альбомів",
          arguments: [(FilterState.MediaKind.selfies, PHAssetCollectionSubtype.smartAlbumSelfPortraits),
                      (.panoramas, .smartAlbumPanoramas),
                      (.bursts, .smartAlbumBursts),
                      (.slomo, .smartAlbumSlomoVideos),
                      (.hidden, .smartAlbumAllHidden)])
    func newSmartAlbums(kind: FilterState.MediaKind, album: PHAssetCollectionSubtype) {
        var filter = FilterState()
        filter.kind = kind
        #expect(filter.smartAlbum == album)
    }

    @Test("сповільнені — лише відео, панорами — лише фото, приховані — обидва")
    func newKindsMediaTypes() {
        let now = date(2024, 5, 1)
        var filter = FilterState()
        filter.kind = .slomo
        #expect(matches(filter, mediaType: .video, created: now))
        #expect(!matches(filter, mediaType: .image, created: now))
        filter.kind = .panoramas
        #expect(matches(filter, mediaType: .image, created: now))
        #expect(!matches(filter, mediaType: .video, created: now))
        filter.kind = .hidden
        #expect(matches(filter, mediaType: .image, created: now))
        #expect(matches(filter, mediaType: .video, created: now))
    }

    @Test("Burst показує всі кадри серії, «Приховані» — приховані елементи")
    func burstAndHiddenOptions() {
        var filter = FilterState()
        #expect(!filter.fetchOptions().includeAllBurstAssets)
        #expect(!filter.fetchOptions().includeHiddenAssets)
        filter.kind = .bursts
        #expect(filter.fetchOptions().includeAllBurstAssets)
        filter.kind = .hidden
        #expect(filter.fetchOptions().includeHiddenAssets)
    }

    @Test("в альбомі тип відбирається за підтипом, поза альбомом — ні")
    func subtypePredicateOnlyInAlbum() {
        var filter = FilterState()
        filter.kind = .screenshots
        #expect(!filter.fetchOptions().predicate!.predicateFormat.contains("mediaSubtypes"))
        filter.albumId = "album"
        let predicate = filter.fetchOptions().predicate!
        let screenshot: NSDictionary = ["mediaType": PHAssetMediaType.image.rawValue,
                                        "mediaSubtypes": PHAssetMediaSubtype.photoScreenshot.rawValue]
        let photo: NSDictionary = ["mediaType": PHAssetMediaType.image.rawValue, "mediaSubtypes": 0]
        #expect(predicate.evaluate(with: screenshot))
        #expect(!predicate.evaluate(with: photo))
    }

    // MARK: - Рішення і якість

    @Test("фільтр за рішенням відбирає потрібні види")
    func decisionFilterMatches() {
        typealias D = FilterState.DecisionFilter
        let all: [Decision.Kind?] = [nil, .keep, .delete, .favorite, .skip]
        #expect(all.allSatisfy { D.all.matches($0) })
        #expect(all.filter { D.queued.matches($0) } == [.delete])
        #expect(all.filter { D.deferred.matches($0) } == [.skip])
        #expect(all.filter { D.favorite.matches($0) } == [.favorite])
        #expect(all.filter { D.kept.matches($0) } == [.keep])
        #expect(all.filter { D.reviewed.matches($0) } == [.keep, .delete, .favorite])
    }

    @Test("аналіз якості потрібен для фільтра якості й порядку «спершу сміття»")
    func needsQuality() {
        var filter = FilterState()
        #expect(!filter.needsQuality)
        filter.quality = .suspicious
        #expect(filter.needsQuality)
        filter.quality = .any
        filter.order = .junkFirst
        #expect(filter.needsQuality)
        #expect(!filter.needsSizes)
    }

    // MARK: - Тексти

    @Test("опис фільтра для підтверджень")
    func summary() {
        var filter = FilterState()
        #expect(filter.summary == "Усе")
        filter.kind = .screenshots
        filter.period = .year(2019)
        filter.minDuration = 600
        #expect(filter.summary == "Тільки скріншоти · 2019 · від 10 хв")
    }

    @Test("тривалість: секунди до хвилини, далі хвилини",
          arguments: [(30.0, "30 с"), (59.0, "59 с"), (60.0, "1 хв"), (600.0, "10 хв")])
    func formatDuration(seconds: Double, text: String) {
        #expect(FilterState.formatDuration(seconds) == text)
    }

    @Test("пороги розміру в десяткових одиницях, як і підписи")
    func bytePresetsAreDecimal() {
        #expect(FilterState.minBytesPresets == [10_000_000, 50_000_000, 100_000_000, 500_000_000, 1_000_000_000])
    }
}
