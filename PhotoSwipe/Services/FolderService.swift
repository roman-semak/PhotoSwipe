import AppKit
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// Робота з папкою на диску (зокрема на зовнішньому SSD): вибір і доступ у sandbox,
/// обхід зображень, метадані й мініатюри через ImageIO, переміщення в Кошик і назад.
enum FolderService {
    private static let bookmarkKey = "compareFolderBookmark"
    private static let log = Logger(subsystem: "local.photoswipe.PhotoSwipe", category: "folder")

    // MARK: - Доступ

    /// Діалог вибору папки. Доступ до вибраної папки sandbox дає одразу.
    @MainActor
    static func pickFolder(startingAt current: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Порівняти"
        panel.message = "Виберіть папку з фото, яку порівняти з бібліотекою Photos"
        panel.directoryURL = current
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        saveBookmark(for: url)
        return url
    }

    /// Запамʼятовує папку між запусками (security-scoped bookmark).
    static func saveBookmark(for url: URL) {
        do {
            let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: bookmarkKey)
        } catch {
            log.error("bookmark save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    enum RestoreResult {
        case none
        case available(URL)
        /// Папку запамʼятовано, але зараз її немає (SSD відключено, папку видалено чи перейменовано).
        case unavailable(String)
    }

    /// Папка з попереднього запуску. Доступ до неї треба відкрити `startAccessingSecurityScopedResource`.
    static func restoreFolder() -> RestoreResult {
        guard let data = UserDefaults.standard.data(forKey: bookmarkKey) else { return .none }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return .unavailable("Папку з минулого разу не знайдено. Можливо, диск відключено.")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .unavailable("Папка «\(url.lastPathComponent)» зараз недоступна. Можливо, диск відключено.")
        }
        if stale, url.startAccessingSecurityScopedResource() {
            saveBookmark(for: url)
            url.stopAccessingSecurityScopedResource()
        }
        return .available(url)
    }

    // MARK: - Обхід

    struct ScanResult: Sendable {
        var items: [FolderItem]
        /// Файли, які не вдалося прочитати як зображення.
        var unreadable: Int
    }

    /// Усі зображення в папці й підпапках. Приховані файли й пакети (зокрема .photoslibrary) пропускаються.
    /// Викликати не з головного потоку: читає метадані кожного файлу.
    static func scan(_ root: URL, progress: @Sendable (Int) -> Void) -> ScanResult {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentTypeKey, .fileSizeKey,
                                      .contentModificationDateKey, .creationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return ScanResult(items: [], unreadable: 0) }

        var items: [FolderItem] = []
        var unreadable = 0
        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let type = values.contentType, type.conforms(to: .image) else { continue }
            if let item = item(at: url, values: values) {
                items.append(item)
                if items.count % 100 == 0 { progress(items.count) }
            } else {
                unreadable += 1
            }
        }
        progress(items.count)
        return ScanResult(items: items, unreadable: unreadable)
    }

    private static func item(at url: URL, values: URLResourceValues) -> FolderItem? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard width > 0, height > 0 else { return nil }

        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        // Дата зйомки: DateTimeOriginal, далі DateTimeDigitized, і лише потім TIFF DateTime (це час
        // останньої зміни файлу, тому найменш надійний). Рядок, який не розбирається, пропускається.
        let dateCandidates: [(value: String?, offset: String?)] = [
            (exif?[kCGImagePropertyExifDateTimeOriginal] as? String, exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String),
            (exif?[kCGImagePropertyExifDateTimeDigitized] as? String, exif?[kCGImagePropertyExifOffsetTimeDigitized] as? String),
            (tiff?[kCGImagePropertyTIFFDateTime] as? String, nil),
        ]
        var date: Date?
        var precision = CrossMatch.DatePrecision.approximate
        for candidate in dateCandidates {
            guard let value = candidate.value, let parsed = ExifDate.parse(value, offset: candidate.offset) else { continue }
            date = parsed.date
            precision = parsed.precision
            break
        }
        if date == nil {
            // Без EXIF — дата файлу, найраніша з доступних (копіювання оновлює дату створення).
            date = [values.creationDate, values.contentModificationDate].compactMap { $0 }.min()
        }
        let bytes = Int64(values.fileSize ?? 0)
        let modified = values.contentModificationDate ?? .distantPast
        return FolderItem(url: url, key: FolderItem.key(path: url.path, modified: modified, bytes: bytes),
                          date: date, precision: precision, pixelWidth: width, pixelHeight: height, bytes: bytes)
    }

    // MARK: - Зображення

    /// Мініатюра з урахуванням орієнтації EXIF. `side` — найбільша сторона в пікселях.
    static func thumbnail(_ url: URL, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: - Кошик

    struct TrashedFile: Codable, Sendable {
        let original: URL
        let inTrash: URL
    }

    struct TrashResult: Sendable {
        var moved: [TrashedFile]
        var failed: [(url: URL, reason: String)]
    }

    /// Переміщує файли в Кошик Finder. Звідти їх можна повернути (`restore`) або вручну.
    static func trash(_ urls: [URL]) -> TrashResult {
        var result = TrashResult(moved: [], failed: [])
        for url in urls {
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
                if let inTrash = resulting as URL? {
                    result.moved.append(TrashedFile(original: url, inTrash: inTrash))
                }
            } catch {
                result.failed.append((url, error.localizedDescription))
            }
        }
        appendLog(result.moved)
        log.info("trash: \(result.moved.count, privacy: .public) moved, \(result.failed.count, privacy: .public) failed")
        return result
    }

    /// Повертає файли з Кошика на старі місця. Повертає ті, які повернути не вдалося.
    @discardableResult
    static func restore(_ files: [TrashedFile]) -> [TrashedFile] {
        var failed: [TrashedFile] = []
        for file in files {
            do {
                try FileManager.default.createDirectory(at: file.original.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: file.inTrash, to: file.original)
            } catch {
                log.error("restore failed: \(error.localizedDescription, privacy: .public)")
                failed.append(file)
            }
        }
        return failed
    }

    /// Журнал переміщень у Кошик (trash-log.jsonl поруч із рішеннями): що й куди переміщено.
    private static func appendLog(_ moved: [TrashedFile]) {
        guard !moved.isEmpty else { return }
        let url = DecisionStore.defaultURL().deletingLastPathComponent().appending(path: "trash-log.jsonl")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        struct Line: Encodable { let at: Date; let original: String; let inTrash: String }
        var data = Data()
        for file in moved {
            if let line = try? encoder.encode(Line(at: .now, original: file.original.path, inTrash: file.inTrash.path)) {
                data.append(line)
                data.append(0x0A)
            }
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }
}
