import CoreSpotlight
import UniformTypeIdentifiers
import ListwerkCore

/// Offene Einträge in der Spotlight-Suche. Nur Geänderte werden neu gemeldet.
@MainActor
enum SpotlightIndex {
    static let activityType = CSSearchableItemActionType
    nonisolated static func id(from activity: NSUserActivity) -> String? {
        activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
    }

    private static var indexed: [String: Int] = [:]   // Eintrag-ID → Inhalts-Hash

    static func update(_ all: [TaskRecord], lists: [TaskList]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let names = Dictionary(lists.map { ($0.href, $0.name) }, uniquingKeysWith: { a, _ in a })
        var next: [String: Int] = [:]
        var changed: [CSSearchableItem] = []
        for r in all where !r.item.isCompleted {
            let list = names[r.listHref] ?? ""
            var h = Hasher()
            h.combine(r.item.title); h.combine(r.item.notes); h.combine(list); h.combine(r.item.due?.sortKey)
            let hash = h.finalize()
            next[r.id] = hash
            guard indexed[r.id] != hash else { continue }
            let attrs = CSSearchableItemAttributeSet(contentType: .content)
            attrs.title = r.item.title
            attrs.contentDescription = [list, r.item.notes].filter { !$0.isEmpty }.joined(separator: " · ")
            attrs.dueDate = r.item.due?.date()
            changed.append(CSSearchableItem(uniqueIdentifier: r.id, domainIdentifier: r.listHref, attributeSet: attrs))
        }
        let removed = indexed.keys.filter { next[$0] == nil }
        indexed = next
        if !changed.isEmpty { CSSearchableIndex.default().indexSearchableItems(changed) }
        if !removed.isEmpty { CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: Array(removed)) }
    }

    static func clear() {
        indexed = [:]
        CSSearchableIndex.default().deleteAllSearchableItems()
    }
}
