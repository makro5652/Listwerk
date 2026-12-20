import SwiftUI
import ListwerkCore

/// Kontextmenü der Liste: ein Eintrag wie bisher, mehrere als Sammelaktionen.
struct SelectionContextMenu: View {
    @Environment(AppModel.self) private var model
    let ids: Set<String>

    var body: some View {
        let recs = model.records.filter { ids.contains($0.id) }
        if recs.count == 1, let rec = recs.first {
            TaskContextMenu(rec: rec)
        } else if !recs.isEmpty {
            BatchActions(recs: recs)
        }
    }
}

/// Aktionen für mehrere Einträge (Kontextmenü und Detailbereich).
struct BatchActions: View {
    @Environment(AppModel.self) private var model
    let recs: [TaskRecord]

    var body: some View {
        let own = recs.filter { !model.isPlanwerk($0) }
        Button(own.allSatisfy(\.item.isCompleted) ? L("Alle wieder öffnen") : L("Alle erledigt")) { model.toggleDone(recs) }
        Button(own.allSatisfy { (1...4).contains($0.item.priority) } ? L("Nicht mehr wichtig") : L("Als wichtig markieren")) { model.toggleImportant(own) }
        Button(own.allSatisfy(model.isInMyDay) ? L("Aus „Mein Tag“ entfernen") : L("Zu „Mein Tag“ hinzufügen")) { model.toggleMyDay(own) }
        Menu(L("Verschieben nach …")) {
            ForEach(model.lists.filter(\.canWrite)) { l in
                Button(l.name) { model.move(own, to: l.href) }
            }
        }
        Divider()
        Button(L("{0} Einträge löschen", own.count), role: .destructive) { model.delete(own) }
    }
}

/// Detailbereich bei mehreren markierten Einträgen.
struct MultiSelectionView: View {
    @Environment(AppModel.self) private var model
    let recs: [TaskRecord]

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "checklist.checked").font(.system(size: 40)).foregroundStyle(.secondary)
            Text(L("{0} Einträge ausgewählt", recs.count)).font(.title2.bold())
            VStack(alignment: .leading, spacing: 8) { BatchActions(recs: recs) }
                .buttonStyle(.bordered)
                .fixedSize()
            Text(L("Tipp: Leertaste hakt ab, ⌫ löscht, ⌘Z macht rückgängig.")).font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Tasten in der Eintragsliste: Leertaste = erledigt, ⌫ = löschen (beides rückgängig machbar).
    func taskListKeys() -> some View { modifier(TaskListKeys()) }
}

private struct TaskListKeys: ViewModifier {
    @Environment(AppModel.self) private var model
    func body(content: Content) -> some View {
        content
            .onKeyPress(.space) {
                let recs = model.selectedRecords
                guard !recs.isEmpty else { return .ignored }
                model.toggleDone(recs)
                return .handled
            }
            #if os(macOS)
            .onDeleteCommand { model.delete(model.selectedRecords) }
            #endif
    }
}
