import Photos
import SwiftUI

/// Головне вікно: бічна панель фільтрів, велике зображення і рядок статусу. Керування з клавіатури.
struct ReviewView: View {
    @Environment(ReviewModel.self) private var model
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var model = model

        NavigationSplitView {
            FilterSidebar()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            Group {
                switch model.tab {
                case .review: reviewPane
                case .similar: SimilarView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Вкладка", selection: $model.tab) {
                        Text("Перегляд").tag(ReviewModel.Tab.review)
                        Text("Схожі кадри").tag(ReviewModel.Tab.similar)
                    }
                    .pickerStyle(.segmented)
                    .help("Перегляд (⌘1) · Схожі кадри (⌘2, D)")
                    .disabled(model.isPreparing)
                }
                ToolbarItemGroup {
                    Button {
                        model.isStatsPresented = true
                    } label: {
                        Label("Статистика", systemImage: "chart.bar.xaxis")
                    }
                    .help("Статистика (⌘⇧S)")
                    Button {
                        model.openQueue()
                    } label: {
                        Label("Черга (\(model.queueCount.formatted()))", systemImage: "trash")
                            .labelStyle(.titleAndIcon)
                    }
                    .help("Черга на видалення (⌘⌫)")
                    .disabled(model.isPreparing)
                }
            }
        }
        // Після зміни фільтра клавіші знову керують переглядом, а не панеллю.
        .onChange(of: model.filter) { isFocused = true }
        .onChange(of: model.hideReviewed) { isFocused = true }
        .sheet(isPresented: $model.isQueuePresented, onDismiss: { isFocused = true }) {
            QueueView()
        }
        .sheet(isPresented: $model.isSeriesPresented, onDismiss: { isFocused = true }) {
            SeriesView()
        }
        .sheet(isPresented: Binding(get: { model.folderCompare.isPresented },
                                    set: { model.folderCompare.isPresented = $0 }), onDismiss: {
            model.cancelFolderCompare()
            isFocused = true
        }) {
            FolderCompareView()
        }
        .sheet(isPresented: $model.isAlbumMenuPresented, onDismiss: { isFocused = true }) {
            AlbumMenuView()
        }
        .sheet(isPresented: $model.isHelpPresented, onDismiss: { isFocused = true }) {
            HelpView()
        }
        .sheet(isPresented: $model.isStatsPresented, onDismiss: { isFocused = true }) {
            StatsView()
        }
        // Значок на іконці в Dock: скільки елементів у черзі на видалення.
        .onChange(of: model.queueCount, initial: true) { _, count in
            NSApp.dockTile.badgeLabel = count > 0 ? count.formatted() : nil
        }
        .task(id: model.library.version) { await model.rebuild() }
    }

    private var reviewPane: some View {
        VStack(spacing: 0) {
            Group {
                if model.isPreparing {
                    ProgressView(model.preparingText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.count == 0 {
                    ContentUnavailableView("Нічого не знайдено", systemImage: "photo.on.rectangle",
                                           description: Text("Змініть фільтр на бічній панелі."))
                } else if model.index == nil {
                    ContentUnavailableView(
                        "Усе переглянуто",
                        systemImage: "checkmark.seal",
                        description: Text("Вимкніть «Приховати переглянуті», щоб переглянути рішення ще раз, або натисніть ⌘Z.")
                    )
                } else {
                    AssetView(model: model)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { isFocused = true })
            if !model.isPreparing, model.index != nil {
                FilmstripView(model: model)
            }
            StatusBar(model: model)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(phases: [.down, .repeat]) { press in handle(press) }
    }

    /// ← → гортають (з автоповтором). Рішення (зокрема «залишити» на →) — лише натискання
    /// без автоповтору, щоб утримана клавіша не прийняла десятки рішень.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let shift = press.modifiers.contains(.shift)

        switch press.key {
        case .leftArrow:
            if shift { model.seek(by: -ReviewModel.seekStep) } else { model.previous() }
            return .handled
        case .rightArrow:
            if shift { model.seek(by: ReviewModel.seekStep) } else { model.next(markKeep: press.phase == .down) }
            return .handled
        default:
            break
        }
        guard press.phase == .down else { return .ignored }

        switch press.key {
        case .escape where model.zoom.isZoomed:
            withAnimation(.easeOut(duration: 0.2)) { model.zoom.reset() }
            return .handled
        case .upArrow:
            if shift { model.decide(.favorite) } else { model.openAlbumMenu() }
            return .handled
        case .downArrow:
            if shift { model.decide(.skip) } else { model.toggleQueue() }
            return .handled
        case .return:
            model.addToLastAlbum()
            return .handled
        case .space:
            model.togglePlayback()
            return .handled
        default:
            break
        }
        switch press.characters.lowercased() {
        case "i", "ш":
            model.toggleInfo()
        case "b", "и":
            model.openSeries()
        case "d", "в":
            model.openSimilar()
        case "z", "я":
            withAnimation(.easeOut(duration: 0.2)) { model.zoom.toggle() }
        case "0":
            withAnimation(.easeOut(duration: 0.2)) { model.zoom.reset() }
        case "[", "х":
            model.changeRate(faster: false)
        case "]", "ї":
            model.changeRate(faster: true)
        case "?", ",":
            // «,» — та сама клавіша ⇧/ в українській розкладці.
            model.isHelpPresented = true
        default:
            return .ignored
        }
        return .handled
    }
}

private struct StatusBar: View {
    let model: ReviewModel

    var body: some View {
        HStack(spacing: 16) {
            Text(progressText)
                .monospacedDigit()
            if let asset = model.currentAsset, let date = asset.creationDate {
                Text(date.formatted(date: .long, time: .shortened))
            }
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
            Spacer()
            Text("→ залишити · ← назад · ↓ у чергу / зняти · ↑ альбоми · ↩ в останній · ? — усі клавіші")
                .lineLimit(1)
                .truncationMode(.head)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    /// «Переглянуто 3 210 із 17 332 · відкладено 25 · у черзі 412 (18,4 ГБ)»
    private var progressText: String {
        let bytes = model.queueBytes.formatted(.byteCount(style: .file))
        let deferred = model.deferredCount > 0 ? " · відкладено \(model.deferredCount.formatted())" : ""
        let eta = model.etaText.map { " · \($0) до кінця" } ?? ""
        return "Переглянуто \(model.reviewedCount.formatted()) із \(model.count.formatted())\(deferred) · у черзі \(model.queueCount.formatted()) (\(bytes))\(eta)"
    }
}
