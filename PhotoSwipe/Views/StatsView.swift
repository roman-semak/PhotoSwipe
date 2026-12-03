import Charts
import SwiftUI

/// Статистика: темп сеансу, прогрес бібліотеки, звільнене місце, прогрес за роками.
struct StatsView: View {
    @Environment(ReviewModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var years: [ReviewModel.YearStat]?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Статистика")
                .font(.title2.bold())
                .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    session
                    library
                    yearsChart
                }
                .padding(16)
            }
            Divider()
            HStack {
                Spacer()
                Button("Готово") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 720, height: 640)
        .task { years = await model.yearStats() }
    }

    private var session: some View {
        let stats = model.stats
        let remaining = max(0, model.count - model.reviewedCount)
        return GroupBox("Цей сеанс") {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                row("Рішень", stats.count.formatted())
                row("Активний час", SessionStats.formatETA(stats.activeTime).replacingOccurrences(of: "≈", with: ""))
                row("Темп", stats.ratePerHour.map { "\(Int($0).formatted()) на годину" } ?? "ще замало рішень")
                row("Лишилось у фільтрі", remaining.formatted())
                row("До кінця фільтра", stats.eta(remaining: remaining).map(SessionStats.formatETA) ?? "—")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var library: some View {
        let counts = model.decisionCounts()
        return GroupBox("Уся бібліотека") {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                row("Переглянуто", "\(counts.reviewed.formatted()) із \(model.libraryTotal.formatted())")
                ForEach(Decision.Kind.allCases, id: \.self) { kind in
                    GridRow {
                        Label(kind.title, systemImage: kind.icon)
                            .foregroundStyle(kind.color)
                        Text((counts.byKind[kind] ?? 0).formatted())
                    }
                }
                row("У черзі", "\(model.queueCount.formatted()) (\(model.queueBytes.formatted(.byteCount(style: .file))))")
                row("Вже видалено", "\(model.deletedCount.formatted()) (\(model.deletedBytes.formatted(.byteCount(style: .file))))")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    private var yearsChart: some View {
        GroupBox("За роками") {
            if let years {
                Chart {
                    ForEach(years) { year in
                        BarMark(x: .value("Рік", String(year.year)), y: .value("Кількість", year.reviewed))
                            .foregroundStyle(by: .value("Стан", "Переглянуто"))
                        BarMark(x: .value("Рік", String(year.year)), y: .value("Кількість", year.total - year.reviewed))
                            .foregroundStyle(by: .value("Стан", "Не переглянуто"))
                    }
                }
                .chartForegroundStyleScale(["Переглянуто": Color.green, "Не переглянуто": Color.gray.opacity(0.35)])
                .frame(height: 220)
                .padding(6)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 220)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }
}
