import SwiftUI

/// Меню альбомів (↑): додати поточне фото в альбом чи прибрати з нього. Вибір меню не закриває.
/// Поле пошуку тримає фокус; ↑ ↓ рухають виділення, ↩ вибирає, 1–9 (поки пошук порожній) — одразу.
struct AlbumMenuView: View {
    @Environment(ReviewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlighted = 0
    /// Назва нового альбому; nil — поле назви сховане.
    @State private var newTitle: String?
    @FocusState private var focus: Field?

    private enum Field { case search, title }

    /// Рядки, якими ходить виділення: альбоми, а під списком — дії.
    private enum Row: Equatable {
        case album(AlbumMenu.Album)
        case newAlbum, favorite, skip
    }

    var body: some View {
        if let target = model.albumMenu {
            content(target)
        }
    }

    private func content(_ target: AlbumMenu.Target) -> some View {
        let albums = AlbumMenu.matching(target.albums, query: query)
        let rows = albums.map(Row.album) + [.newAlbum, .favorite, .skip]

        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Альбоми")
                    .font(.title2.bold())
                TextField("Пошук альбому", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .search)
                    .onKeyPress(.upArrow) { move(-1, count: rows.count) }
                    .onKeyPress(.downArrow) { move(1, count: rows.count) }
                    .onKeyPress(.return) {
                        if rows.indices.contains(highlighted) { activate(rows[highlighted]) }
                        return .handled
                    }
            }
            .padding(16)
            Divider()
            list(albums, target: target)
            Divider()
            actions(albums.count, target: target)
            Divider()
            HStack {
                if let error = target.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                } else {
                    Text("↑↓ — вибір · ↩ — додати чи прибрати · 1–9 — швидко · Esc — закрити")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Готово") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
        .frame(width: 440, height: 560)
        .onAppear { focus = .search }
        // Цифра в порожньому пошуку вибирає альбом. Назву, що починається з цифри, шукати з пробілу.
        .onChange(of: query) { old, new in
            highlighted = 0
            guard old.isEmpty, new.count == 1, let digit = new.first?.wholeNumberValue, digit >= 1 else { return }
            query = ""
            if digit <= min(target.albums.count, AlbumMenu.recentLimit) {
                model.toggleAlbum(target.albums[digit - 1])
            }
        }
    }

    private func list(_ albums: [AlbumMenu.Album], target: AlbumMenu.Target) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if albums.isEmpty {
                        Text(target.albums.isEmpty ? "Власних альбомів ще немає" : "Нічого не знайдено")
                            .foregroundStyle(.secondary)
                            .padding(24)
                    }
                    ForEach(Array(albums.enumerated()), id: \.element.id) { position, album in
                        let isMember = target.memberOf.contains(album.id)
                        row(.album(album), at: position,
                            title: album.title,
                            icon: isMember ? "checkmark.circle.fill" : "circle",
                            key: query.isEmpty && position < AlbumMenu.recentLimit ? "\(position + 1)" : nil)
                            .id(album.id)
                    }
                }
                .padding(8)
            }
            .onChange(of: highlighted) {
                if albums.indices.contains(highlighted) { proxy.scrollTo(albums[highlighted].id) }
            }
        }
    }

    private func actions(_ albumCount: Int, target: AlbumMenu.Target) -> some View {
        VStack(spacing: 2) {
            if newTitle != nil {
                TextField("Назва нового альбому — ↩ створити", text: Binding(get: { newTitle ?? "" }, set: { newTitle = $0 }))
                    .textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .title)
                    .onKeyPress(.return) {
                        createAlbum()
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        closeTitleField()
                        return .handled
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
            } else {
                row(.newAlbum, at: albumCount, title: "Новий альбом…", icon: "plus")
            }
            row(.favorite, at: albumCount + 1, title: "Обране",
                icon: target.isFavorite ? "heart.fill" : "heart")
            row(.skip, at: albumCount + 2, title: "Відкласти",
                icon: model.currentDecision?.kind == .skip ? "checkmark.circle.fill" : "clock.arrow.circlepath")
        }
        .padding(8)
    }

    private func row(_ row: Row, at position: Int, title: String, icon: String, key: String? = nil) -> some View {
        Button {
            highlighted = position
            activate(row)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .frame(width: 20)
                Text(title)
                    .lineLimit(1)
                Spacer()
                if let key {
                    Text(key)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(position == highlighted ? Color.accentColor.opacity(0.25) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func move(_ step: Int, count: Int) -> KeyPress.Result {
        highlighted = (highlighted + step + count) % count
        return .handled
    }

    private func activate(_ row: Row) {
        switch row {
        case let .album(album): model.toggleAlbum(album)
        case .newAlbum:
            // Те, що шукали й не знайшли, — готова назва.
            newTitle = query.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { focus = .title }
        case .favorite: model.toggleFavoriteInMenu()
        case .skip: model.toggleSkipInMenu()
        }
    }

    private func createAlbum() {
        model.createAlbumAndAdd(newTitle ?? "")
        query = ""
        closeTitleField()
    }

    private func closeTitleField() {
        newTitle = nil
        focus = .search
    }
}
