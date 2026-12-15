import Photos
import SwiftUI

/// Вкладка «Схожі кадри»: ліворуч список груп, праворуч сітка вибраної, унизу прогрес і пакетні дії.
/// Автовибір одразу позначає найкращий кадр; ↩ записує вибрану групу (невибрані — в чергу) і
/// переходить до наступної, тож розбирати можна частинами. Кожне підтвердження — одна дія для ⌘Z.
struct SimilarView: View {
    @Environment(ReviewModel.self) private var model
    @State private var comparingGroupId: SimilarScan.Group.ID?
    @State private var pendingBatch: Batch?
    @State private var showsWeights = false
    @State private var showsSteps = false
    @FocusState private var isFocused: Bool

    private var scan: SimilarScan { model.similarScan }

    /// Пакетне підтвердження, яке чекає на згоду.
    private struct Batch {
        let title: String
        let ids: Set<SimilarScan.Group.ID>
        let message: String

        init(title: String, groups: [SimilarScan.Group]) {
            self.title = title
            ids = Set(groups.map(\.id))
            let frames = groups.reduce(0) { $0 + $1.deleteItems.count }
            let bytes = groups.reduce(Int64(0)) { $0 + $1.deleteBytes }
            message = "Груп: \(groups.count.formatted()). У чергу на видалення піде кадрів: \(frames.formatted()) (\(bytes.formatted(.byteCount(style: .file)))), решта отримає «залишити». З бібліотеки нічого не видаляється, ⌘Z скасовує все разом."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let id = comparingGroupId, let group = scan.groups.first(where: { $0.id == id }) {
                CompareView(items: group.items) { winners in
                    if let winners { scan.setKeep(winners, groupId: id) }
                    comparingGroupId = nil
                }
            } else {
                VStack(spacing: 0) {
                    header
                    Divider()
                    content
                    Divider()
                    footer
                }
                .focusable()
                .focusEffectDisabled()
                .focused($isFocused)
                .onAppear { isFocused = true }
                .simultaneousGesture(TapGesture().onEnded { isFocused = true })
                .onKeyPress(phases: [.down, .repeat]) { press in handle(press) }
            }
        }
        .onChange(of: scan.settings.level) { model.startSimilarScan() }
        .onChange(of: scan.settings.window) { model.startSimilarScan() }
        .onChange(of: scan.settings.skipDecided) { model.startSimilarScan() }
        .onChange(of: scan.settings.rule) { scan.autoMarkAll() }
        .onChange(of: scan.settings.weights) { scan.autoMarkAll() }
        .onChange(of: scan.settings.keepFavorites) { scan.autoMarkAll() }
        // Після бічної панелі чи вікна поверх клавіші знову керують групами.
        .onChange(of: model.filter) { isFocused = true }
        .onChange(of: model.isQueuePresented) { _, shown in if !shown { isFocused = true } }
        .onChange(of: model.isHelpPresented) { _, shown in if !shown { isFocused = true } }
        .onChange(of: showsWeights) { _, shown in if !shown { isFocused = true } }
        .onChange(of: showsSteps) { _, shown in if !shown { isFocused = true } }
        .alert(pendingBatch?.title ?? "", isPresented: Binding(
            get: { pendingBatch != nil },
            set: { if !$0 { pendingBatch = nil } }
        ), presenting: pendingBatch) { batch in
            Button("Підтвердити") { model.confirmSimilar(batch.ids) }
                .keyboardShortcut(.defaultAction)
            Button("Скасувати", role: .cancel) {}
        } message: { batch in
            Text(batch.message)
        }
    }

    // MARK: - Клавіші

    /// ↑↓← гортають (з автоповтором). Запис (↩ →) — лише натискання без автоповтору,
    /// щоб утримана клавіша не поставила в чергу десятки груп.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch press.key {
        case .upArrow, .leftArrow:
            scan.selectNext(-1)
            return .handled
        case .downArrow:
            scan.selectNext(1)
            return .handled
        default:
            break
        }
        guard press.phase == .down else { return .ignored }

        switch press.key {
        case .return, .rightArrow:
            confirmSelected()
            return .handled
        case .delete:
            stepBack()
            return .handled
        case .escape:
            model.tab = .review
            return .handled
        default:
            break
        }
        switch press.characters.lowercased() {
        case "a", "ф":
            if press.modifiers.contains(.shift) {
                scan.autoMarkAll()
            } else if let id = scan.selection {
                scan.autoMark(groupId: id)
            }
        case "c", "с":
            comparingGroupId = scan.selectedGroup?.id
        case "s", "і", "ы":
            if let id = scan.selection { scan.dismiss(groupId: id) }
        case "h", "р":
            if !scan.history.isEmpty { showsSteps = true }
        case "?", ",":
            model.isHelpPresented = true
        default:
            return .ignored
        }
        return .handled
    }

    private func confirmSelected() {
        if let id = scan.selectedGroup?.id { model.confirmSimilar([id]) }
    }

    /// ⌫: повертає останній записаний крок у список; ще раз — той, що перед ним.
    private func stepBack() {
        if let step = scan.recentSteps.first { model.undoSimilarStep(step.id) }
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
                Button("Кроки назад (\(scan.recentSteps.count))…") { showsSteps = true }
                    .disabled(scan.recentSteps.isEmpty)
                    .help("Переглянути й повернути до трьох останніх записаних кроків (H; ⌫ — повернути останній)")
                    .popover(isPresented: $showsSteps, arrowEdge: .bottom) {
                        StepsHistory(steps: scan.recentSteps) { id in
                            showsSteps = false
                            model.undoSimilarStep(id)
                        }
                        .environment(model)
                    }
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
                Spacer()
            }
            HStack(spacing: 16) {
                Picker("Автовибір", selection: $scan.settings.rule) {
                    ForEach(AutoMark.Rule.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Button("Ваги…") { showsWeights = true }
                    .disabled(scan.settings.rule != .smart)
                    .help("Що і наскільки враховує комбінований автовибір")
                    .popover(isPresented: $showsWeights, arrowEdge: .bottom) {
                        WeightsEditor(weights: $scan.settings.weights)
                    }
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
                Text("Перший пошук рахує відбитки й оцінки фото, далі вони беруться з кешу.")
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
        case .done where scan.groups.isEmpty && scan.foundCount > 0:
            ContentUnavailableView {
                Label("Усе розібрано", systemImage: "checkmark.seal")
            } actions: {
                Button("Відкрити чергу (\(model.queueCount.formatted()))") { model.openQueue() }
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
                    .frame(width: 260)
                Divider()
                if let group = scan.selectedGroup {
                    GroupDetail(group: group, onCompare: { comparingGroupId = group.id }, onConfirm: confirmSelected)
                } else {
                    Text("Виберіть групу ліворуч")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    /// Не List: він забрав би клавіші собі, а тут вони керують вкладкою.
    private var groupList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(scan.groups) { group in
                        GroupRow(group: group, isSelected: group.id == scan.selection)
                            .onTapGesture {
                                scan.selection = group.id
                                isFocused = true
                            }
                    }
                }
                .padding(6)
            }
            .onAppear { proxy.scrollTo(scan.selection) }
            .onChange(of: scan.selection) { _, id in proxy.scrollTo(id) }
        }
    }

    // MARK: - Підсумок

    /// У вузькому вікні пакетні кнопки переходять під текст.
    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                progressText
                Spacer()
                batchButtons
            }
            VStack(alignment: .leading, spacing: 8) {
                progressText
                HStack(spacing: 12) { batchButtons }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .padding(16)
    }

    @ViewBuilder
    private var progressText: some View {
        if scan.phase == .done {
            VStack(alignment: .leading, spacing: 2) {
                Text("Залишилось груп: \(scan.groups.count.formatted()) · цим заходом розібрано \(scan.confirmedGroups.formatted()), у чергу \(scan.confirmedQueued.formatted()) (\(scan.confirmedBytes.formatted(.byteCount(style: .file))))")
                    .monospacedDigit()
                Text("↩ або → — записати групу й далі · ↑↓ — гортати · S — пропустити · ⌫ — крок назад · H — останні кроки")
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private var batchButtons: some View {
        if scan.phase == .done, !scan.groups.isEmpty {
            let above = scan.groupsAboveSelection
            Button("Підтвердити все вище (\(above.count.formatted()))…") {
                pendingBatch = Batch(title: "Підтвердити всі групи вище вибраної?", groups: above)
            }
            .disabled(above.isEmpty)
            let confident = scan.confidentGroups
            Button("Підтвердити впевнені (\(confident.count.formatted()))…") {
                pendingBatch = Batch(title: "Підтвердити впевнені групи?", groups: confident)
            }
            .disabled(confident.isEmpty)
            .help("Групи, де кожен прибраний кадр — той самий знімок, що й найкращий, і явно гірший або ідентичний (✓ у списку)")
        }
    }
}

/// Повзунки ваг комбінованого автовибору.
private struct WeightsEditor: View {
    @Binding var weights: AutoMark.Weights

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ваги комбінованого автовибору").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(AutoMark.Attribute.allCases, id: \.self) { attribute in
                    GridRow {
                        Text(attribute.title)
                        Slider(value: $weights[dynamicMember: attribute.weight], in: 0...50, step: 5)
                            .frame(width: 200)
                        Text("\(Int(weights[keyPath: attribute.weight]))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Text("Зміна перераховує вибір у всіх групах.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Типові") { weights = AutoMark.Weights() }
            }
        }
        .padding(16)
    }
}

/// Останні записані кроки: що лишилось, що пішло в чергу, і кнопка повернути кожен у список.
private struct StepsHistory: View {
    let steps: [SimilarScan.Confirmation]
    let onRevert: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Останні кроки").font(.headline)
            if steps.isEmpty {
                Text("Ще нічого не записано.").foregroundStyle(.secondary)
            }
            ForEach(Array(steps.enumerated()), id: \.element.id) { offset, step in
                if offset > 0 { Divider() }
                StepRow(step: step, number: offset + 1) { onRevert(step.id) }
            }
            Text("Повернена група стає вибраною у списку з тим самим вибором, що був; решту кроків це не чіпає. Усе записане ще можна скасувати й через ⌘Z.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 440)
    }
}

private struct StepRow: View {
    let step: SimilarScan.Confirmation
    let number: Int
    let onRevert: () -> Void

    private static let thumbLimit = 6

    private var groups: [SimilarScan.Group] { step.removed.map(\.group) }
    private var frames: Int { groups.reduce(0) { $0 + $1.items.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(number == 1 ? "Останній крок" : "Крок −\(number)").font(.subheadline.bold())
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Повернути") { onRevert() }
            }
            HStack(spacing: 6) {
                ForEach(thumbs) { thumb in
                    ThumbView(asset: thumb.asset, side: 120)
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(alignment: .bottomTrailing) { badge(queued: thumb.queued) }
                }
                if hiddenCount > 0 {
                    Text("+\(hiddenCount.formatted())").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var summary: String {
        let queued = "у чергу \(step.queued.formatted()) (\(step.bytes.formatted(.byteCount(style: .file))))"
        if groups.count == 1, let group = groups.first {
            let date = group.date?.formatted(date: .abbreviated, time: .shortened) ?? "Без дати"
            return "\(date) · \(frames) кадрів · \(queued)"
        }
        return "Груп: \(groups.count.formatted()) · \(frames.formatted()) кадрів · \(queued)"
    }

    /// Одна група — всі її кадри з позначкою «залишено / у чергу»; пакет — обкладинки груп.
    private var thumbs: [Thumb] {
        if let group = groups.first, groups.count == 1 {
            return group.items.prefix(Self.thumbLimit).map { Thumb(asset: $0.asset, queued: !group.keep.contains($0.id)) }
        }
        return groups.prefix(Self.thumbLimit).map { group in
            Thumb(asset: (group.items.first { $0.id == group.bestId } ?? group.items[0]).asset, queued: nil)
        }
    }

    private struct Thumb: Identifiable {
        let asset: PHAsset
        let queued: Bool?
        var id: String { asset.localIdentifier }
    }

    private var hiddenCount: Int {
        (groups.count == 1 ? frames : groups.count) - Self.thumbLimit
    }

    @ViewBuilder
    private func badge(queued: Bool?) -> some View {
        if let queued {
            Image(systemName: queued ? "trash.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(.white, queued ? Color.red : Color.green)
                .padding(2)
        }
    }
}

/// Рядок списку груп: найкращий кадр, дата, скільки кадрів і скільки піде в чергу.
private struct GroupRow: View {
    let group: SimilarScan.Group
    let isSelected: Bool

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
                    if group.isConfident {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                            .help("Впевнений автовибір")
                    }
                }
                .font(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(isSelected ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

/// Сітка однієї групи з діями над нею.
private struct GroupDetail: View {
    @Environment(ReviewModel.self) private var model
    let group: SimilarScan.Group
    let onCompare: () -> Void
    let onConfirm: () -> Void

    private var scan: SimilarScan { model.similarScan }

    var body: some View {
        VStack(spacing: 0) {
            // У вузькому вікні дії переходять у другий рядок, а другорядні — ще й по два.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    title
                    Spacer()
                    secondaryActions
                    confirmButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    title
                    HStack(spacing: 8) {
                        secondaryActions
                        Spacer()
                        confirmButton
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    title
                    Grid(alignment: .leading) {
                        GridRow {
                            autoButton
                            compareButton
                        }
                        GridRow {
                            keepAllButton
                            skipButton
                        }
                    }
                    confirmButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            Divider()
            ScrollView {
                let best = GroupBest(group.items)
                let scores = ScoreLabels(scores: group.scores, bestId: group.bestId, settings: scan.settings)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10)], spacing: 12) {
                    ForEach(group.items) { item in
                        PickCell(item: item, isKept: group.keep.contains(item.id),
                                 isBest: item.id == group.bestId, best: best, scoreText: scores.text(item.id))
                            .onTapGesture { scan.toggle(item.id, in: group.id) }
                    }
                }
                .padding(12)
            }
            .id(group.id)
        }
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(group.items.count) кадрів").font(.headline)
            if let date = group.date {
                Text(date.formatted(date: .long, time: .standard))
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var secondaryActions: some View {
        autoButton
        compareButton
        keepAllButton
        skipButton
    }

    private var autoButton: some View {
        Button("Автовибір") { scan.autoMark(groupId: group.id) }
            .help("Повернути автовибір (A; ⇧A — у всіх групах)")
    }

    private var compareButton: some View {
        Button("Порівняти") { onCompare() }
            .help("Порівняти попарно (C)")
    }

    private var keepAllButton: some View {
        Button("Залишити всі") { scan.keepAll(groupId: group.id) }
    }

    private var skipButton: some View {
        Button("Пропустити") { scan.dismiss(groupId: group.id) }
            .help("Прибрати групу зі списку без рішень (S)")
    }

    private var confirmButton: some View {
        Button(confirmTitle) { onConfirm() }
            .buttonStyle(.borderedProminent)
            .help("Записати рішення і перейти до наступної групи (↩ або →)")
    }

    private var confirmTitle: String {
        let deleting = group.deleteItems.count
        return deleting > 0 ? "У чергу \(deleting) і далі ↩" : "Залишити всі й далі ↩"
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
