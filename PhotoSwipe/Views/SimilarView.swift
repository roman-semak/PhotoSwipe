import Photos
import SwiftUI

/// Схожі кадри по всьому фільтру (як PhotoSweeper): ліворуч список груп, праворуч сітка вибраної,
/// унизу підсумок. Автовибір одразу позначає найкращий кадр у кожній групі; рішення записуються
/// лише кнопкою «Застосувати», однією дією для ⌘Z.
struct SimilarView: View {
    @Environment(ReviewModel.self) private var model
    @State private var comparingGroupId: SimilarScan.Group.ID?

    private var scan: SimilarScan { model.similarScan }

    var body: some View {
        VStack(spacing: 0) {
            if let id = comparingGroupId, let group = scan.groups.first(where: { $0.id == id }) {
                CompareView(items: group.items) { winners in
                    if let winners { scan.setKeep(winners, groupId: id) }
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
        .onChange(of: scan.settings.level) { model.startSimilarScan() }
        .onChange(of: scan.settings.window) { model.startSimilarScan() }
        .onChange(of: scan.settings.skipDecided) { model.startSimilarScan() }
        .onChange(of: scan.settings.rule) { scan.autoMarkAll() }
        .onChange(of: scan.settings.keepFavorites) { scan.autoMarkAll() }
    }

    // MARK: - Налаштування пошуку

    private var header: some View {
        @Bindable var scan = scan
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Схожі кадри").font(.title2.bold())
                if scan.phase == .done {
                    Text("\(scan.groups.count.formatted()) груп · \(scan.itemCount.formatted()) кадрів серед \(scan.scannedCount.formatted()) фото")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(model.filter.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help("Пошук іде в межах поточного фільтра")
            }
            HStack(spacing: 16) {
                Picker("Схожість", selection: $scan.settings.level) {
                    ForEach(SimilarGrouping.Level.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 330)
                Picker("Проміжок між кадрами", selection: $scan.settings.window) {
                    ForEach(SimilarGrouping.Settings.windowPresets, id: \.self) { seconds in
                        Text(seconds >= 3600 ? "до \(Int(seconds / 3600)) год" : "до \(FilterState.formatDuration(seconds))")
                            .tag(seconds)
                    }
                }
                .fixedSize()
                Picker("Автовибір", selection: $scan.settings.rule) {
                    ForEach(AutoMark.Rule.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Spacer()
            }
            HStack(spacing: 16) {
                Toggle("Завжди лишати обране", isOn: $scan.settings.keepFavorites)
                Toggle("Без груп, де все вже вирішено", isOn: $scan.settings.skipDecided)
                Spacer()
                Button("Шукати знову") { model.startSimilarScan() }
                    .disabled(scan.isScanning)
            }
        }
        .padding(16)
    }

    // MARK: - Групи

    @ViewBuilder
    private var content: some View {
        switch scan.phase {
        case let .scanning(text, progress):
            VStack(spacing: 16) {
                if let progress {
                    ProgressView(text, value: progress).frame(width: 360)
                } else {
                    ProgressView(text)
                }
                Text("Перший пошук рахує відбитки фото, далі вони беруться з кешу.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Зупинити") { model.cancelSimilarScan() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .idle:
            ContentUnavailableView {
                Label("Пошук не запущено", systemImage: "square.stack.3d.down.right")
            } actions: {
                Button("Шукати") { model.startSimilarScan() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done where scan.groups.isEmpty:
            ContentUnavailableView(
                "Схожих кадрів не знайдено",
                systemImage: "checkmark.seal",
                description: Text("Спробуйте «Подібні» або довший проміжок між кадрами.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done:
            HStack(spacing: 0) {
                groupList
                    .frame(width: 280)
                Divider()
                if let index = scan.selectedIndex {
                    GroupDetail(group: scan.groups[index]) { comparingGroupId = $0 }
                } else {
                    Text("Виберіть групу ліворуч")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var groupList: some View {
        @Bindable var scan = scan
        return List(selection: $scan.selection) {
            ForEach(scan.groups) { group in
                GroupRow(group: group).tag(group.id)
            }
        }
        .listStyle(.sidebar)
    }

    // MARK: - Підсумок

    private var footer: some View {
        HStack(spacing: 12) {
            if scan.phase == .done, !scan.groups.isEmpty {
                Text("Залишити \((scan.itemCount - scan.deleteCount).formatted()) · у чергу \(scan.deleteCount.formatted()) (\(scan.deleteBytes.formatted(.byteCount(style: .file))))\(model.queueAlbumEnabled ? " · і в альбом \(AlbumSync.albumTitle)" : "")")
                    .monospacedDigit()
                Text("↑↓ — групи · A — автовибір · C — порівняти")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Автовибір у всіх групах") { scan.autoMarkAll() }
                .keyboardShortcut("a", modifiers: .shift)
                .disabled(scan.groups.isEmpty)
            Button("Закрити") {
                model.cancelSimilarScan()
                scan.isPresented = false
            }
            .keyboardShortcut(.cancelAction)
            Button("Застосувати до \(scan.groups.count.formatted()) груп") { model.applySimilar() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(scan.phase != .done || scan.groups.isEmpty)
        }
        .font(.callout)
        .padding(16)
    }
}

/// Рядок списку груп: найкращий кадр, дата, скільки кадрів і скільки піде в чергу.
private struct GroupRow: View {
    let group: SimilarScan.Group

    var body: some View {
        HStack(spacing: 10) {
            let cover = group.items.first { $0.id == group.bestId } ?? group.items[0]
            ThumbView(asset: cover.asset, side: 120)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(group.date?.formatted(date: .abbreviated, time: .shortened) ?? "Без дати")
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(group.items.count) кадрів")
                        .foregroundStyle(.secondary)
                    let deleting = group.deleteItems.count
                    if deleting > 0 {
                        Label("\(deleting)", systemImage: "trash.fill")
                            .foregroundStyle(.red)
                    }
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Сітка однієї групи з діями над нею.
private struct GroupDetail: View {
    @Environment(ReviewModel.self) private var model
    let group: SimilarScan.Group
    let onCompare: (SimilarScan.Group.ID) -> Void

    private var scan: SimilarScan { model.similarScan }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(group.items.count) кадрів").font(.headline)
                if let date = group.date {
                    Text(date.formatted(date: .long, time: .standard)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Автовибір") { scan.autoMark(groupId: group.id) }
                    .keyboardShortcut("a", modifiers: [])
                Button("Порівняти попарно") { onCompare(group.id) }
                    .keyboardShortcut("c", modifiers: [])
                Button("Залишити всі") { scan.keepAll(groupId: group.id) }
                Button("Пропустити групу") { scan.dismiss(groupId: group.id) }
                    .help("Прибрати групу зі списку без рішень")
                // Невидимі кнопки: ↑↓ перемикають групи, навіть коли фокус не в списку.
                Button("") { scan.selectNext(-1) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                Button("") { scan.selectNext(1) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .padding(12)
            Divider()
            ScrollView {
                let best = GroupBest(group.items)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 12) {
                    ForEach(group.items) { item in
                        PickCell(item: item, isKept: group.keep.contains(item.id),
                                 isBest: item.id == group.bestId, best: best)
                            .onTapGesture { scan.toggle(item.id, in: group.id) }
                    }
                }
                .padding(12)
            }
            .id(group.id)
        }
    }
}

/// Мініатюра кадру з бібліотеки.
struct ThumbView: View {
    @Environment(ReviewModel.self) private var model
    let asset: PHAsset
    let side: CGFloat
    @State private var image: NSImage?
    @State private var requestID: PHImageRequestID?

    var body: some View {
        Color.black.opacity(0.2)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                }
            }
            .clipped()
            .task(id: asset.localIdentifier) {
                if let requestID { model.cancelThumbnail(requestID) }
                image = nil
                requestID = model.requestThumbnail(for: asset, side: side) { image = $0 }
            }
            .onDisappear {
                if let requestID { model.cancelThumbnail(requestID) }
                requestID = nil
            }
    }
}
