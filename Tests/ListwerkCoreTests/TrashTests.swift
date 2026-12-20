import XCTest
@testable import ListwerkCore

final class TrashTests: XCTestCase {
    private let list = "/remote.php/dav/calendars/nutzer/schule/"

    private func makeStore() throws -> Store {
        let store = try Store.inMemory()
        try store.applyRemoteLists([RemoteList(href: list, name: "Schule")])
        return store
    }

    func testDeletedEntryWithSubtasksLandsInTrash() throws {
        let store = try makeStore()
        try store.save(todo("Eltern"), inList: list, now: testNow)
        try store.save(todo("Kind") { $0.parentUID = "eltern" }, inList: list, now: testNow)
        try store.delete(uid: "eltern", inList: list)
        let t = try store.trash()
        XCTAssertEqual(t.map(\.item.title), ["Eltern"], "nur die oberste Ebene wird angezeigt")
        XCTAssertEqual(t.first?.childCount, 1)
        XCTAssertEqual(t.first?.listName, "Schule")
        XCTAssertEqual(try store.trashCount(), 1)
    }

    /// Kern des Papierkorbs: auch nach dem Abgleich (Zeile ist dann ganz weg) wiederherstellbar.
    func testRestoreAfterSyncedDeletionRecreatesEntry() throws {
        let store = try makeStore()
        let rec = try store.save(todo("Eins") { $0.notes = "wichtig" }, inList: list, now: testNow)
        try store.markSynced(uid: "eins", listHref: list, href: list + "eins.ics", etag: "\"1\"", ics: rec.ics)
        try store.save(todo("Kind") { $0.parentUID = "eins" }, inList: list, now: testNow)
        try store.delete(uid: "eins", inList: list)
        // Abgleich hat die Löschung übertragen: Zeilen verschwinden lokal.
        try store.db.execute("DELETE FROM task WHERE list_href=?", [.text(list)])
        XCTAssertNil(try store.record(uid: "eins", inList: list))
        let entry = try XCTUnwrap(store.trash().first)
        XCTAssertEqual(try store.restoreFromTrash(entry, fallbackList: nil), list)
        let back = try XCTUnwrap(store.record(uid: "eins", inList: list))
        XCTAssertEqual(back.item.notes, "wichtig")
        XCTAssertNil(back.href, "neu hochzuladen")
        XCTAssertTrue(back.isDirty)
        XCTAssertNotNil(try store.record(uid: "kind", inList: list), "Unteraufgabe kommt mit")
        XCTAssertTrue(try store.trash().isEmpty)
    }

    func testRestoreBeforeSyncKeepsServerPath() throws {
        let store = try makeStore()
        let rec = try store.save(todo("Eins"), inList: list, now: testNow)
        try store.markSynced(uid: "eins", listHref: list, href: list + "eins.ics", etag: "\"1\"", ics: rec.ics)
        try store.delete(uid: "eins", inList: list)
        try store.restoreFromTrash(try XCTUnwrap(store.trash().first), fallbackList: nil)
        let back = try XCTUnwrap(store.record(uid: "eins", inList: list))
        XCTAssertFalse(back.isDeleted)
        XCTAssertEqual(back.href, list + "eins.ics", "kein Duplikat auf dem Server")
    }

    func testRestoreIntoFallbackWhenListIsGone() throws {
        let store = try makeStore()
        let other = "/remote.php/dav/calendars/nutzer/privat/"
        try store.applyRemoteLists([RemoteList(href: list, name: "Schule"), RemoteList(href: other, name: "Privat")])
        try store.save(todo("Eins"), inList: list, now: testNow)
        try store.deleteList(list)
        try store.removeListLocally(list)
        let entry = try XCTUnwrap(store.trash().first, "Einträge gelöschter Listen landen im Papierkorb")
        XCTAssertEqual(try store.restoreFromTrash(entry, fallbackList: other), other)
        XCTAssertNotNil(try store.record(uid: "eins", inList: other))
    }

    func testUndoOfDeleteClearsTrashAndPurgeAfter30Days() throws {
        let store = try makeStore()
        try store.save(todo("A"), inList: list, now: testNow)
        try store.save(todo("B"), inList: list, now: testNow)
        let snap = try store.snapshot(uids: ["a"], inList: list)
        try store.delete(uid: "a", inList: list)
        try store.restore(snap)
        XCTAssertTrue(try store.trash().isEmpty, "Rückgängig: nicht zusätzlich im Papierkorb")
        try store.delete(uid: "b", inList: list)
        try store.purgeTrash(now: Date().addingTimeInterval(29 * 86_400))
        XCTAssertEqual(try store.trash().count, 1)
        try store.purgeTrash(now: Date().addingTimeInterval(31 * 86_400))
        XCTAssertTrue(try store.trash().isEmpty)
    }

    func testMigrationAddsTrashToVersion1Database() throws {
        let path = NSTemporaryDirectory() + "trash-migration-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let s = try Store(path: path)
            try s.db.execute("DROP TABLE trash")
            s.db.userVersion = 1
        }
        let s = try Store(path: path)
        XCTAssertEqual(s.db.userVersion, 2)
        XCTAssertTrue(try s.trash().isEmpty)
    }
}
