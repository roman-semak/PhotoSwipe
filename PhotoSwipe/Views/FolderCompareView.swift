import Photos
import SwiftUI

/// Порівняння бібліотеки Photos з папкою на диску (як у PhotoSweeper): ліворуч список груп копій,
/// праворуч копії поруч з бейджем джерела, унизу підсумок. Автовибір одразу позначає, що лишити;
/// рішення записуються лише кнопкою «Застосувати», однією дією для ⌘Z.
struct FolderCompareView: View {
    @Environment(ReviewModel.self) private var model
    @State private var comparingGroupId: FolderCompare.Group.ID?

    private var compare: FolderCompare { model.folderCompare }

    var body: some View {
        @Bindable var compare = compare
        VStack(spacing: 0) {
            if let id = comparingGroupId, let group = compare.groups.first(where: { $0.id == id }) {
                CompareView(items: group.items.map { CompareItem($0, root: compare.folder) }) { winners in
                    if let winners { compare.setKeep(winners, groupId: id) }
                    comparingGroupId = nil
                }
            } else {
                header
                Divider()
                content
                Divider()
                footer
            }
        }
        .frame(minWidth: 1100, minHeight: 700)
        .onChange(of: compare.settings.level) { model.regroupFolderCompare() }
        .onChange(of: compare.settings.rule) { compare.autoMarkUnedited() }
        .onChange(of: compare.settings.priority) { compare.autoMarkUnedited() }
        .onChange(of: compare.settings.keepFavorites) { compare.autoMarkUnedited() }
        .confirmationDialog(
            compare.dryRun ? "Сухий прогін: нічого не буде змінено" : "Застосувати рішення?",
            isPresented: $compare.isApplyConfirmPresented
        ) {
            if compare.dryRun {
                Button("Зрозуміло") {}
            } else {
                Button(applyTitle, role: compare.folderDeletes.isEmpty ? nil : .destructive) {
                    Task { await model.applyFolderCompare() }
                }
                Button("Скасувати", role: .cancel) {}
            }
        } message: {
            Text(applyMessage)
        }
    }

    // MARK: - Налаштування

    private var header: some View {
        @Bindable var compare = compare
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Порівняння з папкою").font(.title2.bold())
                if compare.phase == .done {
                    Text("\(compare.groups.count.formatted()) груп копій · \(compare.summary.files.formatted()) файлів у папці · \(compare.summary.libraryPhotos.formatted()) фото Photos за ті самі дати")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(model.filter.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help("З боку Photos порівнюються фото поточного фільтра")
            }
            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                if let folder = compare.folder {
                    Text(folder.path)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                } else {
                    Text("Папку не вибрано").foregroundStyle(.secondary)
                }
                Button(compare.folder == nil ? "Вибрати папку…" : "Інша папка…") { model.chooseCompareFolder() }
                    .disabled(compare.isScanning)
                Spacer()
            }
            if let problem = compare.folderProblem {
                Label(problem, systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 16) {
                Picker("Схожість", selection: $compare.settings.level) {
                    ForEach(SimilarGrouping.Level.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 330)
                Picker("Лишати", selection: $compare.settings.priority) {
                    ForEach(CrossMatch.SidePriority.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                .help("З якого боку лишати копію. «Найкращу копію» — за правилом автовибору з будь-якого боку.")
                Picker("Автовибір", selection: $compare.settings.rule) {
                    ForEach(AutoMark.Rule.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Toggle("Завжди лишати обране", isOn: $compare.settings.keepFavorites)
                Spacer()
                Button("Шукати знову") { model.startFolderCompare() }
                    .disabled(compare.isScanning || compare.folder == nil)
            }
        }
        .padding(16)
    }

    // MARK: - Групи

    @ViewBuilder
    private var content: some View {
        switch compare.phase {
        case let .scanning(text, progress):
            VStack(spacing: 16) {
                if let progress {
                    ProgressView(text, value: progress).frame(width: 360)
                } else {
                    ProgressView(text)
                }
                Text("Перше порівняння рахує відбитки фото й файлів, далі вони беруться з кешу.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Зупинити") { model.cancelFolderCompare() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .idle:
            ContentUnavailableView {
                Label("Виберіть папку", systemImage: "externaldrive")
            } description: {
                Text("PhotoSwipe знайде фото, які є і в бібліотеці Photos, і в папці (зокрема на зовнішньому диску), і покаже копії поруч.")
            } actions: {
                if compare.folder == nil {
                    Button("Вибрати папку…") { model.chooseCompareFolder() }
                } else {
                    Button("Порівняти") { model.startFolderCompare() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done where compare.groups.isEmpty:
            ContentUnavailableView(
                "Копій не знайдено",
                systemImage: "checkmark.seal",
                description: Text(emptyHint)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done:
            HStack(spacing: 0) {
                groupList
                    .frame(width: 280)
                Divider()
                if let index = compare.selectedIndex {
                    CopiesDetail(group: compare.groups[index], root: compare.folder) { comparingGroupId = $0 }
                } else {
                    Text("Виберіть групу ліворуч")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var emptyHint: String {
        var lines = ["Спробуйте рівень «Схожі» або інший фільтр бібліотеки."]
        if compare.summary.undated > 0 {
            lines.append("Без дати зйомки (не порівнювались): \(compare.summary.undated.formatted()).")
        }
        return lines.joined(separator: " ")
    }

    private var groupList: some View {
        @Bindable var compare = compare
        return List(selection: $compare.selection) {
            ForEach(compare.groups) { group in
                CopiesRow(group: group).tag(group.id)
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: - Підсумок

    private var footer: some View {
        @Bindable var compare = compare
        return HStack(spacing: 12) {
            if compare.phase == .done, !compare.groups.isEmpty {
                Text(summaryText).monospacedDigit()
                Text("↑↓ — групи · A — автовибір · C — порівняти")
                    .foregroundStyle(.secondary)
            }
            if compare.phase == .done, !compare.emptyGroups.isEmpty {
                Text("\(compare.emptyGroups.count.formatted()) груп без жодної копії")
                    .foregroundStyle(.orange)
            }
            if compare.phase == .done, compare.summary.undated + compare.summary.unreadable > 0 {
                Text(skippedText)
                    .foregroundStyle(.secondary)
                    .help("Файли без EXIF-дати й дати файлу не порівнюються; нечитабельні — не зображення або пошкоджені")
            }
            Spacer()
            Button("Автовибір у всіх групах") { compare.autoMarkAll() }
                .keyboardShortcut("a", modifiers: .shift)
                .disabled(compare.groups.isEmpty)
            Button("Закрити") {
                model.cancelFolderCompare()
                compare.isPresented = false
            }
            .keyboardShortcut(.cancelAction)
            Toggle("Сухий прогін", isOn: $compare.dryRun)
                .toggleStyle(.switch)
                .help("Лише показати, що буде змінено, нічого не змінюючи")
            Button(compare.dryRun ? "Перевірити…" : "Застосувати…") { compare.isApplyConfirmPresented = true }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(compare.phase != .done || compare.groups.isEmpty)
        }
        .font(.callout)
        .padding(16)
    }

    private var summaryText: String {
        let lib = compare.libraryDeletes.count, files = compare.folderDeletes.count
        return "У чергу з Photos: \(lib.formatted()) (\(compare.libraryDeleteBytes.formatted(.byteCount(style: .file)))) · у Кошик з папки: \(files.formatted()) (\(compare.folderDeleteBytes.formatted(.byteCount(style: .file))))"
    }

    private var skippedText: String {
        var parts: [String] = []
        if compare.summary.undated > 0 { parts.append("без дати: \(compare.summary.undated.formatted())") }
        if compare.summary.unreadable > 0 { parts.append("не прочитано: \(compare.summary.unreadable.formatted())") }
        return "Пропущено " + parts.joined(separator: ", ")
    }

    private var applyTitle: String {
        compare.folderDeletes.isEmpty ? "Застосувати" : "Застосувати й перемістити \(compare.folderDeletes.count.formatted()) файлів у Кошик"
    }

    private var applyMessage: String {
        var lines: [String] = []
        let lib = compare.libraryDeletes.count
        if lib > 0 {
            lines.append("\(lib.formatted()) фото з Photos підуть у чергу на видалення\(model.queueAlbumEnabled ? " і в альбом \(AlbumSync.albumTitle)" : ""). З бібліотеки вони видаляються лише з черги.")
        }
        let files = compare.folderDeletes.count
        if files > 0 {
            lines.append("\(files.formatted()) файлів (\(compare.folderDeleteBytes.formatted(.byteCount(style: .file)))) буде переміщено в Кошик Finder одразу. Їх можна повернути через ⌘Z або з Кошика.")
        }
        if lines.isEmpty { lines.append("Усі копії лишаються, буде записано лише рішення «залишити».") }
        let empty = compare.emptyGroups.count
        if empty > 0 {
            lines.insert("Увага: \(empty.formatted()) груп без жодної копії. У них буде видалено всі фото.", at: 0)
        }
        return lines.joined(separator: "\n\n")
    }
}

/// Рядок списку: мініатюра фото з Photos, дата, скільки копій і скільки піде на видалення.
private struct CopiesRow: View {
    let group: FolderCompare.Group

    var body: some View {
        HStack(spacing: 10) {
            if case let .library(photo) = group.library.source {
                ThumbView(asset: photo.asset, side: 120)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(group.library.date?.formatted(date: .abbreviated, time: .shortened) ?? "Без дати")
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("1 у Photos · \(group.folder.count) у папці")
                        .foregroundStyle(.secondary)
                    let deleting = group.deleteItems.count
                    if deleting > 0 {
                        Label("\(deleting)", systemImage: "trash.fill")
                            .foregroundStyle(.red)
                    }
                    if group.keep.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help("Усі копії позначено на видалення")
                    }
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Копії однієї групи поруч, з діями над групою.
private struct CopiesDetail: View {
    @Environment(ReviewModel.self) private var model
    let group: FolderCompare.Group
    let root: URL?
    let onCompare: (FolderCompare.Group.ID) -> Void

    private var compare: FolderCompare { model.folderCompare }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(group.items.count) копії").font(.headline)
                if let date = group.library.date {
                    Text(date.formatted(date: .long, time: .standard)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Автовибір") { compare.autoMark(groupId: group.id) }
                    .keyboardShortcut("a", modifiers: [])
                Button("Порівняти попарно") { onCompare(group.id) }
                    .keyboardShortcut("c", modifiers: [])
                Button("Залишити всі") { compare.keepAll(groupId: group.id) }
                Button("Пропустити групу") { compare.dismiss(groupId: group.id) }
                    .help("Прибрати групу зі списку без рішень")
                // Невидимі кнопки: ↑↓ перемикають групи, навіть коли фокус не в списку.
                Button("") { compare.selectNext(-1) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                Button("") { compare.selectNext(1) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .padding(12)
            Divider()
            ScrollView {
                let best = GroupBest(pixels: group.items.map(\.pixels), bytes: group.items.map(\.bytes),
                                     qualities: group.items.compactMap(\.quality))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                    ForEach(group.items) { item in
                        CopyCell(item: item, root: root, isKept: group.keep.contains(item.id),
                                 isBest: item.id == group.bestId, best: best)
                            .onTapGesture { compare.toggle(item.id, in: group.id) }
                    }
                }
                .padding(12)
            }
            .id(group.id)
        }
    }
}

/// Одна копія: фото з Photos або файл із папки. Клік — залишити / прибрати.
private struct CopyCell: View {
    @Environment(ReviewModel.self) private var model
    let item: FolderCompare.Item
    let root: URL?
    let isKept: Bool
    let isBest: Bool
    let best: GroupBest
    @State private var image: NSImage?
    @State private var requestID: PHImageRequestID?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            thumbnail
            let location = item.location(root: root)
            Text(location)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(location)
            meta
        }
        .contentShape(Rectangle())
    }

    private var meta: some View {
        HStack(spacing: 8) {
            chip(item.dimensions, best: best.isBest(pixels: item.pixels))
            chip(item.bytes.formatted(.byteCount(style: .file)), best: best.isBest(bytes: item.bytes))
            if let quality = item.quality {
                if quality.isSuspicious {
                    Label(quality.flagsText, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    chip("якість \(MetaLine.qualityText(quality))", best: best.isBest(quality: quality))
                }
            }
            if case let .folder(file) = item.source, file.precision == .approximate {
                Text("дата файлу")
                    .help("У файлі немає EXIF-дати; для порівняння взято дату створення файлу")
            }
        }
        .font(.caption.monospacedDigit())
        .lineLimit(1)
        .foregroundStyle(.secondary)
    }

    private func chip(_ text: String, best: Bool) -> some View {
        Text(text)
            .foregroundStyle(best ? Color.green : Color.secondary)
            .fontWeight(best ? .semibold : .regular)
    }

    private var thumbnail: some View {
        Color.black.opacity(0.2)
            .aspectRatio(4 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .opacity(isKept ? 1 : 0.45)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isKept ? "checkmark.circle.fill" : "trash.circle.fill")
                    .font(.title2)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isKept ? Color.green : Color.red)
                    .padding(8)
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    SourceBadge(isLibrary: item.isLibrary)
                    if isBest {
                        Label("Найкраща", systemImage: "star.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                }
                .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                if case let .library(photo) = item.source, let decision = photo.decision {
                    Label(decision.kind.title, systemImage: decision.kind.icon)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(6)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isKept ? Color.green : Color.clear, lineWidth: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .task(id: item.id) { await load() }
            .onDisappear {
                if let requestID { model.cancelThumbnail(requestID) }
                requestID = nil
            }
    }

    private func load() async {
        switch item.source {
        case let .library(photo):
            requestID = model.requestThumbnail(for: photo.asset, side: 700) { image = $0 }
        case let .folder(file):
            let url = file.url
            let cg = await Task.detached(priority: .userInitiated) { FolderService.thumbnail(url, side: 700) }.value
            if let cg { image = NSImage(cgImage: cg, size: .zero) }
        }
    }
}
