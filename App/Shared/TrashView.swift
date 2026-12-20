import SwiftUI
import ListwerkCore

/// „Zuletzt gelöscht“: gelöschte Einträge 30 Tage wiederherstellen, auch nach dem Abgleich.
struct TrashView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var confirmEmpty = false

    var body: some View {
        List {
            Section {
                ForEach(model.trash) { entry in
                    HStack(spacing: 10) {
                        Image(systemName: "trash").foregroundStyle(theme.color(\.textSecondary))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.item.title.isEmpty ? L("Ohne Titel") : entry.item.title)
                                .foregroundStyle(theme.color(\.textPrimary))
                            Text(subtitle(entry)).font(.caption).foregroundStyle(theme.color(\.textSecondary))
                        }
                        Spacer()
                        Button(L("Wiederherstellen")) { model.restore(entry) }
                    }
                    .padding(.vertical, 2)
                    .contextMenu {
                        Button(L("Wiederherstellen")) { model.restore(entry) }
                        Button(L("Endgültig löschen"), role: .destructive) { model.removeFromTrash(entry) }
                    }
                    .listRowBackground(theme.color(\.surface))
                }
            } footer: {
                Text(L("Gelöschte Einträge bleiben {0} Tage hier und lassen sich wiederherstellen, auch wenn schon abgeglichen wurde.", Store.trashDays))
                    .font(.caption).foregroundStyle(theme.color(\.textSecondary))
            }
        }
        .overlay {
            if model.trash.isEmpty { ContentUnavailableView(L("Nichts gelöscht"), systemImage: "trash") }
        }
        .scrollContentBackground(.hidden)
        .background(ThemeBackground())
        .navigationTitle(L("Zuletzt gelöscht"))
        .toolbar {
            ToolbarItem {
                Button(L("Papierkorb leeren"), role: .destructive) { confirmEmpty = true }.disabled(model.trash.isEmpty)
            }
        }
        .confirmationDialog(L("Alle Einträge endgültig löschen?"), isPresented: $confirmEmpty) {
            Button(L("Papierkorb leeren"), role: .destructive) { model.emptyTrash() }
        }
    }

    private func subtitle(_ e: TrashEntry) -> String {
        var parts = [e.listName, L("gelöscht {0}", e.deletedAt.formatted(.relative(presentation: .named).locale(L10n.locale)))]
        if e.childCount > 0 { parts.append(L("{0} Unteraufgabe(n)", e.childCount)) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// „Zuletzt abgeglichen vor 3 Minuten“, aktualisiert sich jede Minute.
struct LastSyncLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if model.account != nil, let date = model.lastSync {
            TimelineView(.periodic(from: .now, by: 60)) { _ in
                Text(L("Zuletzt abgeglichen {0}", date.formatted(.relative(presentation: .named).locale(L10n.locale))))
                    .font(.caption2).foregroundStyle(theme.color(\.textSecondary))
            }
        }
    }
}
