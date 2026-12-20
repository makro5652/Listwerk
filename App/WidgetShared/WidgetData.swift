import Foundation

/// Was das Widget „Mein Tag“ zeigt. Die App schreibt es in den gemeinsamen App-Group-Ordner, das Widget liest es.
struct WidgetData: Codable, Equatable {
    struct Item: Codable, Equatable, Identifiable {
        var id: String
        var title: String
        var list: String
        var due: Date?
        var allDay: Bool
        var important: Bool
    }
    var heading: String
    var emptyText: String
    var items: [Item]

    /// macOS-App-Group mit Team-ID-Präfix: braucht kein Provisioning-Profil.
    static let group = "3Z79AYTRQ3.app.listwerk"
    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("myday.json")
    }

    static func load() -> WidgetData? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetData.self, from: data)
    }

    func save() {
        guard let url = Self.fileURL, let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: Abhaken im Widget
    // Das Widget läuft in der Sandbox und darf nicht in die Datenbank der App schreiben. Es legt die IDs hier ab und
    // stupst die App per Darwin-Mitteilung an; die App hakt ab, sobald sie läuft (sonst beim nächsten Start).

    static let doneNotification = "app.listwerk.widget.done"
    private static var queueURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("done-queue.json")
    }

    static func queueDone(_ id: String) {
        guard let url = queueURL else { return }
        var ids = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: url))) ?? []
        if !ids.contains(id) { ids.append(id) }
        try? JSONEncoder().encode(ids).write(to: url, options: .atomic)
        // Sofort aus der Anzeige nehmen, damit das Widget nicht auf die App warten muss.
        if var d = load() { d.items.removeAll { $0.id == id }; d.save() }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(doneNotification as CFString), nil, nil, true)
    }

    /// Liefert und leert die Warteschlange.
    static func takeQueuedDone() -> [String] {
        guard let url = queueURL, let data = try? Data(contentsOf: url),
              let ids = try? JSONDecoder().decode([String].self, from: data), !ids.isEmpty else { return [] }
        try? FileManager.default.removeItem(at: url)
        return ids
    }

    nonisolated(unsafe) private static var onQueue: (() -> Void)?

    /// App: bei jedem Abhaken im Widget `handler` auf dem Hauptthread aufrufen.
    static func observeQueue(_ handler: @escaping () -> Void) {
        onQueue = handler
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            DispatchQueue.main.async { WidgetData.onQueue?() }
        }, doneNotification as CFString, nil, .deliverImmediately)
    }
}
