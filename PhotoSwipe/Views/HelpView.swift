import SwiftUI

/// Усі клавіші й жести (?, ⌘/).
enum KeyHelp {
    struct Item: Identifiable {
        let keys: String
        let action: String
        var id: String { keys + action }
    }

    struct Section: Identifiable {
        let title: String
        let items: [Item]
        var id: String { title }
    }

    static let sections: [Section] = [
        Section(title: "Перегляд", items: [
            Item(keys: "→ або свайп вліво", action: "залишити й далі"),
            Item(keys: "← або свайп вправо", action: "назад, без змін"),
            Item(keys: "утримувати ← →", action: "гортати без рішень"),
            Item(keys: "I", action: "інформація про фото"),
            Item(keys: "клік у стрічці", action: "перейти до кадру"),
        ]),
        Section(title: "Рішення", items: [
            Item(keys: "↓ або свайп вниз", action: "у чергу / зняти з черги"),
            Item(keys: "⇧↑", action: "в обране й далі"),
            Item(keys: "⇧↓", action: "відкласти й далі"),
            Item(keys: "⌘Z", action: "скасувати останню дію"),
        ]),
        Section(title: "Альбоми", items: [
            Item(keys: "↑ або свайп вгору", action: "меню альбомів"),
            Item(keys: "↩", action: "в останній альбом"),
            Item(keys: "↑↓ і ↩ у меню", action: "додати / прибрати"),
            Item(keys: "1–9 у меню", action: "перші девʼять альбомів"),
            Item(keys: "Esc", action: "закрити меню"),
        ]),
        Section(title: "Зум", items: [
            Item(keys: "подвійний клік або Z", action: "вписати ↔ 1:1"),
            Item(keys: "щипок", action: "збільшити або зменшити"),
            Item(keys: "два пальці / перетягування", action: "рухати збільшене фото"),
            Item(keys: "0 або Esc", action: "скинути зум"),
        ]),
        Section(title: "Відео й Live Photo", items: [
            Item(keys: "пробіл", action: "відтворити / зупинити"),
            Item(keys: "⇧← ⇧→", action: "перемотати на 5 с"),
            Item(keys: "[ ]", action: "повільніше / швидше"),
            Item(keys: "клік по кадру", action: "відтворити з цього моменту"),
        ]),
        Section(title: "Серії", items: [
            Item(keys: "B", action: "відкрити серію схожих кадрів"),
            Item(keys: "A", action: "автовибір найкращого кадру"),
            Item(keys: "C", action: "порівняти кадри серії попарно"),
            Item(keys: "← → ↑ у порівнянні", action: "лівий / правий / обидва"),
        ]),
        Section(title: "Схожі кадри", items: [
            Item(keys: "D, ⌘2 або ⌘⇧D", action: "вкладка «Схожі кадри»"),
            Item(keys: "↩ або →", action: "записати групу (решта в чергу) і далі"),
            Item(keys: "↑ ↓ або ←", action: "гортати групи без запису"),
            Item(keys: "клік", action: "залишити / прибрати кадр"),
            Item(keys: "A / ⇧A", action: "автовибір у групі / у всіх"),
            Item(keys: "C", action: "порівняти групу попарно"),
            Item(keys: "S", action: "пропустити групу"),
            Item(keys: "⌫", action: "повернути останній записаний крок"),
            Item(keys: "H", action: "останні 3 кроки: переглянути й повернути будь-який"),
            Item(keys: "⌘Z", action: "повернути записані групи"),
            Item(keys: "Esc або ⌘1", action: "назад до перегляду"),
        ]),
        Section(title: "Порівняння з папкою", items: [
            Item(keys: "⌘⇧F", action: "знайти копії між Photos і папкою"),
            Item(keys: "↑ ↓", action: "попередня / наступна група"),
            Item(keys: "клік", action: "залишити / прибрати копію"),
            Item(keys: "A / ⇧A", action: "автовибір у групі / у всіх"),
            Item(keys: "C", action: "порівняти копії попарно"),
            Item(keys: "⌘Z", action: "скасувати, зокрема повернути файли з Кошика"),
        ]),
        Section(title: "Вікна", items: [
            Item(keys: "⌘⌫", action: "черга на видалення"),
            Item(keys: "⌘⇧S", action: "статистика"),
            Item(keys: "? або ⌘/", action: "ця підказка"),
        ]),
    ]
}

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Клавіші й жести")
                .font(.title2.bold())
                .padding(16)
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .top), GridItem(.flexible(), alignment: .top)],
                          alignment: .leading, spacing: 20) {
                    ForEach(KeyHelp.sections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.title).font(.headline)
                            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                                ForEach(section.items) { item in
                                    GridRow {
                                        Text(item.keys)
                                            .font(.callout.monospaced())
                                            .foregroundStyle(.primary)
                                        Text(item.action)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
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
        .frame(width: 760, height: 600)
    }
}
