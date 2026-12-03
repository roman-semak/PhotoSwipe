import AppKit
import SwiftUI

struct AccessDeniedView: View {
    var isRestricted: Bool

    private static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"
    )!

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield")
                .font(.system(size: 56))
                .foregroundStyle(.orange)
            Text("Немає доступу до Photos")
                .font(.title2.bold())
            Text(isRestricted
                 ? "Доступ до бібліотеки Photos обмежено політикою цього Мака."
                 : "Відкрийте System Settings → Privacy & Security → Photos і надайте PhotoSwipe повний доступ. Після повернення застосунок оновиться сам.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 420)
            if !isRestricted {
                Button("Відкрити System Settings") {
                    NSWorkspace.shared.open(Self.settingsURL)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }
}
