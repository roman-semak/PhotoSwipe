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
                .onTapGesture { isFocused = true }
                if !model.isPreparing, model.index != nil {
                    FilmstripView(model: model)
                }
                StatusBar(model: model)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onKeyPress(phases: .down) { press in handle(press) }
            .toolbar {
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
        // Після зміни фільтра клавіші знову керують переглядом, а не панеллю.
        .onChange(of: model.filter) { isFocused = true }
        .onChange(of: model.hideReviewed) { isFocused = true }
        .sheet(isPresented: $model.isQueuePresented, onDismiss: { isFocused = true }) {
            QueueView()
        }
        .sheet(isPresented: $model.isSeriesPresented, onDismiss: { isFocused = true }) {
            SeriesView()
        }
        .task(id: model.library.version) { await model.rebuild() }
    }

    /// Лише натискання (без автоповтору), щоб утримана клавіша не прийняла десятки рішень.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        if press.key == .space {
            model.togglePlayback()
            return .handled
        }
        if ["i", "ш"].contains(press.characters.lowercased()) {
            model.toggleInfo()
            return .handled
        }
        if ["b", "и"].contains(press.characters.lowercased()) {
            model.openSeries()
            return .handled
        }
        guard let kind = Self.decision(for: press) else { return .ignored }
        model.decide(kind)
        return .handled
    }

    /// Стрілки або літери; літери також у кириличній розкладці (та сама фізична клавіша).
    private static func decision(for press: KeyPress) -> Decision.Kind? {
        switch press.key {
        case .leftArrow: return .delete
        case .rightArrow: return .keep
        case .upArrow: return .favorite
        case .downArrow: return .skip
        default: break
        }
        switch press.characters.lowercased() {
        case "d", "в": return .delete
        case "k", "л": return .keep
        case "f", "а": return .favorite
        case "s", "і", "ы": return .skip
        default: return nil
        }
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
            Text("← видалити · → залишити · ↑ обране · ↓ відкласти · ⌘Z скасувати · пробіл відтворити · I інфо · B серія · ⌘⌫ черга")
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
        return "Переглянуто \(model.reviewedCount.formatted()) із \(model.count.formatted())\(deferred) · у черзі \(model.queueCount.formatted()) (\(bytes))"
    }
}
