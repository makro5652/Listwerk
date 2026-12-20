import WidgetKit
import SwiftUI
import AppIntents

/// Abhaken direkt im Widget: Auftrag an die App (siehe WidgetData.queueDone).
struct CompleteFromWidgetIntent: AppIntent {
    static var title: LocalizedStringResource = "Erledigt"
    static var isDiscoverable = false
    @Parameter(title: "Eintrag") var id: String

    init() {}
    init(id: String) { self.id = id }

    func perform() async throws -> some IntentResult {
        WidgetData.queueDone(id)
        return .result()
    }
}

struct MyDayEntry: TimelineEntry {
    let date: Date
    let data: WidgetData?
}

struct MyDayProvider: TimelineProvider {
    func placeholder(in context: Context) -> MyDayEntry {
        MyDayEntry(date: .now, data: WidgetData(heading: "Mein Tag", emptyText: "", items: [
            .init(id: "1", title: "Elternbrief", list: "Schule", due: .now, allDay: true, important: true),
            .init(id: "2", title: "Klausur korrigieren", list: "Schule", due: nil, allDay: true, important: false),
        ]))
    }
    func getSnapshot(in context: Context, completion: @escaping (MyDayEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : MyDayEntry(date: .now, data: WidgetData.load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<MyDayEntry>) -> Void) {
        // Die App lädt bei jeder Änderung neu; zusätzlich um Mitternacht, damit „überfällig“ stimmt.
        let midnight = Calendar.current.startOfDay(for: .now.addingTimeInterval(86_400))
        completion(Timeline(entries: [MyDayEntry(date: .now, data: WidgetData.load())], policy: .after(midnight)))
    }
}

struct MyDayView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MyDayEntry

    private var maxRows: Int { family == .systemSmall ? 4 : family == .systemMedium ? 5 : 12 }

    var body: some View {
        let items = entry.data?.items ?? []
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "sun.max.fill").foregroundStyle(.orange)
                Text(entry.data?.heading ?? "Mein Tag").font(.headline)
                Spacer()
                Text("\(items.count)").font(.headline).foregroundStyle(.secondary)
            }
            if items.isEmpty {
                Spacer()
                Text(entry.data?.emptyText ?? "ToDo-Listwerk öffnen").font(.caption).foregroundStyle(.secondary)
                Spacer()
            } else {
                ForEach(items.prefix(maxRows)) { item in
                    HStack(spacing: 6) {
                        Button(intent: CompleteFromWidgetIntent(id: item.id)) {
                            Image(systemName: "circle").font(.caption).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        Link(destination: Self.url(item.id)) { row(item) }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(URL(string: "listwerk://myday"))
    }

    private func row(_ item: WidgetData.Item) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title).font(.caption).lineLimit(1)
                if family != .systemSmall, !item.list.isEmpty {
                    Text(item.list).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if item.important { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.pink) }
            if let due = item.due, Self.overdue(due, allDay: item.allDay) {
                Image(systemName: "exclamationmark.circle").font(.caption2).foregroundStyle(.red)
            }
        }
    }

    static func overdue(_ due: Date, allDay: Bool) -> Bool {
        allDay ? Calendar.current.startOfDay(for: due) < Calendar.current.startOfDay(for: .now) : due < .now
    }

    static func url(_ id: String) -> URL {
        var c = URLComponents(string: "listwerk://task")!
        c.queryItems = [URLQueryItem(name: "id", value: id)]
        return c.url!
    }
}

struct MyDayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MyDay", provider: MyDayProvider()) { MyDayView(entry: $0) }
            .configurationDisplayName("Mein Tag")
            .description("Heute fällige und überfällige Einträge aus ToDo-Listwerk.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct ListwerkWidgets: WidgetBundle {
    var body: some Widget { MyDayWidget() }
}
