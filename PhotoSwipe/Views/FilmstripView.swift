import Photos
import SwiftUI

/// Стрічка превʼю внизу: поточний кадр завжди по центру, сусіди з обох боків.
/// Оцінені кадри приглушені й мають позначку рішення; клік — перейти до кадру.
struct FilmstripView: View {
    let model: ReviewModel

    static let cellSize: CGFloat = 60
    static let currentSize: CGFloat = 76
    static let spacing: CGFloat = 6

    private struct Slot: Identifiable {
        let id: String
        let item: ReviewModel.FilmstripItem?
    }

    var body: some View {
        GeometryReader { geometry in
            let side = sideCount(for: geometry.size.width)
            HStack(spacing: Self.spacing) {
                ForEach(slots(side: side)) { slot in
                    if let item = slot.item {
                        FilmstripCell(model: model, item: item, isCurrent: item.position == model.index)
                            .onTapGesture { model.jump(to: item.position) }
                            .help(item.asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "")
                    } else {
                        Color.clear.frame(width: Self.cellSize, height: Self.cellSize)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(.easeOut(duration: 0.18), value: model.index)
        }
        .frame(height: Self.currentSize + 16)
        .clipped()
        .background(Color.black.opacity(0.92))
    }

    /// Скільки кадрів влізе з кожного боку від центрального.
    private func sideCount(for width: CGFloat) -> Int {
        let free = width - Self.currentSize - 2 * Self.spacing
        let perSide = Int(free / 2 / (Self.cellSize + Self.spacing))
        return max(0, min(ReviewModel.filmstripRadius, perSide))
    }

    /// Завжди 2·side + 1 місць, тож поточний кадр по центру навіть на початку й у кінці списку.
    private func slots(side: Int) -> [Slot] {
        guard let index = model.index else { return [] }
        let byPosition = Dictionary(model.filmstrip.map { ($0.position, $0) }, uniquingKeysWith: { a, _ in a })
        return (-side...side).map { offset in
            if let item = byPosition[index + offset] {
                Slot(id: item.id, item: item)
            } else {
                Slot(id: "empty\(offset)", item: nil)
            }
        }
    }
}

private struct FilmstripCell: View {
    let model: ReviewModel
    let item: ReviewModel.FilmstripItem
    let isCurrent: Bool
    @State private var image: NSImage?
    @State private var requestID: PHImageRequestID?

    private var size: CGFloat { isCurrent ? FilmstripView.currentSize : FilmstripView.cellSize }

    var body: some View {
        Color.white.opacity(0.08)
            .frame(width: size, height: size)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let decision = item.decision, !isCurrent {
                    Image(systemName: decision.kind.icon)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(decision.kind == .delete ? .red : .white)
                        .padding(3)
                        .background(.black.opacity(0.6), in: Circle())
                        .padding(3)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if item.asset.mediaType == .video {
                    Image(systemName: "video.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.white)
                        .padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isCurrent ? Color.white : Color.clear, lineWidth: 2)
            }
            .opacity(item.decision != nil && !isCurrent ? 0.45 : 1)
            .contentShape(Rectangle())
            .onAppear {
                requestID = model.requestThumbnail(for: item.asset, side: 160) { image = $0 }
            }
            .onDisappear {
                if let requestID { model.cancelThumbnail(requestID) }
                requestID = nil
            }
    }
}
