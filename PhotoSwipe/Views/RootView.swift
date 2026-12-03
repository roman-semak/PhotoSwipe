import Photos
import SwiftUI

struct RootView: View {
    @Environment(LibraryService.self) private var library
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch library.status {
            case .notDetermined:
                RequestAccessView()
            case .authorized, .limited:
                VStack(spacing: 0) {
                    if library.status == .limited { LimitedAccessBanner() }
                    ReviewView()
                }
            default: // .denied, .restricted
                AccessDeniedView(isRestricted: library.status == .restricted)
                    .padding(32)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { library.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { library.refresh() }
        }
    }
}

private struct LimitedAccessBanner: View {
    var body: some View {
        Text("Обмежений доступ: видно лише вибрані фото. Дайте повний доступ у System Settings → Privacy & Security → Photos.")
            .font(.callout)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity)
            .padding(8)
            .background(.bar)
    }
}

private struct RequestAccessView: View {
    @Environment(LibraryService.self) private var library

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("PhotoSwipe потрібен доступ до Photos")
                .font(.title2.bold())
            Text("Застосунок показує фото й відео з вашої бібліотеки, щоб швидко вирішити, що залишити. Оберіть «Повний доступ» у системному запиті.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            Button("Надати доступ") {
                Task { await library.requestAccess() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding(32)
    }
}
