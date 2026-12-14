import SwiftUI

@main
struct PhotoSwipeApp: App {
    @State private var library: LibraryService
    @State private var review: ReviewModel

    init() {
        let library = LibraryService()
        _library = State(initialValue: library)
        _review = State(initialValue: ReviewModel(library: library))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(review)
                .frame(minWidth: 1000, minHeight: 600)
        }
        .commands {
            // ⌘Z у меню Edit: скасовує останнє рішення.
            CommandGroup(replacing: .undoRedo) {
                Button("Скасувати рішення") { review.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!review.canUndo || review.isAlbumMenuPresented)
            }
            CommandGroup(after: .undoRedo) {
                Divider()
                Button("Черга на видалення…") { review.openQueue() }
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(!library.hasAccess || review.isPreparing || review.isQueuePresented || review.isAlbumMenuPresented)
                Button("Перегляд") { review.tab = .review }
                    .keyboardShortcut("1", modifiers: .command)
                    .disabled(!library.hasAccess || review.isAlbumMenuPresented)
                Button("Схожі кадри") { review.openSimilar() }
                    .keyboardShortcut("2", modifiers: .command)
                    .disabled(!library.hasAccess || review.isPreparing || review.isAlbumMenuPresented)
                Button("Знайти схожі кадри") { review.openSimilar() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    .disabled(!library.hasAccess || review.isPreparing || review.isAlbumMenuPresented)
                Button("Порівняти з папкою…") { review.openFolderCompare() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(!library.hasAccess || review.isPreparing || review.isAlbumMenuPresented)
                Button("Статистика…") { review.isStatsPresented = true }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(!library.hasAccess || review.isAlbumMenuPresented)
            }
            CommandGroup(replacing: .help) {
                Button("Клавіші PhotoSwipe") { review.isHelpPresented = true }
                    .keyboardShortcut("/", modifiers: .command)
                    .disabled(review.isAlbumMenuPresented)
            }
        }
    }
}
