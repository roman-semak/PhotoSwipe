import Foundation

/// Альбом «PhotoSwipe Trash» у Photos — дзеркало черги на видалення.
enum AlbumSync {
    static let albumTitle = "PhotoSwipe Trash"

    /// Що додати в альбом і що з нього прибрати, щоб він збігся з чергою. Відсортовано для стабільності.
    static func diff(current: Set<String>, wanted: Set<String>) -> (add: [String], remove: [String]) {
        (wanted.subtracting(current).sorted(), current.subtracting(wanted).sorted())
    }
}
