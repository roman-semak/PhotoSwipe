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
            Item(keys: "← →", action: "гортати, як у галереї"),
            Item(keys: "свайп ← →", action: "те саме двома пальцями на трекпаді"),
            Item(keys: "I", action: "інформація про фото"),
            Item(keys: "клік у стрічці", action: "перейти до кадру"),
        ]),
        Section(title: "Рішення", items: [
            Item(keys: "↑ або свайп вгору", action: "залишити"),
            Item(keys: "↓ або свайп вниз", action: "у чергу на видалення"),
            Item(keys: "⇧↑", action: "в обране"),
            Item(keys: "⇧↓", action: "відкласти"),
            Item(keys: "⌘Z", action: "скасувати останню дію"),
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
            Item(keys: "D або ⌘⇧D", action: "знайти схожі по всьому фільтру"),
            Item(keys: "↑ ↓", action: "попередня / наступна група"),
            Item(keys: "клік", action: "залишити / прибрати кадр"),
            Item(keys: "A / ⇧A", action: "автовибір у групі / у всіх"),
            Item(keys: "C", action: "порівняти групу попарно"),
            Item(keys: "↩", action: "застосувати до всіх груп"),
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
