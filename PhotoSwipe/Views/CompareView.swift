import Photos
import SwiftUI

/// Кадр для попарного порівняння: фото з бібліотеки Photos або файл із папки на диску.
struct CompareItem: Identifiable {
    enum Source {
        case library(PHAsset)
        case file(URL)
    }

    let id: String
    let source: Source
    let dimensions: String
    let pixels: Int
    /// Довша сторона кадру в пікселях (не залежить від орієнтації).
    let longSide: Int
    let bytes: Int64
    let quality: QualityMetrics?
    let date: Date?
    /// Бейдж джерела («Photos» / «Папка»), коли поруч кадри з різних джерел; nil — без бейджа.
    var showsSourceBadge = false
    /// Підпис під метаданими (ім'я файлу чи шлях); nil — без підпису.
    var path: String?

    var isLibrary: Bool { if case .library = source { true } else { false } }

    init(_ item: ReviewModel.SeriesItem) {
        id = item.id
        source = .library(item.asset)
        dimensions = "\(item.asset.pixelWidth)×\(item.asset.pixelHeight)"
        pixels = item.pixels
        longSide = max(item.asset.pixelWidth, item.asset.pixelHeight)
        bytes = item.bytes
        quality = item.quality
        date = item.asset.creationDate
    }

    /// Копія з вікна «Порівняти з папкою»: з бейджем джерела й шляхом файлу.
    init(_ item: FolderCompare.Item, root: URL?) {
        id = item.id
        switch item.source {
        case let .library(photo):
            source = .library(photo.asset)
            longSide = max(photo.asset.pixelWidth, photo.asset.pixelHeight)
        case let .folder(file):
            source = .file(file.url)
            longSide = max(file.pixelWidth, file.pixelHeight)
        }
        dimensions = item.dimensions
        pixels = item.pixels
        bytes = item.bytes
        quality = item.quality
        date = item.date
        showsSourceBadge = true
        path = item.location(root: root)
    }
}

/// Попарне порівняння кадрів серії, як турнір: зліва найкращий досі, справа наступний претендент.
/// ← лишає лівий, → правий (він стає найкращим), ↑ обидва. Зум спільний для обох панелей.
struct CompareView: View {
    let items: [CompareItem]
    /// Переможці (кадри, які залишити) або nil, якщо порівняння перервано.
    let onFinish: (Set<String>?) -> Void

    @State private var leader = 0
    @State private var challenger = 1
    @State private var keptToo: Set<String> = []
    @State private var zoom = ZoomState()
    @FocusState private var isFocused: Bool

    init(items: [CompareItem], onFinish: @escaping (Set<String>?) -> Void) {
        self.items = items
        self.onFinish = onFinish
    }

    init(items: [ReviewModel.SeriesItem], onFinish: @escaping (Set<String>?) -> Void) {
        self.init(items: items.map(CompareItem.init), onFinish: onFinish)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Порівняння: кадр \(leader + 1) проти \(challenger + 1)")
                    .font(.title2.bold())
                Text("лишилось \(items.count - challenger - 1)")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Подвійний клік або щипок — зум для обох")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            let pair = [items[leader], items[challenger]]
            let best = GroupBest(pixels: pair.map(\.pixels), bytes: pair.map(\.bytes),
                                 qualities: pair.compactMap(\.quality))
            HStack(spacing: 2) {
                ComparePane(item: items[leader], zoom: zoom, caption: "← цей", best: best)
                ComparePane(item: items[challenger], zoom: zoom, caption: "цей →", best: best)
            }
            .background(Color.black)
            Divider()
            HStack(spacing: 12) {
                Button("Назад до сітки") { onFinish(nil) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("← Лівий") { pick(.left) }
                Button("↑ Обидва") { pick(.both) }
                Button("Правий →") { pick(.right) }
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(phases: .down) { press in
            switch press.key {
            case .leftArrow: pick(.left)
            case .rightArrow: pick(.right)
            case .upArrow: pick(.both)
            default:
                switch press.characters.lowercased() {
                case "z", "я": withAnimation(.easeOut(duration: 0.2)) { zoom.toggle() }
                case "0": zoom.reset()
                default: return .ignored
                }
            }
            return .handled
        }
    }

    private enum Choice { case left, right, both }

    private func pick(_ choice: Choice) {
        switch choice {
        case .left: break
        case .right: leader = challenger
        case .both: keptToo.insert(items[challenger].id)
        }
        let next = challenger + 1
        guard next < items.count else {
            onFinish(keptToo.union([items[leader].id]))
            return
        }
        challenger = next
    }
}

private struct ComparePane: View {
    @Environment(ReviewModel.self) private var model
    let item: CompareItem
    let zoom: ZoomState
    let caption: String
    let best: GroupBest
    @State private var image: NSImage?
    /// Справжня ширина кадру в пікселях (для зуму 1:1).
    @State private var pixelWidth: CGFloat = 0
    @State private var requestID: PHImageRequestID?

    /// Найбільша сторона файлу з папки для порівняння: досить для зуму, без повного декодування RAW.
    private static let fileSide = 4096

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                if let image {
                    ZoomableImage(image: image, pixelWidth: pixelWidth, zoom: zoom)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text(caption + (item.date.map { " · " + $0.formatted(date: .omitted, time: .standard) } ?? ""))
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                if item.showsSourceBadge {
                    SourceBadge(isLibrary: item.isLibrary).padding(10)
                }
            }
            // Метадані двох кадрів поруч: краще значення зеленим.
            VStack(spacing: 2) {
                MetaLine(dimensions: item.dimensions, pixels: item.pixels, bytes: item.bytes,
                         quality: item.quality, date: item.date, best: best)
                if let path = item.path {
                    Text(path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .task(id: item.id) { await load() }
        .onDisappear {
            if let requestID { model.cancelDisplayImage(requestID) }
            requestID = nil
        }
    }

    private func load() async {
        if let requestID { model.cancelDisplayImage(requestID) }
        requestID = nil
        image = nil
        switch item.source {
        case let .library(asset):
            pixelWidth = CGFloat(asset.pixelWidth)
            requestID = model.requestDisplayImage(for: asset) { image = $0 }
        case let .file(url):
            let side = Self.fileSide
            // Декодування ImageIO — поза головним потоком; замикання не ізольоване на MainActor.
            let cg = await Task.detached(priority: .userInitiated) { FolderService.thumbnail(url, side: side) }.value
            guard !Task.isCancelled, let cg else { return }
            // Розміри у FolderItem — без урахування орієнтації EXIF, тож ширину беремо з декодованого
            // кадру і масштабуємо до справжньої роздільності, якщо його зменшено до `side`.
            let loadedLong = CGFloat(max(cg.width, cg.height, 1))
            let fullLong = max(loadedLong, CGFloat(item.longSide))
            pixelWidth = CGFloat(cg.width) * fullLong / loadedLong
            image = NSImage(cgImage: cg, size: .zero)
        }
    }
}

/// Бейдж джерела копії: «Photos» або «Папка».
struct SourceBadge: View {
    let isLibrary: Bool

    var body: some View {
        Label(isLibrary ? "Photos" : "Папка", systemImage: isLibrary ? "photo.on.rectangle" : "folder.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(isLibrary ? Color.indigo.opacity(0.85) : Color.teal.opacity(0.85), in: Capsule())
    }
}
