import Photos
import SwiftUI

/// Попарне порівняння кадрів серії, як турнір: зліва найкращий досі, справа наступний претендент.
/// ← лишає лівий, → правий (він стає найкращим), ↑ обидва. Зум спільний для обох панелей.
struct CompareView: View {
    let items: [ReviewModel.SeriesItem]
    /// Переможці (кадри, які залишити) або nil, якщо порівняння перервано.
    let onFinish: (Set<String>?) -> Void

    @State private var leader = 0
    @State private var challenger = 1
    @State private var keptToo: Set<String> = []
    @State private var zoom = ZoomState()
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Порівняння: кадр \(leader + 1) проти \(challenger + 1)")
                    .font(.title2.bold())
                Text("лишилось \(items.count - challenger - 1)")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Подвійний клік або щипок — зум для обох")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            let best = GroupBest([items[leader], items[challenger]])
            HStack(spacing: 2) {
                ComparePane(item: items[leader], zoom: zoom, caption: "← цей", best: best)
                ComparePane(item: items[challenger], zoom: zoom, caption: "цей →", best: best)
            }
            .background(Color.black)
            Divider()
            HStack(spacing: 12) {
                Button("Назад до сітки") { onFinish(nil) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("← Лівий") { pick(.left) }
                Button("↑ Обидва") { pick(.both) }
                Button("Правий →") { pick(.right) }
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onAppear { isFocused = true }
        .onKeyPress(phases: .down) { press in
            switch press.key {
            case .leftArrow: pick(.left)
            case .rightArrow: pick(.right)
            case .upArrow: pick(.both)
            default:
                switch press.characters.lowercased() {
                case "z", "я": withAnimation(.easeOut(duration: 0.2)) { zoom.toggle() }
                case "0": zoom.reset()
                default: return .ignored
                }
            }
            return .handled
        }
    }

    private enum Choice { case left, right, both }

    private func pick(_ choice: Choice) {
        switch choice {
        case .left: break
        case .right: leader = challenger
        case .both: keptToo.insert(items[challenger].id)
        }
        let next = challenger + 1
        guard next < items.count else {
            onFinish(keptToo.union([items[leader].id]))
            return
        }
        challenger = next
    }
}

private struct ComparePane: View {
    @Environment(ReviewModel.self) private var model
    let item: ReviewModel.SeriesItem
    let zoom: ZoomState
    let caption: String
    let best: GroupBest
    @State private var image: NSImage?
    @State private var requestID: PHImageRequestID?

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                if let image {
                    ZoomableImage(image: image, pixelWidth: CGFloat(item.asset.pixelWidth), zoom: zoom)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text(caption + (item.asset.creationDate.map { " · " + $0.formatted(date: .omitted, time: .standard) } ?? ""))
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Метадані двох кадрів поруч: краще значення зеленим.
            MetaLine(item: item, best: best)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(.bar)
        }
        .task(id: item.id) {
            if let requestID { model.cancelDisplayImage(requestID) }
            image = nil
            requestID = model.requestDisplayImage(for: item.asset) { image = $0 }
        }
        .onDisappear {
            if let requestID { model.cancelDisplayImage(requestID) }
            requestID = nil
        }
    }
}
