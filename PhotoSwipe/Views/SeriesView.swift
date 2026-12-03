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
                Button("Залишити всі") { model.seriesKeep = Set(model.seriesItems.map(\.id)) }
                Button("Жодного") { model.seriesKeep = [] }
            }
            .padding(16)
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                    ForEach(model.seriesItems) { item in
                        SeriesCell(item: item, isKept: model.seriesKeep.contains(item.id))
                            .onTapGesture { model.toggleSeriesKeep(item.id) }
                    }
                }
                .padding(12)
            }
            Divider()
            HStack(spacing: 12) {
                Text("Клік — залишити / прибрати. Вибрані стануть «залишити», решта піде в чергу на видалення.")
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

private struct SeriesCell: View {
    @Environment(ReviewModel.self) private var model
    let item: ReviewModel.SeriesItem
    let isKept: Bool
    @State private var image: NSImage?
    @State private var requestID: PHImageRequestID?

    var body: some View {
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
            .overlay(alignment: .bottomLeading) {
                if let decision = item.decision {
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
            .contentShape(Rectangle())
            .onAppear {
                requestID = model.requestThumbnail(for: item.asset, side: 600) { image = $0 }
            }
            .onDisappear {
                if let requestID { model.cancelThumbnail(requestID) }
                requestID = nil
            }
    }
}
