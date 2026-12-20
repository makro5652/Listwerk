import Foundation
import SwiftUI
import UniformTypeIdentifiers
import ListwerkCore

enum SidebarSelection: Hashable {
    case list(String)   // Liste (href)
    case all            // alle Einträge aller Listen
    // Intelligente Listen wie in Microsoft To Do
    case myDay, important, planned, completed
    case trash          // „Zuletzt gelöscht“ (30 Tage)

    var isSmart: Bool { if case .list = self { return false } else { return true } }
}

/// Sortierung wie in Microsoft To Do; `manual` = eigene Reihenfolge (Ziehen).
enum SortMode: String, CaseIterable, Identifiable {
    case manual, importance, due, alpha, created
    var id: String { rawValue }
    var label: String {
        switch self {
        case .manual: L("Eigene Reihenfolge")
        case .importance: L("Wichtigkeit")
        case .due: L("Fälligkeitsdatum")
        case .alpha: L("Alphabetisch")
        case .created: L("Neueste zuerst")
        }
    }
}

enum AppLayout: String, CaseIterable, Identifiable {
    case listwerk, todo
    var id: String { rawValue }
    var label: String { self == .listwerk ? "ToDo-Listwerk" : L("Wie Microsoft To Do") }
}

/// Zentrale Zustandsverwaltung. Die Oberfläche liest ausschließlich aus der lokalen Datenbank;
/// der Abgleich mit Nextcloud läuft getrennt (SyncEngine).
@MainActor
@Observable
final class AppModel {
    // Persistenter Zustand
    private(set) var store: Store
    var account: Account?
    var lists: [TaskList] = []
    var records: [TaskRecord] = []          // Einträge der aktuellen Auswahl (inkl. Unteraufgaben)
    var selection: SidebarSelection? { didSet { reloadTasks() } }
    /// Markierte Einträge (Mehrfachauswahl mit ⌘/⇧). Die Seitenleiste rechts zeigt einen Eintrag nur bei genau einem.
    var selectedTaskIDs: Set<String> = []
    var selectedTaskID: String? {
        get { selectedTaskIDs.count == 1 ? selectedTaskIDs.first : nil }
        set { selectedTaskIDs = newValue.map { [$0] } ?? [] }
    }
    var selectedRecords: [TaskRecord] { records.filter { selectedTaskIDs.contains($0.id) } }

    /// Fenster-UndoManager (aus RootView); nil auf Geräten ohne Fenster oder vor dem ersten Bild.
    weak var undoManager: UndoManager?
    /// Erhöht sich bei jedem Rückgängig/Wiederholen, damit offene Detailansichten ihren Entwurf neu laden.
    private(set) var undoGeneration = 0
    /// ⌘N: Eingabefeld der Liste fokussieren.
    private(set) var newEntryRequest = 0
    func requestNewEntry() { newEntryRequest += 1 }

    /// Zwischengespeichert in reloadLists/reloadTasks/reloadAll, weil Seitenleiste, Zeilen und Menüleiste bei jedem Zeichnen fragen.
    private(set) var listCounts: [String: Int] = [:]
    private(set) var topLevel: [TaskRecord] = []
    private var childIndex: [String: [TaskRecord]] = [:]
    private(set) var todayTasks: [TaskRecord] = []
    var showCompleted = false { didSet { reloadTasks() } }

    // Status
    var isSyncing = false
    var statusMessage: String?
    var errorMessage: String?
    var loginURL: URL?                      // Anmeldeseite (Login Flow v2), wird von der View geöffnet

    // Darstellung
    var themeID: String { didSet { try? store.setSetting("theme", themeID) } }
    var layout: AppLayout { didSet { try? store.setSetting("layout", layout.rawValue); reloadTasks() } }
    var sortMode: SortMode { didSet { try? store.setSetting("sort", sortMode.rawValue); reloadTasks() } }
    var searchText = "" { didSet { reloadTasks() } }

    /// Sprache der Oberfläche (Standard: Englisch). Gilt sofort; Systemmenüs folgen beim nächsten Start.
    var language: AppLanguage = AppModel.storedLanguage() {
        didSet {
            L10n.language = language
            UserDefaults.standard.set(language.rawValue, forKey: "appLanguage")
            UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
            reloadTasks()
        }
    }

    /// Vor dem ersten Fenster aufrufen (siehe ListwerkApp.init): setzt Sprache für Texte, Datumsformate und Systemmenüs.
    nonisolated static func storedLanguage() -> AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "") ?? .en
    }

    nonisolated static func applyStoredLanguage() {
        let lang = storedLanguage()
        L10n.language = lang
        UserDefaults.standard.set([lang.rawValue], forKey: "AppleLanguages")
    }

    /// Favoritenliste (Stern): wird beim Festlegen an die oberste Stelle geschoben. Nur auf diesem Gerät.
    var favoriteList: String? { didSet { try? store.setSetting("favorite", favoriteList) } }

    /// Startbildschirm erledigt: angemeldet oder „Ohne Anmeldung nutzen“ gewählt.
    var onboarded: Bool { didSet { try? store.setSetting("onboarded", onboarded ? "1" : nil) } }
    /// Anmeldung nachträglich aus den Einstellungen geöffnet.
    var showLogin = false

    /// UIDs in „Mein Tag“: nur auf diesem Gerät und nur für heute (wie in To Do beginnt jeder Tag leer).
    private(set) var myDay: Set<String> = []

    // Planwerk
    var planwerkURL: String { didSet { try? store.setSetting("planwerk.url", planwerkURL) } }
    var planwerkLinks: [String: PlanwerkLink] = [:]   // Schlüssel: Listen-href

    /// Für Kurzbefehle (App Intents), die ohne Fenster laufen.
    static weak var shared: AppModel?

    /// listwerk://myday (Widget) oder listwerk://task?id=<Liste|UID> öffnet die passende Ansicht.
    func open(_ url: URL) {
        guard url.scheme == "listwerk" else { return }
        switch url.host {
        case "myday": selection = .myDay
        case "task": reveal(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value ?? "")
        default: break
        }
    }

    private var engine: SyncEngine?
    private var syncTask: Task<Void, Never>?

    /// false im Selbsttest: kein Spotlight, kein Widget, keine Mitteilungen.
    let sideEffects: Bool

    init(testStore: Store? = nil) {
        sideEffects = testStore == nil
        // Ein defekter Datenträger soll die App nicht beim Start abstürzen lassen.
        let s = testStore ?? (try? Store(path: Self.databaseURL().path)) ?? (try! Store.inMemory())
        store = s
        themeID = (try? s.setting("theme")) ?? ThemeCatalog.systemID
        planwerkURL = (try? s.setting("planwerk.url")) ?? ""
        account = try? s.account()
        layout = AppLayout(rawValue: (try? s.setting("layout")) ?? "") ?? .listwerk
        // Ab 0.5.1: neueste Einträge oben. Eine früher gespeicherte Sortierung wird einmalig umgestellt.
        if (try? s.setting("sort.v2")) == nil {
            try? s.setSetting("sort", SortMode.created.rawValue)
            try? s.setSetting("sort.v2", "1")
        }
        sortMode = SortMode(rawValue: (try? s.setting("sort")) ?? "") ?? .created
        onboarded = (try? s.setting("onboarded")) == "1" || (try? s.account()) != nil
        myDay = Self.loadMyDay()
        favoriteList = (try? s.setting("favorite")) ?? nil
        reloadLists()
        // Beim Start immer die oberste Liste der Seitenleiste (der Favorit steht dort oben).
        if let first = lists.first { selection = .list(first.href) } else { selection = .all }
        configureEngine()
        try? s.purgeTrash()
        if let t = (try? s.setting("lastSync")).flatMap({ $0 }).flatMap(Double.init) { lastSync = Date(timeIntervalSince1970: t) }
        if sideEffects {
            startAutoSync()
            NotificationScheduler.install()
            #if os(macOS)
            WidgetData.observeQueue { [weak self] in self?.processWidgetQueue() }
            #endif
            Task { @MainActor [weak self] in self?.processWidgetQueue() }
        }
        // Zähler erst nach dem ersten Bild: hält den Start kurz.
        Task { @MainActor [weak self] in guard let self else { return }; self.updateSmartCounts((try? self.store.allTasks()) ?? []) }
    }

    static func databaseURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Listwerk", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("listwerk.sqlite")
    }

    // MARK: Theme

    func theme(systemIsDark: Bool) -> Theme { ThemeCatalog.resolve(id: themeID, systemIsDark: systemIsDark) }

    // MARK: Laden

    func reloadLists() {
        lists = (try? store.lists()) ?? []
        listCounts = (try? store.openTaskCounts()) ?? [:]
    }

    func reloadTasks() {
        guard let selection, selection != .trash else { records = []; topLevel = []; childIndex = [:]; return }
        let all: [TaskRecord]
        if case .list(let href) = selection { all = (try? store.tasks(inList: href)) ?? [] }
        else if selection == .planned { all = ((try? store.allTasks()) ?? []) + planwerkTasks }
        else { all = (try? store.allTasks()) ?? [] }
        // In der To-Do-Darstellung stehen Erledigte immer im eigenen, einklappbaren Abschnitt.
        let keepDone = showCompleted || layout == .todo || selection == .completed
        let query = searchText.trimmingCharacters(in: .whitespaces)
        var tops = all.filter { $0.item.parentUID == nil && matches(selection, $0) && (keepDone || !$0.item.isCompleted) }
        if !query.isEmpty {
            tops = tops.filter { r in
                r.item.title.localizedCaseInsensitiveContains(query) || r.item.notes.localizedCaseInsensitiveContains(query)
                    || all.contains { $0.item.parentUID == r.item.uid && $0.listHref == r.listHref && $0.item.title.localizedCaseInsensitiveContains(query) }
            }
        }
        switch sortMode {
        case .manual: if selection == .planned { tops.sort { ($0.item.due?.date() ?? .distantFuture) < ($1.item.due?.date() ?? .distantFuture) } }
        case .importance: tops.sort { ($0.item.priority == 0 ? 10 : $0.item.priority) < ($1.item.priority == 0 ? 10 : $1.item.priority) }
        case .due: tops.sort { ($0.item.due?.date() ?? .distantFuture) < ($1.item.due?.date() ?? .distantFuture) }
        case .alpha: tops.sort { $0.item.title.localizedCaseInsensitiveCompare($1.item.title) == .orderedAscending }
        case .created:
            // „Geplant“ bleibt nach Termin geordnet; sonst zuletzt Hinzugefügtes oben.
            if selection == .planned { tops.sort { ($0.item.due?.date() ?? .distantFuture) < ($1.item.due?.date() ?? .distantFuture) } }
            else { tops.sort { Self.addedAt($0) > Self.addedAt($1) } }
        }
        let shown = Set(tops.map(\.id))
        let children = all.filter { r in r.item.parentUID != nil && shown.contains(Self.recordID(list: r.listHref, uid: r.item.parentUID!)) }
        records = tops + children
        topLevel = tops
        childIndex = Dictionary(grouping: children) { Self.recordID(list: $0.listHref, uid: $0.item.parentUID!) }
        // Ausgeblendete Einträge (Filter, Suche, Listenwechsel) nicht unsichtbar markiert lassen.
        let visible = Set(records.map(\.id))
        if !selectedTaskIDs.isSubset(of: visible) { selectedTaskIDs.formIntersection(visible) }
    }

    /// Zeitpunkt des Hinzufügens: CREATED, sonst letzte Änderung (Einträge anderer Apps ohne CREATED).
    static func addedAt(_ r: TaskRecord) -> Date { r.item.created ?? r.item.lastModified ?? .distantPast }

    private static func recordID(list: String, uid: String) -> String {
        list + "|" + uid  // wie TaskRecord.id
    }

    func matches(_ selection: SidebarSelection, _ rec: TaskRecord) -> Bool {
        switch selection {
        case .myDay:
            if myDay.contains(rec.item.uid) { return true }
            guard let due = rec.item.due else { return false }
            return Calendar.current.startOfDay(for: due.date()) <= Calendar.current.startOfDay(for: Date())
        case .important: return (1...4).contains(rec.item.priority)
        case .planned: return rec.item.due != nil
        case .completed: return rec.item.isCompleted
        case .trash: return false
        case .all, .list: return true
        }
    }

    /// Offene Einträge der Hauptebene je intelligenter Liste. Zwischengespeichert: die Seitenleiste fragt bei jedem Zeichnen.
    private(set) var smartCounts: [SidebarSelection: Int] = [:]

    func smartCount(_ selection: SidebarSelection) -> Int { smartCounts[selection] ?? 0 }

    private func updateSmartCounts(_ all: [TaskRecord]) {
        let open = all.filter { $0.item.parentUID == nil && !$0.item.isCompleted }
        todayTasks = open.filter { matches(.myDay, $0) }
        var c: [SidebarSelection: Int] = [:]
        for s in [SidebarSelection.myDay, .important, .planned, .all] { c[s] = open.filter { matches(s, $0) }.count }
        c[.planned, default: 0] += planwerkTasks.count
        trash = (try? store.trash()) ?? []
        c[.trash] = trash.count
        smartCounts = c
    }

    // MARK: Zuletzt gelöscht

    private(set) var trash: [TrashEntry] = []

    /// Zurück in die ursprüngliche Liste; gibt es sie nicht mehr, in die zuletzt benutzte beschreibbare.
    func restore(_ entry: TrashEntry) {
        let fallback = lists.filter(\.canWrite).first { $0.href == lastWritableList }?.href ?? lists.first(where: \.canWrite)?.href
        perform {
            if try self.store.restoreFromTrash(entry, fallbackList: fallback) == nil {
                self.errorMessage = L("Keine beschreibbare Liste zum Wiederherstellen.")
            }
        }
        scheduleSync()
    }

    func removeFromTrash(_ entry: TrashEntry) { perform { try self.store.removeFromTrash(entry) } }
    func emptyTrash() { perform { try self.store.emptyTrash() } }

    // MARK: Abgleich im Hintergrund

    /// Zeitpunkt des letzten erfolgreichen Abgleichs (für „Zuletzt abgeglichen vor …“).
    private(set) var lastSync: Date?
    private var autoSyncTask: Task<Void, Never>?
    static let autoSyncInterval: TimeInterval = 300

    /// Gleicht alle 5 Minuten ab, solange die App läuft (auch nur in der Menüleiste). Fehler erscheinen still als Status.
    private func startAutoSync() {
        autoSyncTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.autoSyncInterval * 1_000_000_000))
                guard let self, self.account != nil else { continue }
                await self.syncNow(quiet: true)
            }
        }
    }

    // MARK: Aktionen aus Widget und Mitteilungen

    /// Eintrag per „Liste|UID“ abhaken (Widget, Mitteilung). Schon erledigte bleiben unberührt.
    func complete(id: String) {
        let parts = id.components(separatedBy: "|")
        guard parts.count == 2, let rec = (try? store.record(uid: parts[1], inList: parts[0])) ?? nil,
              !rec.isDeleted, !rec.item.isCompleted else { return }
        toggleDone([rec])
    }

    /// Im Widget abgehakte Einträge übernehmen (das Widget darf nicht selbst in die Datenbank schreiben).
    func processWidgetQueue() {
        #if os(macOS)
        for id in WidgetData.takeQueuedDone() { complete(id: id) }
        #endif
    }

    // MARK: Mein Tag, Wichtig

    private static func loadMyDay() -> Set<String> {
        let d = UserDefaults.standard
        guard d.string(forKey: "myDayDate") == Self.todayKey() else { return [] }
        return Set(d.stringArray(forKey: "myDay") ?? [])
    }

    private static func todayKey() -> String { Date().formatted(.iso8601.year().month().day()) }

    func isInMyDay(_ rec: TaskRecord) -> Bool { myDay.contains(rec.item.uid) }

    func toggleMyDay(_ uid: String) {
        myDay = Self.loadMyDay()
        if myDay.contains(uid) { myDay.remove(uid) } else { myDay.insert(uid) }
        UserDefaults.standard.set(Self.todayKey(), forKey: "myDayDate")
        UserDefaults.standard.set(Array(myDay), forKey: "myDay")
        updateSmartCounts((try? store.allTasks()) ?? [])
        reloadTasks()
    }

    /// „Mein Tag“ für mehrere: sind alle drin, werden alle entfernt, sonst alle hinzugefügt.
    func toggleMyDay(_ recs: [TaskRecord]) {
        let add = !recs.allSatisfy(isInMyDay)
        for r in recs where isInMyDay(r) != add { toggleMyDay(r.item.uid) }
    }

    /// Stern wie in To Do: hohe Priorität an/aus.
    func toggleImportant(_ rec: TaskRecord) { toggleImportant([rec]) }

    func reloadAll() {
        reloadLists()
        reloadTasks()
        let all = (try? store.allTasks()) ?? []
        updateSmartCounts(all)
        guard sideEffects else { return }
        SpotlightIndex.update(all, lists: lists)
        WidgetBridge.publish(today: todayTasks, lists: lists)
        Task { await NotificationScheduler.reschedule(records: all) }
    }

    var currentList: TaskList? {
        if case .list(let href) = selection { return lists.first { $0.href == href } }
        return nil
    }

    func list(_ href: String) -> TaskList? { lists.first { $0.href == href } }

    func children(of rec: TaskRecord) -> [TaskRecord] { childIndex[rec.id] ?? [] }

    func openCount(_ list: TaskList) -> Int { listCounts[list.href] ?? 0 }

    // MARK: Einträge ändern

    /// Liste, in die das Eingabefeld schreibt: die gewählte, in intelligenten Listen die zuletzt benutzte beschreibbare.
    var entryTarget: TaskList? {
        if let l = currentList { return l.canWrite ? l : nil }
        let writable = lists.filter(\.canWrite)
        return writable.first { $0.href == lastWritableList } ?? writable.first
    }

    private var lastWritableList: String? {
        get { UserDefaults.standard.string(forKey: "lastWritableList") }
        set { if sideEffects { UserDefaults.standard.set(newValue, forKey: "lastWritableList") } }
    }

    /// Eintrag aus der Schnelleingabe („Elternbrief morgen 8 Uhr !“): Datum, Uhrzeit, Wichtigkeit, Wiederholung.
    static func quickItem(_ text: String) -> TodoItem? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let q = QuickEntry.parse(trimmed)
        var item = TodoItem(title: q.title)
        item.due = q.due
        item.recurrence = q.recurrence
        if q.important { item.priority = 1 }
        return item
    }

    /// Menüleiste und globales Kürzel: direkt in eine bestimmte Liste.
    func quickAdd(_ text: String, to listHref: String) {
        guard var item = Self.quickItem(text), let list = list(listHref), list.canWrite else { return }
        if list.isPlanwerkLinked { item.planwerk = PlanwerkMeta() }
        lastWritableList = list.href
        undoable(L("Eintrag hinzufügen"), [(list.href, [item.uid])]) { _ = try self.store.save(item, inList: list.href) }
        scheduleSync()
    }

    func addTask(title: String, parent: String? = nil, due: ICalDate? = nil) {
        guard let list = entryTarget, var item = Self.quickItem(title) else { return }
        item.parentUID = parent
        if let due { item.due = due }
        if list.isPlanwerkLinked { item.planwerk = PlanwerkMeta() }
        // Wie in To Do: in „Wichtig“ mit Stern, in „Geplant“ für heute, in „Mein Tag“ direkt im Tag.
        if selection == .important { item.priority = 1 }
        if selection == .planned, item.due == nil { item.due = ICalDate(date: Date(), allDay: true) }
        lastWritableList = list.href
        undoable(L("Eintrag hinzufügen"), [(list.href, [item.uid])]) { _ = try self.store.save(item, inList: list.href) }
        if selection == .myDay { toggleMyDay(item.uid) }
        scheduleSync()
    }

    func isPlanwerk(_ rec: TaskRecord) -> Bool { rec.listHref.hasPrefix(PlanwerkTask.listPrefix) }

    func save(_ item: TodoItem, in listHref: String) {
        guard !listHref.hasPrefix(PlanwerkTask.listPrefix) else { return }
        // Tippen in der Detailansicht: eine Rückgängig-Stufe je Eintrag und Bearbeitungspause (3 s), nicht je Taste.
        let key = Self.recordID(list: listHref, uid: item.uid)
        let now = Date()
        if let last = lastEdit, last.key == key, now.timeIntervalSince(last.at) < 3 {
            perform { _ = try self.store.save(item, inList: listHref) }
        } else {
            undoable(L("Bearbeiten"), [(listHref, [item.uid])]) { _ = try self.store.save(item, inList: listHref) }
        }
        lastEdit = (key, now)
        scheduleSync(delay: 2)
    }
    private var lastEdit: (key: String, at: Date)?

    func toggleDone(_ rec: TaskRecord) { toggleDone([rec]) }

    /// Erledigt/offen für mehrere Einträge: sind alle erledigt, werden alle wieder geöffnet, sonst alle erledigt.
    func toggleDone(_ recs: [TaskRecord]) {
        for r in recs { if let id = PlanwerkTask.taskID(r) { completePlanwerk(id) } }
        let own = recs.filter { !isPlanwerk($0) }
        guard !own.isEmpty else { return }
        let markDone = !own.allSatisfy(\.item.isCompleted)
        var plan: [(rec: TaskRecord, copy: TodoItem?)] = []
        for rec in own where rec.item.isCompleted != markDone {
            plan.append((rec, markDone ? Self.nextOccurrence(of: rec.item) : nil))
        }
        guard !plan.isEmpty else { return }
        let targets = Dictionary(grouping: plan, by: \.rec.listHref).map { ($0.key, $0.value.flatMap { [$0.rec.item.uid] + ($0.copy.map { [$0.uid] } ?? []) }) }
        undoable(markDone ? L("Erledigt") : L("Wieder öffnen"), targets) {
            for (rec, copy) in plan {
                var item = rec.item
                if let copy {
                    _ = try self.store.save(copy, inList: rec.listHref)
                    item.recurrence = nil
                }
                item.isCompleted = markDone
                item.completedAt = markDone ? Date() : nil
                item.percentComplete = markDone ? 100 : 0
                _ = try self.store.save(item, inList: rec.listHref)
            }
        }
        scheduleSync(delay: 2)
    }

    /// Wiederkehrend (wie To Do): der erledigte Eintrag bleibt, ein neuer mit dem nächsten Termin entsteht.
    private static func nextOccurrence(of item: TodoItem) -> TodoItem? {
        guard let rule = item.recurrence, let due = item.due, let next = Recurrence.next(rule, from: due.date()) else { return nil }
        var copy = item
        copy.uid = UUID().uuidString.lowercased()
        let cal = Calendar.current
        let time = cal.dateComponents([.hour, .minute, .second], from: due.date())
        let nextDate = due.isAllDay ? next : (cal.date(byAdding: time, to: next) ?? next)
        copy.due = ICalDate(date: nextDate, allDay: due.isAllDay)
        copy.start = nil
        copy.created = nil
        copy.lastModified = nil
        copy.attachments = []
        copy.reminders = item.reminders.filter { if case .relative = $0.trigger { return true } else { return false } }
        return copy
    }

    /// Stern für mehrere Einträge: sind alle wichtig, wird der Stern überall entfernt.
    func toggleImportant(_ recs: [TaskRecord]) {
        let own = recs.filter { !isPlanwerk($0) }
        guard !own.isEmpty else { return }
        let important = !own.allSatisfy { (1...4).contains($0.item.priority) }
        undoable(L("Wichtig"), Self.targets(own)) {
            for rec in own {
                var item = rec.item
                item.priority = important ? 1 : 0
                _ = try self.store.save(item, inList: rec.listHref)
            }
        }
        scheduleSync(delay: 2)
    }

    func delete(_ rec: TaskRecord) { delete([rec]) }

    func delete(_ recs: [TaskRecord]) {
        let own = recs.filter { !isPlanwerk($0) }
        guard !own.isEmpty else { return }
        undoable(L("Löschen"), Self.targets(own)) {
            for rec in own { try self.store.delete(uid: rec.item.uid, inList: rec.listHref) }
        }
        selectedTaskIDs.subtract(own.map(\.id))
        scheduleSync()
    }

    func move(_ rec: TaskRecord, to target: String) { move([rec], to: target) }

    /// Verschieben samt Unteraufgaben. Rückgängig verschiebt zurück (statt neu anzulegen), damit auf dem Server kein Duplikat entsteht.
    func move(_ recs: [TaskRecord], to target: String) {
        let moving = recs.filter { $0.listHref != target && !isPlanwerk($0) }
        guard !moving.isEmpty else { return }
        perform { for rec in moving { try self.store.move(uid: rec.item.uid, fromList: rec.listHref, toList: target) } }
        if let um = undoManager {  // beim Rückgängig landet dies automatisch im Wiederholen-Stapel
            let back = moving.map { (uid: $0.item.uid, from: $0.listHref) }
            um.registerUndo(withTarget: self) { m in
                MainActor.assumeIsolated {
                    let now = back.compactMap { (try? m.store.record(uid: $0.uid, inList: target)) ?? nil }
                    for b in back { if let r = now.first(where: { $0.item.uid == b.uid }) { m.move([r], to: b.from) } }
                    m.undoGeneration += 1
                }
            }
            um.setActionName(L("Verschieben"))
        }
        scheduleSync()
    }

    private static func targets(_ recs: [TaskRecord]) -> [(String, [String])] {
        Dictionary(grouping: recs, by: \.listHref).map { ($0.key, $0.value.map(\.item.uid)) }
    }

    /// Führt `work` aus und legt eine Rückgängig-Stufe an, die den vorherigen Zustand der genannten Einträge
    /// (samt Unteraufgaben) wiederherstellt. Wiederholen funktioniert über die Gegen-Momentaufnahme.
    private func undoable(_ name: String, _ targets: [(String, [String])], _ work: () throws -> Void) {
        let before = targets.compactMap { try? store.snapshot(uids: $0.1, inList: $0.0) }
        perform(work)
        registerRestore(name, before)
    }

    private func registerRestore(_ name: String, _ snaps: [Store.Snapshot]) {
        guard let um = undoManager, !snaps.isEmpty else { return }
        um.registerUndo(withTarget: self) { m in
            MainActor.assumeIsolated {
                let current = snaps.compactMap { try? m.store.snapshot(uids: $0.uids, inList: $0.listHref) }
                m.perform { for s in snaps { try m.store.restore(s) } }
                m.registerRestore(name, current)
                m.lastEdit = nil
                m.undoGeneration += 1
                m.scheduleSync()
            }
        }
        um.setActionName(name)
    }

    /// Ziehen innerhalb der Liste: `offsets` der sichtbaren Hauptebene → neue Position.
    func reorder(from offsets: IndexSet, to destination: Int) {
        guard let list = currentList, list.canWrite, sortMode == .manual, searchText.isEmpty else { return }
        var items = topLevel
        items.move(fromOffsets: offsets, toOffset: destination)
        guard let moved = offsets.first.map({ topLevel[$0] }),
              let newIndex = items.firstIndex(where: { $0.id == moved.id }) else { return }
        let after = newIndex == 0 ? nil : items[newIndex - 1].item.uid
        undoable(L("Verschieben"), [(list.href, [moved.item.uid])]) { try self.store.reorder(uid: moved.item.uid, inList: list.href, after: after) }
        scheduleSync(delay: 2)
    }

    // MARK: Listen

    func createList(name: String, color: String?) {
        // Ohne Konto entstehen lokale Listen; beim Anmelden übernimmt sie Store.adoptLocalLists ins Konto.
        let home = account?.homePath ?? Store.localHome
        perform {
            let l = try self.store.createList(name: name, color: color, homePath: home)
            self.selection = .list(l.href)
        }
        scheduleSync()
    }

    /// Favorit = oberste Liste: Sie rückt nach oben und öffnet damit beim Start.
    func toggleFavorite(_ list: TaskList) {
        if favoriteList == list.href { favoriteList = nil; return }
        favoriteList = list.href
        if let i = lists.firstIndex(where: { $0.href == list.href }), i > 0 { moveLists(from: IndexSet(integer: i), to: 0) }
    }

    /// Listen in der Seitenleiste umordnen (Ziehen). Die Reihenfolge geht beim Abgleich als calendar-order an Nextcloud.
    func moveLists(from offsets: IndexSet, to destination: Int) {
        var hrefs = lists.map(\.href)
        hrefs.move(fromOffsets: offsets, toOffset: destination)
        perform { try self.store.reorderLists(hrefs) }
        scheduleSync(delay: 2)
    }

    /// Eine Liste um eine Stelle nach oben (-1) oder unten (+1) schieben.
    func moveList(_ list: TaskList, by delta: Int) {
        guard let i = lists.firstIndex(where: { $0.href == list.href }) else { return }
        let j = i + delta
        guard lists.indices.contains(j) else { return }
        moveLists(from: IndexSet(integer: i), to: delta > 0 ? j + 1 : j)
    }

    func renameList(_ list: TaskList, name: String, color: String?) {
        perform { try self.store.updateList(list.href, name: name, color: .some(color)) }
        scheduleSync()
    }

    func deleteList(_ list: TaskList) {
        perform { try self.store.deleteList(list.href) }
        if selection == .list(list.href) { selection = .all }
        scheduleSync()
    }

    /// Spotlight-Treffer oder Widget: Liste öffnen und Eintrag markieren.
    func reveal(_ id: String) {
        let parts = id.components(separatedBy: "|")
        guard parts.count == 2 else { return }
        if lists.contains(where: { $0.href == parts[0] }) { selection = .list(parts[0]) }
        if let rec = records.first(where: { $0.id == id }) {
            // Unteraufgaben stehen unter ihrem Eintrag; markiert wird der übergeordnete.
            if let p = rec.item.parentUID { selectedTaskID = Self.recordID(list: rec.listHref, uid: p) } else { selectedTaskID = id }
        }
    }

    private func perform(_ work: () throws -> Void) {
        do { try work() } catch { errorMessage = L("Speichern fehlgeschlagen: {0}", error.localizedDescription) }
        reloadAll()
    }

    // MARK: Anmeldung (Login Flow v2)

    func login(server: String) async {
        errorMessage = nil
        var text = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), url.host != nil else { errorMessage = L("Ungültige Server-Adresse."); return }
        do {
            let flow = LoginFlowV2()
            let session = try await flow.start(server: url)
            loginURL = session.loginURL
            statusMessage = L("Bitte im Browser den Zugriff bestätigen …")
            let creds = try await flow.waitForCredentials(session)
            loginURL = nil
            let client = CalDAVClient(serverURL: creds.serverURL, loginName: creds.loginName, appPassword: creds.appPassword)
            let found = try await client.discover()
            let acc = Account(serverURL: creds.serverURL, loginName: creds.loginName, principalPath: found.principal, homePath: found.home)
            CredentialStore.save(creds.appPassword, account: Self.accountKey(acc))
            try store.saveAccount(acc)
            // Ohne Anmeldung angelegte Listen gehen ins Konto und werden beim folgenden Abgleich hochgeladen.
            let moved = try store.adoptLocalLists(homePath: found.home)
            if case .list(let old) = selection, let new = moved[old] { selection = .list(new) }
            if let old = lastWritableList, let new = moved[old] { lastWritableList = new }
            if let old = favoriteList, let new = moved[old] { favoriteList = new }
            account = acc
            onboarded = true
            showLogin = false
            statusMessage = nil
            await NotificationScheduler.requestAuthorization()
            configureEngine()
            await syncNow()
        } catch {
            loginURL = nil
            statusMessage = nil
            errorMessage = L("Anmeldung fehlgeschlagen: {0}", error.localizedDescription)
        }
    }

    func logout() {
        if let acc = account { CredentialStore.delete(account: Self.accountKey(acc)) }
        engine = nil
        try? store.wipe()
        SpotlightIndex.clear()
        account = nil
        onboarded = false
        planwerkLinks = [:]
        reloadAll()
        selection = nil
    }

    /// „Ohne Anmeldung nutzen“: lokal arbeiten, eine erste Liste anlegen.
    func skipLogin() {
        onboarded = true
        if lists.isEmpty { createList(name: L("Aufgaben"), color: nil) }
    }

    static func accountKey(_ a: Account) -> String { "\(a.loginName)@\(a.serverURL.absoluteString)" }

    private func configureEngine() {
        guard let acc = account, let pw = CredentialStore.load(account: Self.accountKey(acc)) else { engine = nil; return }
        let client = CalDAVClient(serverURL: acc.serverURL, loginName: acc.loginName, appPassword: pw)
        engine = SyncEngine(store: store, service: client)
    }

    // MARK: Synchronisation

    /// Bündelt viele schnelle Änderungen zu einem Abgleich.
    func scheduleSync(delay: TimeInterval = 0.5) {
        guard engine != nil else { return }
        syncTask?.cancel()
        syncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled { return }
            await self?.syncNow()
        }
    }

    /// `quiet`: Abgleich im Hintergrund – Fehler nur als Statuszeile, kein Hinweisfenster alle 5 Minuten.
    func syncNow(quiet: Bool = false) async {
        processWidgetQueue()
        guard let engine, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        var failure: String?
        do {
            let report = try await engine.syncAll()
            statusMessage = report.isClean ? nil : report.errors.joined(separator: "\n")
            if report.conflicts > 0 { statusMessage = L("{0} Konflikt(e) automatisch aufgelöst.", report.conflicts) }
            lastSync = Date()
            try? store.setSetting("lastSync", String(lastSync!.timeIntervalSince1970))
        } catch SyncError.notConfigured {
            failure = L("Kein Nextcloud-Konto eingerichtet.")
        } catch DAVError.unauthorized {
            failure = L("Anmeldung abgelaufen. Bitte neu anmelden.")
        } catch {
            failure = L("Abgleich fehlgeschlagen: {0}", error.localizedDescription)
        }
        if let failure { if quiet { statusMessage = failure } else { errorMessage = failure } }
        await refreshPlanwerk()
        reloadAll()
    }

    // MARK: Planwerk

    var planwerkToken: String {
        get { CredentialStore.load(account: "planwerk-token") ?? "" }
        set { newValue.isEmpty ? CredentialStore.delete(account: "planwerk-token") : CredentialStore.save(newValue, account: "planwerk-token") }
    }

    /// Offene, terminierte Aufgaben aus dem Gantt-Plan; erscheinen in „Geplant“ und lassen sich dort abhaken.
    var planwerkTasks: [TaskRecord] = []

    private var planwerkClient: PlanwerkClient? {
        guard let base = URL(string: planwerkURL), !planwerkURL.isEmpty, !planwerkToken.isEmpty else { return nil }
        return PlanwerkClient(baseURL: base, token: planwerkToken)
    }

    @discardableResult
    func refreshPlanwerk() async -> String {
        guard let client = planwerkClient else { planwerkTasks = []; return L("Adresse und Token eintragen.") }
        do {
            let state = try await client.fetchState()
            let links = state.links
            let paths = Set(links.map(\.listPath))
            for l in lists where paths.contains(l.href) != l.isPlanwerkLinked { try store.setPlanwerkLinked(l.href, !l.isPlanwerkLinked) }
            planwerkLinks = Dictionary(links.map { ($0.listPath, $0) }, uniquingKeysWith: { a, _ in a })
            planwerkTasks = state.plannedRecords(skipLists: Set(lists.map(\.href)))
            reloadAll()
            return L("Verbunden. {0} offene Aufgabe(n) in „Geplant“, {1} Projekt(e) mit Nextcloud-Liste.", planwerkTasks.count, links.count)
        } catch {
            // Planwerk ist optional; ein Fehler blockiert nichts.
            statusMessage = L("Planwerk nicht erreichbar.")
            return L("Fehler: {0}", error)
        }
    }

    func completePlanwerk(_ id: Int) {
        guard let client = planwerkClient else { return }
        let removed = planwerkTasks.filter { PlanwerkTask.taskID($0) == id }
        planwerkTasks.removeAll { PlanwerkTask.taskID($0) == id }   // sofort ausblenden
        reloadAll()
        Task {
            do { try await client.setDone(taskID: id, true) }
            catch {
                planwerkTasks += removed
                reloadAll()
                errorMessage = L("Planwerk: Abhaken fehlgeschlagen ({0}). Darf der Token schreiben?", error.localizedDescription)
            }
        }
    }

    // MARK: Anhänge

    /// Mit Konto: in die Nextcloud-Dateien (Ordner „Listwerk“), damit der Anhang überall erreichbar ist.
    /// Ohne Konto: Kopie im App-Ordner, nur auf diesem Gerät.
    func addAttachment(_ file: URL, to rec: TaskRecord) async {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let name = file.lastPathComponent
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType
        do {
            let ref: AttachmentRef
            if let acc = account, let pw = CredentialStore.load(account: Self.accountKey(acc)) {
                let user = acc.principalPath?.split(separator: "/").last.map { String($0).removingPercentEncoding ?? String($0) } ?? acc.loginName
                let client = CalDAVClient(serverURL: acc.serverURL, loginName: acc.loginName, appPassword: pw)
                ref = try await client.uploadAttachment(try Data(contentsOf: file), filename: name, mimeType: mime, userID: user)
            } else {
                let dir = Self.databaseURL().deletingLastPathComponent().appendingPathComponent("Anhänge/\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let dest = dir.appendingPathComponent(name)
                try FileManager.default.copyItem(at: file, to: dest)
                ref = AttachmentRef(uri: dest.absoluteString, mimeType: mime, filename: name)
            }
            // Frisch laden: der Eintrag kann sich während des Hochladens geändert haben.
            guard var item = (try? store.record(uid: rec.item.uid, inList: rec.listHref))?.item else { return }
            item.attachments.append(ref)
            save(item, in: rec.listHref)
        } catch {
            errorMessage = L("Anhang fehlgeschlagen: {0}", error.localizedDescription)
        }
    }

    // MARK: Microsoft To Do (Import)

    var msClientID: String {
        get { (try? store.setting("mstodo.clientid")) ?? "" }
        set { try? store.setSetting("mstodo.clientid", newValue.trimmingCharacters(in: .whitespaces)) }
    }
    var msConnected: Bool { CredentialStore.load(account: "mstodo-refresh") != nil }
    var msLogin: MSTodoClient.DeviceCode?     // Code, den der Nutzer auf microsoft.com/link eingibt

    /// Verbindet per Geräte-Code (falls nötig) und importiert alle Listen. Gibt eine Meldung für die Oberfläche zurück.
    func importMSTodo() async -> String {
        guard !msClientID.isEmpty else { return L("Bitte zuerst die App-ID (Client-ID) eintragen.") }
        let home = account?.homePath ?? Store.localHome
        let client = MSTodoClient(clientID: msClientID)
        do {
            var tokens: MSTodoClient.Tokens
            if let refresh = CredentialStore.load(account: "mstodo-refresh") {
                do { tokens = try await client.refresh(refresh) } catch DAVError.http(let st, _) where st == 400 {
                    CredentialStore.delete(account: "mstodo-refresh")   // Token widerrufen oder abgelaufen
                    return L("Anmeldung abgelaufen, bitte erneut auf „Verbinden“ klicken.")
                }
            } else {
                let code = try await client.startDeviceLogin()
                msLogin = code
                defer { msLogin = nil }
                let deadline = Date().addingTimeInterval(TimeInterval(code.expiresIn))
                var found: MSTodoClient.Tokens?
                while found == nil, Date() < deadline {
                    try await Task.sleep(for: .seconds(code.interval))
                    found = try await client.pollDeviceLogin(code)
                }
                guard let f = found else { return L("Anmeldung abgelaufen, bitte erneut versuchen.") }
                tokens = f
            }
            CredentialStore.save(tokens.refresh, account: "mstodo-refresh")
            let data = try await client.fetchAll(accessToken: tokens.access)
            let n = try store.importMSTodo(data, homePath: home)
            reloadAll()
            scheduleSync()
            return L("{0} Liste(n), {1} Aufgabe(n) importiert.", n.lists, n.tasks)
        } catch {
            return L("Fehler: {0}", error)
        }
    }

    func disconnectMSTodo() { CredentialStore.delete(account: "mstodo-refresh") }

    // MARK: Sichern und Drucken

    var homeForNewLists: String { account?.homePath ?? Store.localHome }

    func importBackup(from url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let n = try store.importBackup(Data(contentsOf: url), homePath: homeForNewLists)
            reloadAll()
            scheduleSync()
            return L("{0} Liste(n), {1} Eintrag/Einträge wiederhergestellt.", n.lists, n.tasks)
        } catch {
            return L("Fehler: {0}", error.localizedDescription)
        }
    }

    /// Alle Listen, nur offene Einträge: zum Ausdrucken und Abhaken.
    func pdfAllLists() -> Data {
        PDFExport.make(lists.map { l in
            let all = (try? store.tasks(inList: l.href)) ?? []
            return .init(title: l.name, rows: PDFExport.rows(all, tops: all.filter { $0.item.parentUID == nil }, includeDone: false))
        })
    }

    /// Die gerade angezeigte Liste bzw. Ansicht, wie sie zu sehen ist.
    func pdfCurrentView() -> Data {
        PDFExport.make([.init(title: selectionTitle,
                              rows: PDFExport.rows(records, tops: topLevel, includeDone: showCompleted || selection == .completed))])
    }
}
