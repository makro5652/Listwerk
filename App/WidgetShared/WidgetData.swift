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
}
