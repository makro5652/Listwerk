import Foundation
import ListwerkCore
#if os(macOS)
import WidgetKit
#endif

/// Schreibt „Mein Tag“ für das Widget und lädt es nur bei echter Änderung neu.
@MainActor
enum WidgetBridge {
    private static var last: WidgetData?

    static func publish(today: [TaskRecord], lists: [TaskList]) {
        #if os(macOS)
        let names = Dictionary(lists.map { ($0.href, $0.name) }, uniquingKeysWith: { a, _ in a })
        let data = WidgetData(
            heading: L("Mein Tag"), emptyText: L("Heute nichts fällig."),
            items: today.prefix(20).map {
                .init(id: $0.id, title: $0.item.title, list: names[$0.listHref] ?? "", due: $0.item.due?.date(),
                      allDay: $0.item.due?.isAllDay ?? true, important: (1...4).contains($0.item.priority))
            })
        guard data != last, let url = WidgetData.fileURL else { return }
        last = data
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? JSONEncoder().encode(data).write(to: url, options: .atomic)) != nil else { return }
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
