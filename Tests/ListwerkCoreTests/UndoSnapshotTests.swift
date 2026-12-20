import XCTest
@testable import ListwerkCore

final class UndoSnapshotTests: XCTestCase {
    private let list = "/remote.php/dav/calendars/marv/schule/"

    private func makeStore() throws -> Store {
        let store = try Store.inMemory()
        try store.applyRemoteLists([RemoteList(href: list, name: "Schule")])
        return store
    }

    func testUndoEditRestoresPreviousText() throws {
        let store = try makeStore()
        try store.save(todo("Alt"), inList: list, now: testNow)
        let before = try store.snapshot(uids: ["alt"], inList: list)
        var item = try XCTUnwrap(store.record(uid: "alt", inList: list)).item
        item.title = "Neu"
        try store.save(item, inList: list, now: testNow)
        try store.restore(before)
        XCTAssertEqual(try store.record(uid: "alt", inList: list)?.item.title, "Alt")
    }

    func testUndoAddRemovesNeverUploadedEntry() throws {
        let store = try makeStore()
        let before = try store.snapshot(uids: ["neu"], inList: list)
        try store.save(todo("Neu"), inList: list, now: testNow)
        try store.restore(before)
        XCTAssertNil(try store.record(uid: "neu", inList: list), "nie hochgeladen: ganz weg")
    }

    func testUndoDeleteBringsBackEntryWithSubtasks() throws {
        let store = try makeStore()
        try store.save(todo("Eltern"), inList: list, now: testNow)
        try store.save(todo("Kind") { $0.parentUID = "eltern" }, inList: list, now: testNow)
        // hochgeladen: Löschen markiert nur, Wiederherstellen hebt die Markierung auf
        let rec = try XCTUnwrap(store.record(uid: "eltern", inList: list))
        try store.markSynced(uid: "eltern", listHref: list, href: list + "eltern.ics", etag: "\"1\"", ics: rec.ics)
        let before = try store.snapshot(uids: ["eltern"], inList: list)
        XCTAssertEqual(Set(before.uids), ["eltern", "kind"])
        try store.delete(uid: "eltern", inList: list)
        XCTAssertTrue(try store.tasks(inList: list).isEmpty)
        try store.restore(before)
        let titles = Set(try store.tasks(inList: list).map(\.item.title))
        XCTAssertEqual(titles, ["Eltern", "Kind"])
        XCTAssertEqual(try store.record(uid: "eltern", inList: list)?.href, list + "eltern.ics", "Server-Pfad bleibt, damit kein Duplikat entsteht")
        XCTAssertTrue(try store.record(uid: "eltern", inList: list)?.isDirty ?? false)
    }

    func testRedoAfterUndo() throws {
        let store = try makeStore()
        try store.save(todo("A"), inList: list, now: testNow)
        let before = try store.snapshot(uids: ["a"], inList: list)
        var item = try XCTUnwrap(store.record(uid: "a", inList: list)).item
        item.isCompleted = true
        try store.save(item, inList: list, now: testNow)
        let after = try store.snapshot(uids: before.uids, inList: list)
        try store.restore(before)
        XCTAssertEqual(try store.record(uid: "a", inList: list)?.item.isCompleted, false)
        try store.restore(after)
        XCTAssertEqual(try store.record(uid: "a", inList: list)?.item.isCompleted, true)
    }

    func testOpenTaskCountsMatchesSingleCounts() throws {
        let store = try makeStore()
        let other = "/remote.php/dav/calendars/marv/privat/"
        try store.applyRemoteLists([RemoteList(href: list, name: "Schule"), RemoteList(href: other, name: "Privat")])
        try store.save(todo("a"), inList: list, now: testNow)
        try store.save(todo("b") { $0.isCompleted = true }, inList: list, now: testNow)
        try store.save(todo("c"), inList: other, now: testNow)
        try store.save(todo("d"), inList: other, now: testNow)
        try store.delete(uid: "d", inList: other)
        let counts = try store.openTaskCounts()
        XCTAssertEqual(counts[list], 1)
        XCTAssertEqual(counts[other], 1)
        for l in [list, other] { XCTAssertEqual(counts[l] ?? 0, try store.openTaskCount(inList: l)) }
    }
}
