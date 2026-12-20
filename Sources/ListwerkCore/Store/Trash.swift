import Foundation

/// „Zuletzt gelöscht“: lokal aufbewahrte Kopien gelöschter Einträge (30 Tage), unabhängig vom Abgleich.
public struct TrashEntry: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let listHref: String
    public let listName: String
    public let item: TodoItem
    public let deletedAt: Date
    /// Mitgelöschte Unteraufgaben (werden zusammen wiederhergestellt).
    public let childCount: Int
}

extension Store {
    public static let trashDays = 30

    /// Merkt Eintrag samt Unteraufgaben vor dem Löschen. Bereits gelöschte Zeilen werden nicht erneut gemerkt.
    func moveToTrash(uid: String, inList listHref: String, now: Date = Date()) throws {
        let name = try list(listHref)?.name ?? ""
        for u in [uid] + (try descendantUIDs(of: uid, inList: listHref)) {
            guard let rec = try record(uid: u, inList: listHref), !rec.isDeleted else { continue }
            try db.execute("DELETE FROM trash WHERE list_href=? AND uid=?", [.text(listHref), .text(u)])
            try db.execute("INSERT INTO trash(list_href, list_name, uid, root_uid, ics, deleted_at) VALUES (?, ?, ?, ?, ?, ?)",
                           [.text(listHref), .text(name), .text(u), .text(uid), .text(rec.ics), .double(now.timeIntervalSince1970)])
        }
    }

    /// Gelöschte Einträge der obersten Ebene, neueste zuerst.
    public func trash() throws -> [TrashEntry] {
        try db.query("""
            SELECT t.id, t.list_href, t.list_name, t.ics, t.deleted_at,
                   (SELECT COUNT(*) FROM trash c WHERE c.root_uid = t.uid AND c.list_href = t.list_href AND c.uid != t.uid)
            FROM trash t WHERE t.uid = t.root_uid ORDER BY t.deleted_at DESC, t.id DESC
            """) { r in
            guard let item = ICalDocument(parsing: r.text(3))?.makeItem() else { return nil as TrashEntry? }
            return TrashEntry(id: Int64(r.int(0)), listHref: r.text(1), listName: r.text(2), item: item,
                              deletedAt: Date(timeIntervalSince1970: r.double(4)), childCount: r.int(5))
        }.compactMap { $0 }
    }

    /// Holt einen Eintrag samt Unteraufgaben zurück, in die ursprüngliche Liste oder – wenn es sie nicht mehr gibt –
    /// nach `fallbackList`. Noch nicht abgeglichene Löschungen werden aufgehoben (kein Duplikat auf dem Server),
    /// schon abgeglichene als neue Einträge mit derselben UID hochgeladen. Liefert die Zielliste.
    @discardableResult
    public func restoreFromTrash(_ entry: TrashEntry, fallbackList: String?) throws -> String? {
        try db.transaction {
            let rows = try db.query("SELECT id, uid, ics FROM trash WHERE list_href=? AND root_uid=?",
                                    [.text(entry.listHref), .text(entry.item.uid)]) { (Int64($0.int(0)), $0.text(1), $0.text(2)) }
            let target: String
            if let l = try list(entry.listHref), l.canWrite { target = l.href }
            else if let f = fallbackList { target = f }
            else { return nil }
            for (id, uid, ics) in rows {
                guard let doc = ICalDocument(parsing: ics) else { continue }
                _ = try write(ics: ics, item: doc.makeItem(), existing: try record(uid: uid, inList: target), inList: target)
                try db.execute("DELETE FROM trash WHERE id=?", [.int(id)])
            }
            return target
        }
    }

    /// Endgültig löschen (nur aus dem Papierkorb; der Eintrag ist ohnehin schon gelöscht).
    public func removeFromTrash(_ entry: TrashEntry) throws {
        try db.execute("DELETE FROM trash WHERE list_href=? AND root_uid=?", [.text(entry.listHref), .text(entry.item.uid)])
    }

    public func emptyTrash() throws { try db.execute("DELETE FROM trash") }

    /// Entfernt Einträge, die länger als `trashDays` im Papierkorb liegen.
    public func purgeTrash(now: Date = Date()) throws {
        let cutoff = now.addingTimeInterval(-Double(Self.trashDays) * 86_400).timeIntervalSince1970
        try db.execute("DELETE FROM trash WHERE deleted_at < ?", [.double(cutoff)])
    }

    public func trashCount() throws -> Int {
        try db.queryOne("SELECT COUNT(*) FROM trash WHERE uid = root_uid") { $0.int(0) } ?? 0
    }
}
