import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// Дата зйомки з EXIF і обхід папки з зображеннями.
@Suite("FolderScan")
struct FolderScanTests {
    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date {
        utc.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    @Test("EXIF зі зміщенням — абсолютний час")
    func withOffset() {
        let parsed = ExifDate.parse("2024:07:15 18:30:05", offset: "+03:00")
        #expect(parsed?.date == date(2024, 7, 15, 15, 30, 5))
        #expect(parsed?.precision == .absolute)
        #expect(ExifDate.parse("2024:07:15 18:30:05", offset: "-05:30")?.date == date(2024, 7, 16, 0, 0, 5))
    }

    @Test("EXIF без зміщення — місцевий час, позначений як без поясу")
    func withoutOffset() {
        let parsed = ExifDate.parse("2024:07:15 18:30:05", offset: nil)
        #expect(parsed?.date == date(2024, 7, 15, 18, 30, 5))
        #expect(parsed?.precision == .localNoZone)
    }

    @Test("порожня чи зіпсована дата не читається")
    func invalid() {
        #expect(ExifDate.parse("0000:00:00 00:00:00", offset: nil) == nil)
        #expect(ExifDate.parse("    :  :     :  :  ", offset: nil) == nil)
        #expect(ExifDate.parse("2024:13:40 10:00:00", offset: nil) == nil)
        #expect(ExifDate.offsetSeconds("03:00") == nil)
        #expect(ExifDate.offsetSeconds("+0330") == 12600)
    }

    // MARK: - Обхід

    private func writeJPEG(_ url: URL, width: Int, height: Int, exifDate: String?, offset: String? = nil) throws {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var exif: [CFString: Any] = [:]
        if let exifDate { exif[kCGImagePropertyExifDateTimeOriginal] = exifDate }
        if let offset { exif[kCGImagePropertyExifOffsetTimeOriginal] = offset }
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test("обхід: зображення з підпапок, без прихованих і не-зображень; дати й розміри")
    func scan() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "PhotoSwipeTests-\(UUID().uuidString)")
        let sub = root.appending(path: "2024/липень")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeJPEG(root.appending(path: "a.jpg"), width: 40, height: 30, exifDate: "2024:07:15 18:30:05", offset: "+03:00")
        try writeJPEG(sub.appending(path: "b.jpg"), width: 20, height: 10, exifDate: "2024:07:16 09:00:00")
        try writeJPEG(sub.appending(path: "c.jpg"), width: 10, height: 10, exifDate: nil)
        try writeJPEG(root.appending(path: ".hidden.jpg"), width: 10, height: 10, exifDate: nil)
        try Data("не фото".utf8).write(to: root.appending(path: "notes.txt"))
        try Data("зіпсоване".utf8).write(to: root.appending(path: "broken.jpg"))

        let result = FolderService.scan(root) { _ in }
        let byName = Dictionary(uniqueKeysWithValues: result.items.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["a.jpg", "b.jpg", "c.jpg"])
        #expect(result.unreadable == 1)

        #expect(byName["a.jpg"]?.date == date(2024, 7, 15, 15, 30, 5))
        #expect(byName["a.jpg"]?.precision == .absolute)
        #expect(byName["a.jpg"]?.pixels == 1200)
        #expect(byName["b.jpg"]?.precision == .localNoZone)
        #expect(byName["c.jpg"]?.precision == .approximate)
        #expect(byName["c.jpg"]?.date != nil)
        #expect(byName["b.jpg"]?.relativePath(to: root) == "2024/липень/b.jpg")

        let thumb = FolderService.thumbnail(root.appending(path: "a.jpg"), side: 20)
        #expect(thumb.map { max($0.width, $0.height) } == 20)
    }

    @Test("перед Кошиком: змінені після пошуку й зниклі файли пропускаються")
    func changedFilesSkipped() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "PhotoSwipeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeJPEG(root.appending(path: "same.jpg"), width: 10, height: 10, exifDate: "2024:07:15 18:30:05")
        try writeJPEG(root.appending(path: "edited.jpg"), width: 10, height: 10, exifDate: "2024:07:15 18:30:05")
        try writeJPEG(root.appending(path: "gone.jpg"), width: 10, height: 10, exifDate: "2024:07:15 18:30:05")
        let items = Dictionary(uniqueKeysWithValues: FolderService.scan(root) { _ in }.items.map { ($0.name, $0) })
        let same = try #require(items["same.jpg"])
        let edited = try #require(items["edited.jpg"])
        let gone = try #require(items["gone.jpg"])

        #expect(FolderService.currentKey(of: same.url) == same.key)
        #expect(FolderService.isUnchanged(same))

        // Інший розмір файлу → інший ключ.
        let handle = try FileHandle(forWritingTo: edited.url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0, 0, 0]))
        try handle.close()
        #expect(!FolderService.isUnchanged(edited))

        // Інший час зміни при тому ж розмірі → теж інший ключ.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)],
                                              ofItemAtPath: same.url.path)
        #expect(!FolderService.isUnchanged(same))

        try FileManager.default.removeItem(at: gone.url)
        #expect(FolderService.currentKey(of: gone.url) == nil)

        // Жоден файл не тих самих — у Кошик нічого не йде.
        let result = FolderService.trash([same, edited, gone])
        #expect(result.moved.isEmpty)
        #expect(result.failed.isEmpty)
        #expect(Set(result.skipped) == [same.url, edited.url, gone.url])
        #expect(FileManager.default.fileExists(atPath: edited.url.path))
    }

    @Test("TrashedFile без bookmark читається зі старого формату")
    func trashedFileDecoding() throws {
        let json = #"{"original":"file:///a/b.jpg","inTrash":"file:///Users/x/.Trash/b.jpg"}"#
        let file = try JSONDecoder().decode(FolderService.TrashedFile.self, from: Data(json.utf8))
        #expect(file.trashBookmark == nil)
        #expect(file.original.lastPathComponent == "b.jpg")
    }
}
