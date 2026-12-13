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

            media
                .offset(x: model.swipeOffset.width * 0.6, y: model.swipeOffset.height * 0.6)
                .rotationEffect(.degrees(Double(model.swipeOffset.width) / 40))
                .animation(.spring(duration: 0.25), value: model.swipeOffset == .zero)

            SwipeHint(offset: model.swipeOffset, isQueued: model.currentDecision?.kind == .delete)

            if model.isLoading || model.isLoadingPlayback || model.isLoadingZoom {
                LoadingBadge(progress: model.isLoadingPlayback ? nil : (model.isLoadingZoom ? model.zoomProgress : model.cloudProgress),
                             title: model.isLoadingZoom ? "Повна версія" : "iCloud")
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
                if let quality = model.currentQuality, quality.isSuspicious, model.currentDecision == nil {
                    Label("Ймовірно " + quality.flagsText, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                if model.zoom.isZoomed {
                    Label("\(Int((model.zoom.scale * 100).rounded()))% · 0 — скинути", systemImage: "plus.magnifyingglass")
                        .font(.callout.weight(.medium).monospacedDigit())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(12)
            .allowsHitTesting(false)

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

            VStack(spacing: 8) {
                if let hint = model.hint {
                    Text(hint)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                if model.currentAsset?.mediaType == .video, !model.isPlaying {
                    StoryboardView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 16)
        }
        .background(SwipeArea(model: model))
        .clipped()
        .onChange(of: model.zoom.isZoomed) { model.loadZoomImageIfNeeded() }
    }

    @ViewBuilder
    private var media: some View {
        Group {
            if let player = model.player {
                // Без hit testing: клавіатура лишається за головним видом (пробіл = пауза).
                PlayerView(player: player)
                    .allowsHitTesting(false)
            } else if let livePhoto = model.livePhoto {
                LivePhotoView(livePhoto: livePhoto)
                    .allowsHitTesting(false)
            } else if let image = model.zoomImage ?? model.image {
                ZoomableImage(image: image,
                              pixelWidth: CGFloat(model.currentAsset?.pixelWidth ?? Int(image.size.width)),
                              zoom: model.zoom,
                              blur: model.isDegraded && model.zoomImage == nil ? 6 : 0)
                    .animation(.easeOut(duration: 0.15), value: model.isDegraded)
            } else if let error = model.loadError {
                ContentUnavailableView("Не вдалося завантажити",
                                       systemImage: "exclamationmark.icloud",
                                       description: Text(error))
            }
        }
    }
}

/// Власна обгортка замість SwiftUI `VideoPlayer`: той не підтягує AVKit.framework,
/// і застосунок падає під час створення плеєра.
private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = KeyPassingPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}

/// Не забирає фокус клавіатури: пробіл і стрілки обробляє головний вид.
private final class KeyPassingPlayerView: AVPlayerView {
    override var acceptsFirstResponder: Bool { false }
}

/// Підказка під час свайпу: вгору — «Альбоми», вниз — «У чергу» або «Зняти з черги».
private struct SwipeHint: View {
    let offset: CGSize
    let isQueued: Bool

    var body: some View {
        let progress = min(1, abs(offset.height) / SwipeNSView.threshold)
        if offset.height != 0, progress > 0.15 {
            let isUp = offset.height < 0
            let (title, icon, color): (String, String, Color) = if isUp {
                ("Альбоми", "rectangle.stack.badge.plus", .blue)
            } else if isQueued {
                ("Зняти з черги", "arrow.uturn.backward", .gray)
            } else {
                ("У чергу", Decision.Kind.delete.icon, Decision.Kind.delete.color)
            }
            Label(title, systemImage: icon)
                .font(.title.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(color.opacity(0.35 + 0.55 * progress), in: Capsule())
                .scaleEffect(0.85 + 0.15 * progress)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isUp ? .top : .bottom)
                .padding(40)
                .allowsHitTesting(false)
        }
    }
}

private struct LoadingBadge: View {
    let progress: Double?
    var title = "iCloud"

    var body: some View {
        VStack(spacing: 8) {
            if let progress {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                Text("\(title) \(Int(progress * 100))%")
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
            .foregroundStyle(kind.color)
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
