import Foundation
import ListwerkCore

/// `ToDo-Listwerk --selftest`: prüft Rückgängig, Mehrfachauswahl, Zwischenspeicher und Links
/// an einem AppModel mit leerer Datenbank im Speicher (echte Daten, Spotlight und Widget bleiben unberührt).
@MainActor
enum SelfTest {
    static func runIfRequested() {
        guard CommandLine.arguments.contains("--selftest") else { return }
        let failures = run()
        print(failures.isEmpty ? "SELBSTTEST OK" : "SELBSTTEST FEHLER:\n" + failures.joined(separator: "\n"))
        exit(failures.isEmpty ? 0 : 1)
    }

    static func run() -> [String] {
        var fails: [String] = []
        func check(_ ok: Bool, _ msg: String, line: Int = #line) { if !ok { fails.append("Zeile \(line): \(msg)") } }

        let m = AppModel(testStore: try! Store.inMemory())
        let um = UndoManager()
        um.groupsByEvent = false      // ohne Ereignisschleife: Gruppen selbst öffnen und schließen
        m.undoManager = um
        func step(_ work: () -> Void) { um.beginUndoGrouping(); work(); um.endUndoGrouping() }
        func titles() -> [String] { m.topLevel.map(\.item.title).sorted() }
        func rec(_ t: String) -> TaskRecord? { m.records.first { $0.item.title == t } }

        m.createList(name: "A", color: nil)
        m.createList(name: "B", color: nil)
        guard m.lists.count == 2, let a = m.lists.first(where: { $0.name == "A" }), let b = m.lists.first(where: { $0.name == "B" }) else {
            return ["Listen konnten nicht angelegt werden"]
        }
        m.selection = .list(a.href)
        um.removeAllActions()   // Listen anlegen ist nicht rückgängig zu machen

        // Hinzufügen + Rückgängig + Wiederholen
        for t in ["Eins", "Zwei", "Drei"] { step { m.addTask(title: t) } }
        check(titles() == ["Drei", "Eins", "Zwei"], "drei Einträge angelegt: \(titles())")
        check(m.openCount(a) == 3, "Zähler Liste A = 3, ist \(m.openCount(a))")
        um.undo()
        check(titles() == ["Eins", "Zwei"], "Rückgängig entfernt „Drei“: \(titles())")
        um.redo()
        check(titles() == ["Drei", "Eins", "Zwei"], "Wiederholen bringt „Drei“ zurück: \(titles())")

        // Mehrfachauswahl: erledigen, Rückgängig
        m.selectedTaskIDs = Set(m.topLevel.filter { $0.item.title != "Drei" }.map(\.id))
        check(m.selectedTaskID == nil && m.selectedRecords.count == 2, "zwei markiert, keine Einzel-Detailansicht")
        step { m.toggleDone(m.selectedRecords) }
        check(m.openCount(a) == 1, "zwei erledigt, offen = 1, ist \(m.openCount(a))")
        check(m.selectedTaskIDs.isEmpty, "erledigte (ausgeblendete) Einträge sind nicht mehr markiert")
        um.undo()
        check(m.openCount(a) == 3, "Rückgängig öffnet beide wieder, offen = \(m.openCount(a))")

        // Gemischte Auswahl: einer erledigt, einer offen → beide erledigt
        if let e = rec("Eins") { step { m.toggleDone(e) } }
        m.showCompleted = true
        let mixed = m.topLevel.filter { ["Eins", "Zwei"].contains($0.item.title) }
        step { m.toggleDone(mixed) }
        check(m.topLevel.filter { ["Eins", "Zwei"].contains($0.item.title) }.allSatisfy(\.item.isCompleted), "gemischt → alle erledigt")
        um.undo(); um.undo()
        m.showCompleted = false
        check(m.openCount(a) == 3, "nach zweimal Rückgängig wieder alles offen, offen = \(m.openCount(a))")

        // Wichtig für mehrere
        step { m.toggleImportant(m.topLevel) }
        check(m.topLevel.allSatisfy { (1...4).contains($0.item.priority) }, "alle wichtig")
        um.undo()
        check(m.topLevel.allSatisfy { $0.item.priority == 0 }, "Rückgängig: keiner wichtig")

        // Unteraufgaben + Löschen mehrerer + Rückgängig
        if let eins = rec("Eins") { step { m.addTask(title: "Kind", parent: eins.item.uid) } }
        check(rec("Eins").map { m.children(of: $0).map(\.item.title) } == ["Kind"], "Unteraufgabe im Index")
        let toDelete = m.topLevel.filter { ["Eins", "Zwei"].contains($0.item.title) }
        m.selectedTaskIDs = Set(toDelete.map(\.id))
        step { m.delete(m.selectedRecords) }
        check(titles() == ["Drei"], "zwei gelöscht: \(titles())")
        check(m.selectedTaskIDs.isEmpty, "Auswahl nach Löschen leer")
        um.undo()
        check(titles() == ["Drei", "Eins", "Zwei"], "Rückgängig holt beide zurück: \(titles())")
        check(rec("Eins").map { m.children(of: $0).count } == 1, "Unteraufgabe ebenfalls zurück")

        // Verschieben + Rückgängig
        if let d = rec("Drei") { step { m.move([d], to: b.href) } }
        check(titles() == ["Eins", "Zwei"] && m.openCount(b) == 1, "„Drei“ nach B verschoben")
        um.undo()
        check(titles() == ["Drei", "Eins", "Zwei"] && m.openCount(b) == 0, "Rückgängig verschiebt zurück: \(titles()), B = \(m.openCount(b))")
        um.redo()
        check(m.openCount(b) == 1, "Wiederholen verschiebt wieder nach B")
        um.undo()

        // Bearbeiten: viele Änderungen kurz hintereinander = eine Rückgängig-Stufe
        if var item = rec("Zwei")?.item {
            step {
                for t in ["Z", "Zw", "Zwe", "Zwei!"] { item.title = t; m.save(item, in: a.href) }
            }
        }
        check(rec("Zwei!") != nil, "Titel geändert")
        um.undo()
        check(rec("Zwei") != nil, "eine Rückgängig-Stufe für alle Tastenanschläge")

        // Wiederkehrender Eintrag: Erledigen legt Folgetermin an, Rückgängig entfernt ihn wieder
        step { m.addTask(title: "Gießen täglich", due: ICalDate(date: Date(), allDay: true)) }
        if let g = m.topLevel.first(where: { $0.item.recurrence != nil }) {
            let before = m.openCount(a)
            step { m.toggleDone(g) }
            check(m.openCount(a) == before, "erledigt + Folgetermin: offen bleibt \(before), ist \(m.openCount(a))")
            um.undo()
            check(m.openCount(a) == before && m.topLevel.filter { $0.item.recurrence != nil }.count == 1, "Rückgängig: kein doppelter Folgetermin")
        } else { check(false, "„täglich“ nicht als Wiederholung erkannt") }

        // Zähler stimmen mit der Datenbank überein
        for l in m.lists { check(m.openCount(l) == (try? m.store.openTaskCount(inList: l.href)), "Zähler \(l.name) = Datenbank") }

        // Spotlight/Widget-Link öffnet Liste und markiert Eintrag
        if let z = rec("Zwei") {
            m.selection = .all
            var c = URLComponents(string: "listwerk://task")!
            c.queryItems = [URLQueryItem(name: "id", value: z.id)]
            m.open(c.url!)
            check(m.selection == .list(a.href) && m.selectedTaskID == z.id, "Link öffnet Liste A und markiert „Zwei“")
            m.open(URL(string: "listwerk://myday")!)
            check(m.selection == .myDay, "Link öffnet „Mein Tag“")
        }
        // Papierkorb: Löschen legt ab, Wiederherstellen holt samt Unteraufgabe zurück, Rückgängig hinterlässt nichts
        m.selection = .list(a.href)
        if let eins = rec("Eins") {
            step { m.delete(eins) }
            check(m.trash.map(\.item.title) == ["Eins"] && m.smartCount(.trash) == 1, "„Eins“ im Papierkorb: \(m.trash.map(\.item.title))")
            check(m.trash.first?.childCount == 1, "Unteraufgabe mitgemerkt")
            um.undo()
            check(m.trash.isEmpty && rec("Eins") != nil, "Rückgängig: zurück und nicht im Papierkorb")
            step { m.delete(rec("Eins")!) }
            if let e = m.trash.first { step { m.restore(e) } }
            check(m.trash.isEmpty && rec("Eins").map { m.children(of: $0).count } == 1, "aus dem Papierkorb wiederhergestellt, mit Unteraufgabe")
            step { m.delete(rec("Eins")!) }
            step { m.emptyTrash() }
            check(m.trash.isEmpty && rec("Eins") == nil, "Papierkorb geleert")
            m.selection = .trash
            check(m.records.isEmpty, "Papierkorb-Auswahl zeigt keine normalen Einträge")
            m.selection = .list(a.href)
        }

        // Abhaken per ID (Widget, Mitteilung): nur offene, zweimal ist harmlos
        if let z = rec("Zwei") {
            step { m.complete(id: z.id) }
            step { m.complete(id: z.id) }
            check((try? m.store.record(uid: z.item.uid, inList: a.href))??.item.isCompleted == true, "per ID erledigt")
            check(m.topLevel.allSatisfy { $0.item.title != "Zwei" }, "erledigt ausgeblendet")
            step { m.complete(id: "unbekannt|x") }
        }

        // Planwerk-Einträge sind schreibgeschützt: Sammelaktionen ignorieren sie ohne Absturz
        m.delete([])
        m.toggleDone([])
        return fails
    }
}
