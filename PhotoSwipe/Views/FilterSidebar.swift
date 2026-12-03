import SwiftUI

/// Бічна панель: тип, період, порядок, приховування переглянутих.
struct FilterSidebar: View {
    @Environment(ReviewModel.self) private var model

    private enum PeriodMode: Hashable {
        case any, year, range
    }

    var body: some View {
        @Bindable var model = model

        Form {
            Section("Що показувати") {
                Picker("Тип", selection: $model.filter.kind) {
                    ForEach(FilterState.MediaKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Альбом", selection: $model.filter.albumId) {
                    Text("Уся бібліотека").tag(String?.none)
                    if !model.library.albums.isEmpty { Divider() }
                    ForEach(model.library.albums) { album in
                        Text(album.title).tag(String?.some(album.id))
                    }
                }
                if model.filter.kind == .hidden {
                    Text("Якщо список порожній, увімкніть у Photos → Settings показ альбому «Приховані».")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if model.filter.albumId != nil, [.selfies, .bursts, .hidden].contains(model.filter.kind) {
                    Text("В альбомі цей тип не відбирається: показано всі фото альбому.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Період") {
                Picker("Період", selection: periodMode) {
                    Text("Увесь час").tag(PeriodMode.any)
                    Text("Рік").tag(PeriodMode.year)
                    Text("Діапазон дат").tag(PeriodMode.range)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                switch model.filter.period {
                case .any:
                    EmptyView()
                case .year:
                    Picker("Рік", selection: year) {
                        ForEach(model.availableYears, id: \.self) { Text(String($0)).tag($0) }
                    }
                case .range:
                    DatePicker("Від", selection: rangeStart, displayedComponents: .date)
                    DatePicker("До", selection: rangeEnd, displayedComponents: .date)
                }
            }

            Section("Порядок") {
                Picker("Порядок", selection: $model.filter.order) {
                    ForEach(FilterState.Order.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                if model.filter.order == .largestFirst {
                    Text("Розміри рахуються один раз і кешуються; точність приблизна.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Розмір і тривалість") {
                Picker("Розмір від", selection: $model.filter.minBytes) {
                    Text("Будь-який").tag(Int64?.none)
                    ForEach(FilterState.minBytesPresets, id: \.self) { bytes in
                        Text(bytes.formatted(.byteCount(style: .file))).tag(Int64?.some(bytes))
                    }
                }
                Picker("Тривалість від", selection: $model.filter.minDuration) {
                    Text("Будь-яка").tag(Double?.none)
                    ForEach(FilterState.minDurationPresets, id: \.self) { seconds in
                        Text(FilterState.formatDuration(seconds)).tag(Double?.some(seconds))
                    }
                }
                if model.filter.minDuration != nil, model.filter.kind != .videos {
                    Text("Тривалість є лише у відео, тож фото не показуються.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Рішення") {
                Picker("Показати", selection: $model.filter.decision) {
                    ForEach(FilterState.DecisionFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Приховати переглянуті", isOn: $model.hideReviewed)
                    .disabled(model.filter.decision != .all)
                if model.filter.decision != .all {
                    Text("Показано лише елементи з цим рішенням. Його можна змінити клавішами, як завжди.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Якість") {
                Picker("Якість", selection: $model.filter.quality) {
                    ForEach(FilterState.QualityFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if model.filter.needsQuality {
                    Text("Розмиті, темні, пересвічені кадри, документи. Перший аналіз бібліотеки триває кілька хвилин, далі з кешу. Оцінка приблизна.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Масова дія") {
                Button {
                    model.prepareBulkQueue()
                } label: {
                    Label("Усе з фільтра в чергу…", systemImage: "trash.square")
                }
                .disabled(model.isPreparing || model.isBulkWorking || model.count == 0)
                if model.isBulkWorking {
                    ProgressView("Рахую розміри…").controlSize(.small)
                }
                Text("Додає непереглянуті й відкладені з поточного фільтра. Рішення «залишити» й «обране» не змінюються; ⌘Z скасовує все разом.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Додати \(model.bulkCandidateCount.formatted()) елементів у чергу на видалення?",
            isPresented: $model.isBulkConfirmPresented,
            titleVisibility: .visible
        ) {
            Button("Додати в чергу (\(model.bulkCandidateCount.formatted()))", role: .destructive) {
                Task { await model.queueAllInFilter() }
            }
            .disabled(model.bulkCandidateCount == 0)
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text("Фільтр: \(model.filter.summary).\nНічого не видаляється одразу: після додавання відкриється черга, де можна переглянути сітку й повернути зайве кліком.")
        }
    }

    // MARK: - Привʼязки періоду

    private var periodMode: Binding<PeriodMode> {
        Binding {
            switch model.filter.period {
            case .any: .any
            case .year: .year
            case .range: .range
            }
        } set: { mode in
            switch mode {
            case .any:
                model.filter.period = .any
            case .year:
                let current = Calendar.current.component(.year, from: .now)
                model.filter.period = .year(model.availableYears.first ?? current)
            case .range:
                let end = Date.now
                let start = Calendar.current.date(byAdding: .month, value: -1, to: end) ?? end
                model.filter.period = .range(from: start, to: end)
            }
        }
    }

    private var year: Binding<Int> {
        Binding {
            if case let .year(y) = model.filter.period { return y }
            return model.availableYears.first ?? Calendar.current.component(.year, from: .now)
        } set: {
            model.filter.period = .year($0)
        }
    }

    private var rangeStart: Binding<Date> {
        Binding {
            if case let .range(from, _) = model.filter.period { return from }
            return .now
        } set: { newValue in
            if case let .range(_, to) = model.filter.period { model.filter.period = .range(from: newValue, to: to) }
        }
    }

    private var rangeEnd: Binding<Date> {
        Binding {
            if case let .range(_, to) = model.filter.period { return to }
            return .now
        } set: { newValue in
            if case let .range(from, _) = model.filter.period { model.filter.period = .range(from: from, to: newValue) }
        }
    }
}
