import Observation
import SwiftUI

/// Зум і панорама зображення. Спільний для двох панелей у порівнянні серії.
/// Зображення вписане по центру контейнера, потім масштабоване навколо центру і зсунуте на `offset`.
@MainActor
@Observable
final class ZoomState {
    static let maxScale: CGFloat = 8

    private(set) var scale: CGFloat = 1
    private(set) var offset: CGSize = .zero

    /// Розмір контейнера і вписаного зображення при масштабі 1 (оновлює ZoomableImage).
    @ObservationIgnored private var container: CGSize = .zero
    @ObservationIgnored private var fitted: CGSize = .zero
    /// Масштаб, за якого один піксель фото = один піксель екрана.
    @ObservationIgnored private var actualScale: CGFloat = 2

    var isZoomed: Bool { scale > 1.01 }

    func layout(container: CGSize, fitted: CGSize, pixelWidth: CGFloat, displayScale: CGFloat) {
        self.container = container
        self.fitted = fitted
        if fitted.width > 0, displayScale > 0 {
            actualScale = pixelWidth / displayScale / fitted.width
        }
        clampOffset()
    }

    /// Подвійний клік або Z: вписати ↔ 1:1 (не менше 2×) у точці кліку.
    func toggle(at point: CGPoint? = nil) {
        if isZoomed {
            reset()
        } else {
            zoom(to: min(max(actualScale, 2), Self.maxScale), anchor: point)
        }
    }

    /// Змінити масштаб так, щоб точка `anchor` (у координатах контейнера) лишилась під курсором.
    func zoom(to newScale: CGFloat, anchor: CGPoint? = nil) {
        let s = min(max(newScale, 1), Self.maxScale)
        let center = CGPoint(x: container.width / 2, y: container.height / 2)
        let a = anchor ?? center
        let qx = (a.x - center.x - offset.width) / scale
        let qy = (a.y - center.y - offset.height) / scale
        offset = CGSize(width: a.x - center.x - qx * s, height: a.y - center.y - qy * s)
        scale = s
        clampOffset()
    }

    func pan(by delta: CGSize) {
        guard isZoomed else { return }
        offset.width += delta.width
        offset.height += delta.height
        clampOffset()
    }

    func reset() {
        scale = 1
        offset = .zero
    }

    private func clampOffset() {
        guard isZoomed else {
            offset = .zero
            return
        }
        let maxX = max(0, (fitted.width * scale - container.width) / 2)
        let maxY = max(0, (fitted.height * scale - container.height) / 2)
        offset.width = min(max(offset.width, -maxX), maxX)
        offset.height = min(max(offset.height, -maxY), maxY)
    }
}
