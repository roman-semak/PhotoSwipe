import Photos
import SwiftUI

/// Екран черги: сітка мініатюр, кількість і розмір, повернення з черги, пакетне видалення.
struct QueueView: View {
    @Environment(ReviewModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var totalBytes: Int64 { model.queueItems.reduce(0) { $0 + $1.bytes } }

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            header(dryRun: $model.dryRun, album: $model.queueAlbumEnabled)
            if model.queueAlbumEnabled { albumStatus }
            Divider()
            if model.queueItems.isEmpty {
                ContentUnavailableView("Черга порожня", systemImage: "trash.slash",
                                       description: Text("Натисніть ← на фото, щоб додати його сюди."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                        ForEach(model.queueItems) { item in
                            ThumbnailCell(item: item)
                                .onTapGesture { model.removeFromQueue(item.id) }
                                .help("Клік — повернути з черги (залишити)")
                        }
                    }
                    .padding(12)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, minHeight: 540)
        .alert(alertTitle, isPresented: Binding(
            get: { model.deleteOutcome != nil },
            set: { if !$0 { model.deleteOutcome = nil } }
        )) {
            Button("OK") { model.deleteOutcome = nil }
        } message: {
            Text(alertMessage)
        }
    }

    private func header(dryRun: Binding<Bool>, album: Binding<Bool>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text("Черга на видалення")
                .font(.title2.bold())
            Text("\(model.queueItems.count.formatted()) елементів · \(totalBytes.formatted(.byteCount(style: .file)))")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Toggle("Альбом у Photos", isOn: album)
                .toggleStyle(.switch)
                .help("Тримати в Photos альбом «\(AlbumSync.albumTitle)» з тими самими кадрами, що й у черзі")
            Toggle("Сухий прогін", isOn: dryRun)
                .toggleStyle(.switch)
                .help("Увімкнено — кнопка лише показує, що було б видалено")
        }
        .padding(16)
    }

    private var albumStatus: some View {
        HStack(spacing: 8) {
            switch model.albumState {
            case .off, .syncing:
                ProgressView().controlSize(.small)
                Text("Альбом «\(AlbumSync.albumTitle)»: синхронізую…")
            case let .synced(count):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Альбом «\(AlbumSync.albumTitle)»: \(count.formatted()) елементів · синхронізовано")
            case let .failed(message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Альбом не синхронізовано: \(message)").foregroundStyle(.orange)
            }
            Spacer()
            Button("Відкрити Photos") { model.openPhotos() }
                .controlSize(.small)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text(model.dryRun
                 ? "Сухий прогін: бібліотека не зміниться."
                 : "Елементи підуть у Recently Deleted (30 днів на відновлення) на Маку й на iPhone.")
                .font(.callout)
                .foregroundStyle(model.dryRun ? Color.secondary : Color.red)
            Spacer()
            if model.isDeleting { ProgressView().controlSize(.small) }
            Button("Закрити") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(deleteTitle, role: model.dryRun ? nil : .destructive) {
                Task { await model.deleteQueue() }
            }
            .buttonStyle(.borderedProminent)
            .tint(model.dryRun ? .accentColor : .red)
            .disabled(model.queueItems.isEmpty || model.isDeleting)
        }
        .padding(16)
    }

    private var deleteTitle: String {
        let n = model.queueItems.count.formatted()
        return model.dryRun ? "Сухий прогін (\(n))" : "Видалити \(n) елементів"
    }

    private var alertTitle: String {
        switch model.deleteOutcome {
        case .dryRun: "Сухий прогін"
        case .deleted: "Видалено"
        case .cancelled: "Видалення скасовано"
        case .failed: "Не вдалося видалити"
        case nil: ""
        }
    }

    private var alertMessage: String {
        switch model.deleteOutcome {
        case let .dryRun(count, bytes, missing):
            "Було б видалено \(count.formatted()) елементів (\(bytes.formatted(.byteCount(style: .file)))). Нічого не змінено."
                + missingNote(missing)
                + "\n\nВимкніть «Сухий прогін», щоб видалити насправді."
        case let .deleted(count, bytes, missing):
            "\(count.formatted()) елементів (\(bytes.formatted(.byteCount(style: .file)))) перенесено в Recently Deleted. Черга очищена."
                + missingNote(missing)
        case .cancelled:
            "Ви відмовились у системному діалозі. Черга залишилась без змін."
        case let .failed(text):
            "\(text)\n\nЧерга залишилась без змін."
        case nil:
            ""
        }
    }

    private func missingNote(_ missing: Int) -> String {
        missing == 0 ? "" : "\n\(missing.formatted()) елементів уже немає в бібліотеці (видалені деінде)."
    }
}

private struct ThumbnailCell: View {
    @Environment(ReviewModel.self) private var model
    let item: ReviewModel.QueueItem
    @State private var image: NSImage?
    @State private var requestID: PHImageRequestID?
    @State private var isHovered = false

    var body: some View {
        Color.black.opacity(0.2)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if item.asset.mediaType == .video { Image(systemName: "video.fill") }
                    Text(item.bytes.formatted(.byteCount(style: .file)))
                }
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(6)
            }
            .overlay {
                if isHovered {
                    Label("Залишити", systemImage: "arrow.uturn.backward")
                        .font(.callout.weight(.semibold))
                        .padding(8)
                        .background(.regularMaterial, in: Capsule())
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onAppear {
                requestID = model.requestThumbnail(for: item.asset, side: 300) { image = $0 }
            }
            .onDisappear {
                if let requestID { model.cancelThumbnail(requestID) }
                requestID = nil
            }
    }
}
