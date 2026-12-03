import Photos
import SwiftUI

/// Стрічка превʼю внизу: поточний кадр по центру, сусіди з обох боків.
/// Прокручується (трекпад або Shift + коліщатко), мініатюра під курсором збільшується,
/// клік переходить до кадру. Оцінені кадри приглушені й мають позначку рішення.
struct FilmstripView: View {
    let model: ReviewModel

    static let cellSize: CGFloat = 52
    static let currentSize: CGFloat = 66
    static let hoverSize: CGFloat = 112
    static let spacing: CGFloat = 6
    static let height: CGFloat = hoverSize + 14

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .bottom, spacing: Self.spacing) {
                        ForEach(model.filmstrip) { entry in
                            FilmstripCell(model: model, entry: entry, isCurrent: entry.position == model.index)
                                .onTapGesture { model.jump(to: entry.position) }
                        }
                    }
                    // Поля по пів ширини, щоб перший і останній кадри теж ставали по центру.
                    .padding(.horizontal, max(0, geometry.size.width / 2 - Self.currentSize / 2))
                    .padding(.bottom, 7)
                    .frame(height: Self.height, alignment: .bottom)
                }
                .onAppear { center(proxy, animated: false) }
                .onChange(of: model.index) { center(proxy, animated: true) }
            }
        }
        .frame(height: Self.height)
        .background(Color.black.opacity(0.92))
    }

    private func center(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let id = model.currentAsset?.localIdentifier else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .center) }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
    }
}

private struct FilmstripCell: View {
    let model: ReviewModel
    let entry: ReviewModel.FilmstripEntry
    let isCurrent: Bool
    @State private var asset: PHAsset?
    @State private var image: NSImage?
    @State private var requestID: PHImageRequestID?
    @State private var isHovered = false

    private var baseSize: CGFloat { isCurrent ? FilmstripView.currentSize : FilmstripView.cellSize }

    private var decision: Decision? {
        _ = model.decisionsVersion // оновлювати позначку після кожного рішення
        return model.decision(forAssetId: entry.id)
    }

    var body: some View {
        let decision = decision
        let accent = decision?.kind.color
        Color.white.opacity(0.08)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                }
            }
            // Категорія рішення: кольорова смуга знизу і значок у кольорі.
            .overlay(alignment: .bottom) {
                if let accent {
                    accent.frame(height: 4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let decision {
                    Image(systemName: decision.kind.icon)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(decision.kind.color, in: Circle())
                        .padding(.trailing, 3)
                        .padding(.bottom, 6)
                }
            }
            // Ймовірне сміття (розмите, темне…) серед ще не оцінених.
            .overlay(alignment: .topTrailing) {
                if decision == nil, !model.qualityFlags(forAssetId: entry.id).isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, .orange)
                        .padding(3)
                }
            }
            // Тип файлу: відео, Live Photo, скріншот.
            .overlay(alignment: .topLeading) {
                if let mediaIcon {
                    Image(systemName: mediaIcon)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                        .padding(3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isCurrent ? Color.white : (accent ?? .clear), lineWidth: 2)
            }
            .opacity(decision != nil && !isCurrent && !isHovered ? 0.7 : 1)
            .frame(width: baseSize, height: baseSize)
            // Збільшення вгору від нижнього краю, поверх сусідів.
            .scaleEffect(isHovered ? FilmstripView.hoverSize / baseSize : 1, anchor: .bottom)
            .shadow(color: .black.opacity(isHovered ? 0.6 : 0), radius: 8, y: 2)
            .zIndex(isHovered ? 1 : 0)
            .animation(.spring(duration: 0.18), value: isHovered)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .help(asset?.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "")
            .onAppear(perform: load)
            .onDisappear {
                if let requestID { model.cancelThumbnail(requestID) }
                requestID = nil
            }
    }

    private var mediaIcon: String? {
        guard let asset else { return nil }
        if asset.mediaType == .video { return "video.fill" }
        if asset.mediaSubtypes.contains(.photoLive) { return "livephoto" }
        if asset.mediaSubtypes.contains(.photoScreenshot) { return "camera.viewfinder" }
        return nil
    }

    private func load() {
        guard requestID == nil else { return }
        let asset = model.filmstripAsset(at: entry.position)
        self.asset = asset
        guard let asset, image == nil else { return }
        // 240 px — щоб і збільшена мініатюра була різкою.
        requestID = model.requestThumbnail(for: asset, side: 240) { image = $0 }
    }
}

extension Decision.Kind {
    /// Колір категорії в стрічці й на мітках: залишити — зелений, у черзі — червоний,
    /// обране — рожевий, відкладено — помаранчевий.
    var color: Color {
        switch self {
        case .keep: .green
        case .delete: .red
        case .favorite: .pink
        case .skip: .orange
        }
    }
}
