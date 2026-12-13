import AppKit
import SwiftUI

/// Свайпи двома пальцями на трекпаді над великим фото:
/// вгору — меню альбомів, вниз — у чергу чи з черги, вліво — залишити й далі, вправо — назад.
/// Коли фото збільшене, той самий жест панорамує. Коліщатко миші не чіпається.
struct SwipeArea: NSViewRepresentable {
    let model: ReviewModel

    func makeNSView(context: Context) -> SwipeNSView {
        let view = SwipeNSView()
        view.model = model
        return view
    }

    func updateNSView(_ view: SwipeNSView, context: Context) {
        view.model = model
    }

    static func dismantleNSView(_ view: SwipeNSView, coordinator: ()) {
        view.removeMonitor()
    }
}

private struct EventBox: @unchecked Sendable {
    let event: NSEvent?
}

final class SwipeNSView: NSView {
    /// Відстань пальців, після якої свайп спрацьовує.
    static let threshold: CGFloat = 120
    /// Після стількох пунктів руху вісь фіксується.
    static let axisLock: CGFloat = 8

    private enum Axis { case horizontal, vertical }

    weak var model: ReviewModel?
    nonisolated(unsafe) private var monitor: Any?
    private var isActive = false
    private var isPanning = false
    private var total: CGSize = .zero
    private var axis: Axis?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeMonitor()
        guard window != nil else { return }
        // Локальний монітор викликається на головному потоці; NSEvent не Sendable, тож у коробці.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let box = EventBox(event: event)
            return MainActor.assumeIsolated {
                EventBox(event: self.map { $0.handle(box.event!) } ?? box.event)
            }.event
        }
    }

    func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Повертає nil, якщо подію забрано (свайп чи панорама), інакше передає її далі.
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let model, let window, event.window === window, window.attachedSheet == nil,
              event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return event }

        if event.phase.contains(.began) {
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point), model.currentAsset != nil else { return event }
            isActive = true
            isPanning = model.zoom.isZoomed
            total = .zero
            axis = nil
            return nil
        }
        guard isActive else { return event }

        // Напрямок пальців у координатах SwiftUI (y вниз), незалежно від «природного» прокручування.
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if !event.isDirectionInvertedFromDevice {
            dx = -dx
            dy = -dy
        }

        if event.phase.contains(.changed) {
            if isPanning {
                model.zoom.pan(by: CGSize(width: dx, height: dy))
                return nil
            }
            total.width += dx
            total.height += dy
            if axis == nil, max(abs(total.width), abs(total.height)) > Self.axisLock {
                axis = abs(total.width) > abs(total.height) ? .horizontal : .vertical
            }
            switch axis {
            case .horizontal: model.swipeOffset = CGSize(width: total.width, height: 0)
            case .vertical: model.swipeOffset = CGSize(width: 0, height: total.height)
            case nil: break
            }
            return nil
        }

        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            let cancelled = event.phase.contains(.cancelled)
            isActive = false
            if !isPanning {
                model.endSwipe(cancelled ? .zero : total, vertical: axis == .vertical, threshold: Self.threshold)
            }
            isPanning = false
            return nil
        }
        return nil
    }
}
