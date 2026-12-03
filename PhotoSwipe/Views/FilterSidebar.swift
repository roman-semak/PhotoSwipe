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
            Section("Тип") {
                Picker("Тип", selection: $model.filter.kind) {
                    ForEach(FilterState.MediaKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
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

            Section {
                Toggle("Приховати переглянуті", isOn: $model.hideReviewed)
            }
        }
        .formStyle(.grouped)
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
