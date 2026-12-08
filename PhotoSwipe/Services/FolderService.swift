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
        /// Security-scoped bookmark файлу в Кошику, якщо sandbox дозволив його створити:
        /// дає доступ до файлу в Кошику, навіть коли доступу до самого Кошика немає.
        var trashBookmark: Data?
    }

    /// Папка, з якої переміщено файли: доступ sandbox до неї потрібен, щоб повернути їх на місце.
    /// Bookmark переживає «Інша папка…» (FolderCompare тоді закриває доступ до старої папки).
    struct Scope: Sendable {
        let root: URL
        let bookmark: Data?

        /// Створювати, поки доступ до `root` відкрито.
        init(root: URL) {
            self.root = root
            bookmark = try? root.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil,
                                              relativeTo: nil)
        }

        /// Відкриває доступ до папки; повертає URL, для якого потім викликати `stopAccessingSecurityScopedResource`.
        func startAccessing() -> URL? {
            var url = root
            if let bookmark {
                var stale = false
                if let resolved = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                                           relativeTo: nil, bookmarkDataIsStale: &stale) {
                    url = resolved
                }
            }
            return url.startAccessingSecurityScopedResource() ? url : nil
        }
    }

    struct TrashResult: Sendable {
        var moved: [TrashedFile] = []
        var failed: [(url: URL, reason: String)] = []
        /// Файли, які змінились, перемістились або зникли після пошуку: їх не чіпали.
        var skipped: [URL] = []
    }

    /// Ключ файлу за поточними метаданими (як `FolderItem.key`); nil — файлу вже немає.
    static func currentKey(of url: URL) -> String? {
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true else { return nil }
        return FolderItem.key(path: url.path, modified: values.contentModificationDate ?? .distantPast,
                              bytes: Int64(values.fileSize ?? 0))
    }

    /// Чи файл той самий, що знайшов пошук (не змінений і не зниклий).
    static func isUnchanged(_ file: FolderItem) -> Bool {
        currentKey(of: file.url) == file.key
    }

    /// Переміщує файли в Кошик Finder. Звідти їх можна повернути (`restore`) або вручну.
    /// Файли, що змінились після пошуку, пропускаються (`skipped`). Викликати не з головного потоку.
    static func trash(_ files: [FolderItem]) -> TrashResult {
        var result = TrashResult()
        for file in files {
            guard isUnchanged(file) else {
                result.skipped.append(file.url)
                continue
            }
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: file.url, resultingItemURL: &resulting)
                if let inTrash = resulting as URL? {
                    let bookmark = try? inTrash.bookmarkData(options: .withSecurityScope,
                                                             includingResourceValuesForKeys: nil, relativeTo: nil)
                    result.moved.append(TrashedFile(original: file.url, inTrash: inTrash, trashBookmark: bookmark))
                }
            } catch {
                result.failed.append((file.url, error.localizedDescription))
            }
        }
        appendLog(result.moved, action: "trash")
        log.info("trash: \(result.moved.count, privacy: .public) moved, \(result.failed.count, privacy: .public) failed, \(result.skipped.count, privacy: .public) skipped")
        return result
    }

    struct RestoreOutcome: Sendable {
        var restored: [TrashedFile] = []
        var failed: [TrashedFile] = []
        /// Причина першої невдачі (для повідомлення).
        var reason: String?
    }

    /// Повертає файли з Кошика на старі місця, відкривши доступ sandbox до папки `scope`.
    /// Викликати не з головного потоку.
    static func restore(_ files: [TrashedFile], scope: Scope?) -> RestoreOutcome {
        let root = scope?.startAccessing()
        defer { root?.stopAccessingSecurityScopedResource() }
        var outcome = RestoreOutcome()
        for file in files {
            var source = file.inTrash
            var sourceAccess = false
            if let bookmark = file.trashBookmark {
                var stale = false
                if let resolved = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                                           relativeTo: nil, bookmarkDataIsStale: &stale) {
                    source = resolved
                    sourceAccess = resolved.startAccessingSecurityScopedResource()
                }
            }
            defer { if sourceAccess { source.stopAccessingSecurityScopedResource() } }
            do {
                try FileManager.default.createDirectory(at: file.original.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: source, to: file.original)
                outcome.restored.append(file)
            } catch {
                log.error("restore failed: \(error.localizedDescription, privacy: .public)")
                outcome.failed.append(file)
                if outcome.reason == nil { outcome.reason = error.localizedDescription }
            }
        }
        appendLog(outcome.restored, action: "restore")
        log.info("restore: \(outcome.restored.count, privacy: .public) restored, \(outcome.failed.count, privacy: .public) failed")
        return outcome
    }

    /// Журнал (trash-log.jsonl поруч із рішеннями): що переміщено в Кошик («trash») і повернуто («restore»).
    private static func appendLog(_ files: [TrashedFile], action: String) {
        guard !files.isEmpty else { return }
        let url = DecisionStore.defaultURL().deletingLastPathComponent().appending(path: "trash-log.jsonl")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        struct Line: Encodable { let at: Date; let action: String; let original: String; let inTrash: String }
        var data = Data()
        for file in files {
            let line = Line(at: .now, action: action, original: file.original.path, inTrash: file.inTrash.path)
            if let encoded = try? encoder.encode(line) {
                data.append(encoded)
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
