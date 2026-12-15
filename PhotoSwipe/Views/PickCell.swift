import Photos
import SwiftUI

/// Найкращі значення в групі: їх підсвічено зеленим у підписах кадрів (як у PhotoSweeper).
struct GroupBest {
    let pixels: Int
    let bytes: Int64
    let quality: Double?

    init(_ items: [ReviewModel.SeriesItem]) {
        self.init(pixels: items.map(\.pixels), bytes: items.map(\.bytes), qualities: items.compactMap(\.quality))
    }

    init(pixels: [Int], bytes: [Int64], qualities: [QualityMetrics]) {
        self.pixels = pixels.max() ?? 0
        self.bytes = bytes.max() ?? 0
        let scores = qualities.map { AutoMark.qualityScore($0) }
        // Підсвічувати якість має сенс, лише коли її пораховано хоча б для двох кадрів.
        quality = scores.count >= 2 ? scores.max() : nil
    }

    func isBest(pixels value: Int) -> Bool { value == pixels && value > 0 }
    func isBest(bytes value: Int64) -> Bool { value == bytes && value > 0 }
    func isBest(quality metrics: QualityMetrics?) -> Bool {
        guard let quality, let metrics else { return false }
        return abs(AutoMark.qualityScore(metrics) - quality) < 0.0001
    }
}

/// Рядок метаданих кадру: роздільність, розмір, якість. Найкраще в групі — зеленим.
struct MetaLine: View {
    let dimensions: String
    let pixels: Int
    let bytes: Int64
    let quality: QualityMetrics?
    let date: Date?
    let best: GroupBest
    var showsTime = false

    init(dimensions: String, pixels: Int, bytes: Int64, quality: QualityMetrics?, date: Date?,
         best: GroupBest, showsTime: Bool = false) {
        self.dimensions = dimensions
        self.pixels = pixels
        self.bytes = bytes
        self.quality = quality
        self.date = date
        self.best = best
        self.showsTime = showsTime
    }

    init(item: ReviewModel.SeriesItem, best: GroupBest, showsTime: Bool = false) {
        self.init(dimensions: "\(item.asset.pixelWidth)×\(item.asset.pixelHeight)", pixels: item.pixels,
                  bytes: item.bytes, quality: item.quality, date: item.asset.creationDate,
                  best: best, showsTime: showsTime)
    }

    var body: some View {
        HStack(spacing: 8) {
            if showsTime, let date {
                Text(date.formatted(date: .omitted, time: .standard))
            }
            chip(dimensions, best: best.isBest(pixels: pixels))
            chip(bytes.formatted(.byteCount(style: .file)), best: best.isBest(bytes: bytes))
            if let quality {
                if quality.isSuspicious {
                    Label(quality.flagsText, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    chip("якість \(Self.qualityText(quality))", best: best.isBest(quality: quality))
                }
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

    /// Оцінка 0…100 для людини (з тієї ж формули, що й автовибір).
    static func qualityText(_ metrics: QualityMetrics) -> String {
        let score = AutoMark.qualityScore(metrics) // приблизно −2…1.3
        return String(Int((min(max((score + 1) / 2.3, 0), 1) * 100).rounded()))
    }
}

/// Підписи комбінованої оцінки під кадрами групи: «оцінка 62 · менш різке».
struct ScoreLabels {
    let scores: [String: AutoMark.Score]
    let bestId: String?
    let settings: SimilarGrouping.Settings

    /// nil, якщо автовибір не комбінований.
    func text(_ id: String) -> String? {
        guard settings.rule == .smart, let score = scores[id] else { return nil }
        var text = "оцінка \(Int(score.value.rounded()))"
        if id != bestId, let bestId, let best = scores[bestId] {
            text += " · " + AutoMark.drawback(score, against: best, weights: settings.weights)
        }
        return text
    }
}

/// Кадр у сітці серії чи групи схожих: клік — залишити / прибрати.
struct PickCell: View {
    @Environment(ReviewModel.self) private var model
    let item: ReviewModel.SeriesItem
    let isKept: Bool
    var isBest = false
    let best: GroupBest
    var scoreText: String?
    @State private var image: NSImage?
    @State private var requestID: PHImageRequestID?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            thumbnail
            MetaLine(item: item, best: best, showsTime: true)
                .padding(.horizontal, 2)
            if let scoreText {
                Text(scoreText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isBest ? Color.green : Color.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 2)
            }
        }
        .contentShape(Rectangle())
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
                if isBest {
                    Label("Найкращий", systemImage: "star.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                // Чинне рішення: знімок у `item` міг застаріти, поки група чекала розбору.
                if let decision = model.decision(forAssetId: item.id) {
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
            .onAppear {
                requestID = model.requestThumbnail(for: item.asset, side: 600) { image = $0 }
            }
            .onDisappear {
                if let requestID { model.cancelThumbnail(requestID) }
                requestID = nil
            }
    }
}
