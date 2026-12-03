import Photos
import PhotosUI
import SwiftUI

/// PHLivePhotoView (AppKit) у SwiftUI. Відтворює Live Photo одразу після появи.
struct LivePhotoView: NSViewRepresentable {
    let livePhoto: PHLivePhoto

    func makeNSView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .aspectFit
        return view
    }

    func updateNSView(_ view: PHLivePhotoView, context: Context) {
        guard view.livePhoto !== livePhoto else { return }
        view.livePhoto = livePhoto
        view.startPlayback(with: .full)
    }
}
