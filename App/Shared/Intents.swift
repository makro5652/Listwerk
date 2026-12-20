import AppIntents
import ListwerkCore

/// Liste als Auswahl in Kurzbefehlen.
struct TaskListEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { TypeDisplayRepresentation(name: "Liste") }
    static var defaultQuery = TaskListQuery()
    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct TaskListQuery: EntityQuery {
    @MainActor
    private func all() -> [TaskListEntity] {
        (AppModel.shared?.lists ?? []).filter(\.canWrite).map { TaskListEntity(id: $0.href, name: $0.name) }
    }
    func entities(for identifiers: [String]) async throws -> [TaskListEntity] {
        await all().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [TaskListEntity] { await all() }
}

enum IntentError: Error, CustomLocalizedStringResourceConvertible {
    case noList
    var localizedStringResource: LocalizedStringResource { "Keine beschreibbare Liste gefunden." }
}

/// „Eintrag hinzufügen“: versteht die Schnelleingabe („Elternbrief morgen 8 Uhr !“).
struct AddTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Eintrag hinzufügen"
    static var description = IntentDescription("Legt einen Eintrag in ToDo-Listwerk an. Datum, Uhrzeit, „!“ für wichtig und Wiederholungen werden erkannt.")

    @Parameter(title: "Text") var text: String
    @Parameter(title: "Liste") var list: TaskListEntity?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let model = AppModel.shared, let target = list?.id ?? model.entryTarget?.href else { throw IntentError.noList }
        model.quickAdd(text, to: target)
        let name = model.list(target)?.name ?? ""
        return .result(dialog: "\(L("Hinzugefügt in „{0}“", name)): \(text)")
    }
}

/// „Was steht heute an?“: offene Einträge aus „Mein Tag“ (heute fällig, überfällig, für heute vorgemerkt).
struct TodayTasksIntent: AppIntent {
    static var title: LocalizedStringResource = "Heute fällige Einträge"
    static var description = IntentDescription("Liefert die offenen Einträge aus „Mein Tag“.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
        let titles = (AppModel.shared?.todayTasks ?? []).map(\.item.title)
        let dialog = titles.isEmpty ? L("Heute nichts fällig.") : L("{0} Einträge: {1}", titles.count, titles.joined(separator: ", "))
        return .result(value: titles, dialog: "\(dialog)")
    }
}

struct ListwerkShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddTaskIntent(), phrases: [
            "Add a task in \(.applicationName)",
            "Eintrag in \(.applicationName) hinzufügen",
        ], shortTitle: "Eintrag hinzufügen", systemImageName: "plus.circle")
        AppShortcut(intent: TodayTasksIntent(), phrases: [
            "What's due today in \(.applicationName)",
            "Was steht heute in \(.applicationName) an",
        ], shortTitle: "Heute fällig", systemImageName: "sun.max")
    }
}
