import SwiftUI
import ListwerkCore

/// Menüs mit Tastenkürzeln. Rückgängig/Wiederholen (⌘Z, ⇧⌘Z) liefert das Bearbeiten-Menü des Systems.
struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L("Neuer Eintrag")) { model.requestNewEntry() }.keyboardShortcut("n")
        }
        CommandMenu(L("Eintrag")) {
            let none = model.selectedRecords.isEmpty
            Button(L("Erledigt / wieder öffnen")) { model.toggleDone(model.selectedRecords) }
                .keyboardShortcut("d").disabled(none)
            Button(L("Wichtig an/aus")) { model.toggleImportant(model.selectedRecords) }
                .keyboardShortcut("i").disabled(none)
            Button(L("„Mein Tag“ an/aus")) { model.toggleMyDay(model.selectedRecords) }
                .keyboardShortcut("t").disabled(none)
            Divider()
            Button(L("Löschen")) { model.delete(model.selectedRecords) }.disabled(none)
        }
        CommandMenu(L("Gehe zu")) {
            ForEach(Array(SmartListInfo.all.enumerated()), id: \.offset) { i, s in
                Button(s.selection == .all ? L("Alle") : L(s.name)) { model.selection = s.selection }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
        }
    }
}
