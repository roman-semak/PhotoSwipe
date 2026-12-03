import SwiftUI

/// Зображення з зумом: подвійний клік (вписати ↔ 1:1), щипок трекпадом, перетягування при зумі.
struct ZoomableImage: View {
    let image: NSImage
    /// Справжні пікселі фото (зображення може бути зменшеною версією).
    let pixelWidth: CGFloat
    let zoom: ZoomState
    var blur: CGFloat = 0

    @Environment(\.displayScale) private var displayScale
    @State private var magnifyBase: CGFloat?
    @State private var lastDrag: CGSize = .zero

    var body: some View {
        GeometryReader { geometry in
            let fitted = Self.fit(image.size, in: geometry.size)
            Image(nsImage: image)
                .resizable()
                .interpolation(zoom.isZoomed ? .high : .medium)
                .frame(width: fitted.width, height: fitted.height)
                .blur(radius: blur)
                .scaleEffect(zoom.scale)
                .offset(zoom.offset)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture(count: 2).onEnded { value in
                        withAnimation(.easeOut(duration: 0.2)) { zoom.toggle(at: value.location) }
                    }
                )
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { value in
                            let base = magnifyBase ?? zoom.scale
                            magnifyBase = base
                            zoom.zoom(to: base * value.magnification, anchor: value.startLocation)
                        }
                        .onEnded { _ in magnifyBase = nil }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            guard zoom.isZoomed else { return }
                            zoom.pan(by: CGSize(width: value.translation.width - lastDrag.width,
                                                height: value.translation.height - lastDrag.height))
                            lastDrag = value.translation
                        }
                        .onEnded { _ in lastDrag = .zero }
                )
                .onAppear { layout(geometry.size, fitted) }
                .onChange(of: geometry.size) { layout(geometry.size, fitted) }
                .onChange(of: image.size) { layout(geometry.size, fitted) }
        }
        .clipped()
    }

    private func layout(_ container: CGSize, _ fitted: CGSize) {
        zoom.layout(container: container, fitted: fitted, pixelWidth: pixelWidth, displayScale: displayScale)
    }

    static func fit(_ size: CGSize, in container: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return container }
        let s = min(container.width / size.width, container.height / size.height)
        return CGSize(width: size.width * s, height: size.height * s)
    }
}
