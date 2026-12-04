import Foundation

/// Зображення з папки на диску (для порівняння з бібліотекою).
struct FolderItem: Identifiable, Hashable, Sendable {
    let url: URL
    /// Ключ для кешів відбитків і якості: змінений файл (інший розмір чи час зміни) аналізується заново.
    let key: String
    /// Дата зйомки; nil — немає ні EXIF, ні дати файлу.
    let date: Date?
    let precision: CrossMatch.DatePrecision
    let pixelWidth: Int
    let pixelHeight: Int
    let bytes: Int64

    var id: String { key }
    var pixels: Int { pixelWidth * pixelHeight }
    var name: String { url.lastPathComponent }

    var candidate: AutoMark.Candidate {
        AutoMark.Candidate(id: key, pixels: pixels, bytes: bytes, date: date, isFavorite: false, quality: nil)
    }

    static func key(path: String, modified: Date, bytes: Int64) -> String {
        "file:\(path)|\(Int64(modified.timeIntervalSince1970))|\(bytes)"
    }

    /// Шлях відносно вибраної папки (для підпису).
    func relativePath(to root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(rootPath) else { return path }
        return String(path.dropFirst(rootPath.count).drop { $0 == "/" })
    }
}

/// Дата зйомки з EXIF.
enum ExifDate {
    /// `DateTimeOriginal` виду «2024:07:15 18:30:05» і, якщо є, `OffsetTimeOriginal` виду «+03:00».
    /// Без зміщення дата читається як UTC і позначається `.localNoZone`: від справжньої вона
    /// відрізняється на зсув часового поясу, і CrossMatch це враховує.
    static func parse(_ value: String, offset: String?) -> (date: Date, precision: CrossMatch.DatePrecision)? {
        let parts = value.trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0 == ":" || $0 == " " || $0 == "-" || $0 == "T" })
            .prefix(6)
            .compactMap { Int($0) }
        guard parts.count == 6, parts[0] > 1900 else { return nil }
        var components = DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                        hour: parts[3], minute: parts[4], second: parts[5])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        components.calendar = calendar
        guard components.isValidDate(in: calendar), let local = calendar.date(from: components) else { return nil }
        if let offset, let seconds = offsetSeconds(offset) {
            return (local.addingTimeInterval(-TimeInterval(seconds)), .absolute)
        }
        return (local, .localNoZone)
    }

    /// «+03:00», «-05:30», «+0300» → секунди.
    static func offsetSeconds(_ value: String) -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard let sign = trimmed.first, sign == "+" || sign == "-" else { return nil }
        let digits = trimmed.dropFirst().filter(\.isNumber)
        guard digits.count == 4, let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)),
              hours <= 14, minutes < 60 else { return nil }
        let total = hours * 3600 + minutes * 60
        return sign == "-" ? -total : total
    }
}
