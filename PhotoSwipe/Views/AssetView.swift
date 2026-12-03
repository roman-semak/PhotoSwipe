import AVKit
import Photos
import SwiftUI

/// Велике зображення поточного елемента з індикатором завантаження з iCloud,
/// відтворенням відео й Live Photo (пробіл) і панеллю інформації (I).
struct AssetView: View {
    let model: ReviewModel

    var body: some View {
        ZStack {
            Color.black

            if let player = model.player {
                // Без hit testing: клавіатура лишається за головним видом (пробіл = пауза).
                VideoPlayer(player: player)
                    .allowsHitTesting(false)
            } else if let livePhoto = model.livePhoto {
                LivePhotoView(livePhoto: livePhoto)
                    .allowsHitTesting(false)
            } else if let image = model.image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .blur(radius: model.isDegraded ? 6 : 0)
                    .animation(.easeOut(duration: 0.15), value: model.isDegraded)
            } else if let error = model.loadError {
                ContentUnavailableView("Не вдалося завантажити",
                                       systemImage: "exclamationmark.icloud",
                                       description: Text(error))
            }

            if model.isLoading || model.isLoadingPlayback {
                LoadingBadge(progress: model.isLoadingPlayback ? nil : model.cloudProgress)
            }

            VStack(alignment: .leading, spacing: 8) {
                if let asset = model.currentAsset {
                    MediaBadge(asset: asset, isPlaying: model.isPlaying)
                }
                if model.series.count >= 2 {
                    Label("Серія з \(model.series.count) кадрів · B — вибрати найкращі", systemImage: "square.stack.3d.down.right")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(12)

            VStack(alignment: .trailing, spacing: 8) {
                if let decision = model.currentDecision {
                    DecisionBadge(kind: decision.kind)
                }
                if let info = model.info {
                    InfoPanel(info: info)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(12)
        }
        .clipped()
    }
}

private struct LoadingBadge: View {
    let progress: Double?

    var body: some View {
        VStack(spacing: 8) {
            if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                Text("iCloud \(Int(progress * 100))%")
                    .font(.caption.monospacedDigit())
            } else {
                ProgressView()
                    .progressViewStyle(.circular)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(16)
    }
}

/// Рішення, яке вже прийнято для цього елемента (видно, коли переглянуті не приховано).
private struct DecisionBadge: View {
    let kind: Decision.Kind

    var body: some View {
        Label(kind.title, systemImage: kind.icon)
            .font(.callout.weight(.medium))
            .foregroundStyle(kind == .delete ? .red : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
    }
}

private struct MediaBadge: View {
    let asset: PHAsset
    let isPlaying: Bool

    var body: some View {
        if let label {
            Label(label.title, systemImage: label.icon)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
        }
    }

    private var label: (title: String, icon: String)? {
        let hint = isPlaying ? " · пробіл — стоп" : " · пробіл — відтворити"
        if asset.mediaType == .video {
            return ("Відео \(ReviewModel.formatDuration(asset.duration))\(hint)", "video.fill")
        }
        if asset.mediaSubtypes.contains(.photoLive) { return ("Live\(hint)", "livephoto") }
        if asset.mediaSubtypes.contains(.photoScreenshot) { return ("Скріншот", "camera.viewfinder") }
        return nil
    }
}

/// Панель інформації (I): дата, файл, розмір, тип, локація.
private struct InfoPanel: View {
    let info: ReviewModel.AssetInfo

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
            row("Дата", info.date?.formatted(date: .long, time: .shortened) ?? "—")
            row("Файл", info.filename ?? "—")
            row("Розмір", info.bytes.formatted(.byteCount(style: .file)))
            row("Тип", info.kind + (info.isFavorite ? " · ♥ обране" : ""))
            row("Пікселі", info.dimensions)
            if let duration = info.duration { row("Тривалість", duration) }
            GridRow {
                Text("Локація").foregroundStyle(.secondary)
                if let location = info.location {
                    Button(String(format: "%.4f, %.4f", location.latitude, location.longitude)) {
                        let url = URL(string: "https://maps.apple.com/?ll=\(location.latitude),\(location.longitude)&q=%D0%A4%D0%BE%D1%82%D0%BE")!
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(.link)
                    .help("Відкрити в Картах")
                } else {
                    Text("—")
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .padding(12)
        .frame(width: 300, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).lineLimit(2)
        }
    }
}
