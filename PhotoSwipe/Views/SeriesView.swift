import Photos
import SwiftUI

/// Серія схожих кадрів: вибрати найкращі, решта йде в чергу однією дією.
struct SeriesView: View {
    @Environment(ReviewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var isComparing = false

    private var deleteCount: Int { model.seriesItems.count - model.seriesKeep.count }

    var body: some View {
        if isComparing {
            CompareView(items: model.seriesItems) { winners in
                if let winners { model.seriesKeep = winners }
                isComparing = false
            }
            .frame(minWidth: 1000, minHeight: 640)
        } else {
            grid
        }
    }

    private var grid: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("Серія з \(model.seriesItems.count) кадрів")
                    .font(.title2.bold())
                if let first = model.seriesItems.first?.asset.creationDate {
                    Text(first.formatted(date: .long, time: .standard))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Порівняти попарно") { isComparing = true }
                    .keyboardShortcut("c", modifiers: [])
                    .help("Два кадри поруч зі спільним зумом (C)")
                    .disabled(model.seriesItems.count < 2)
                Button("Автовибір") { model.autoMarkSeries() }
                    .keyboardShortcut("a", modifiers: [])
                    .help("Залишити найкращий кадр: \(model.similarScan.settings.rule.title.lowercased()) (A)")
                Button("Залишити всі") { model.seriesKeep = Set(model.seriesItems.map(\.id)) }
                Button("Жодного") { model.seriesKeep = [] }
            }
            .padding(16)
            Divider()
            ScrollView {
                let best = GroupBest(model.seriesItems)
                let settings = model.similarScan.settings
                let scores = ScoreLabels(
                    scores: AutoMark.scores(model.seriesItems.map(\.candidate), weights: settings.weights),
                    bestId: model.seriesBestId, settings: settings
                )
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 12) {
                    ForEach(model.seriesItems) { item in
                        PickCell(item: item, isKept: model.seriesKeep.contains(item.id),
                                 isBest: item.id == model.seriesBestId, best: best,
                                 scoreText: scores.text(item.id))
                            .onTapGesture { model.toggleSeriesKeep(item.id) }
                    }
                }
                .padding(12)
            }
            Divider()
            HStack(spacing: 12) {
                Text("Клік — залишити / прибрати, A — автовибір. Зеленим — найкраще значення в серії.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Скасувати") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Залишити \(model.seriesKeep.count), у чергу \(deleteCount)") {
                    model.applySeries()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(minWidth: 820, minHeight: 560)
    }
}
