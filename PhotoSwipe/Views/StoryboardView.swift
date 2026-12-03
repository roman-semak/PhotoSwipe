import SwiftUI

/// Розкадровка відео: 8 кадрів, рівномірно по тривалості. Клік — відтворити з цього моменту.
struct StoryboardView: View {
    let model: ReviewModel

    var body: some View {
        Group {
            switch model.storyboard {
            case .none:
                EmptyView()
            case .loading:
                ProgressView().controlSize(.small)
                    .padding(10)
                    .background(.ultraThinMaterial, in: Capsule())
            case .cloudOnly:
                Label("Розкадровка недоступна: відео в iCloud (пробіл — відтворити)", systemImage: "icloud")
                    .font(.callout)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
            case let .frames(frames):
                HStack(spacing: 4) {
                    ForEach(frames) { frame in
                        Image(nsImage: frame.image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 112, height: 70)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(alignment: .bottomTrailing) {
                                Text(ReviewModel.formatDuration(frame.time))
                                    .font(.caption2.monospacedDigit())
                                    .padding(.horizontal, 4)
                                    .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 3))
                                    .padding(3)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { model.play(from: frame.time) }
                            .help("Відтворити з \(ReviewModel.formatDuration(frame.time))")
                    }
                }
                .padding(6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .foregroundStyle(.white)
    }
}
