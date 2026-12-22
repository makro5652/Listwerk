package app.listwerk.android.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.listwerk.android.R
import app.listwerk.android.SyncStatus
import app.listwerk.android.container
import app.listwerk.android.data.AppPrefs
import app.listwerk.android.sync.Undo
import app.listwerk.android.sync.SyncRunner
import app.listwerk.core.Account
import app.listwerk.core.CalDAVClient
import app.listwerk.core.DavError
import app.listwerk.core.ICalDate
import app.listwerk.core.LoginFlowV2
import app.listwerk.core.retryTransientNetwork
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import app.listwerk.core.PlanwerkClient
import app.listwerk.core.PlanwerkLink
import app.listwerk.core.PlanwerkTask
import app.listwerk.core.exportBackup
import app.listwerk.core.importBackup
import app.listwerk.core.TaskList
import app.listwerk.core.TaskRecord
import app.listwerk.core.TodoItem
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

enum class Screen { MAIN, SETTINGS, LOGIN }

/** Sortierung wie in Microsoft To Do; MANUAL = eigene Reihenfolge (Ziehen). */
enum class SortMode { MANUAL, IMPORTANCE, DUE, ALPHA, CREATED }

/** Ein Eintrag der Hauptebene samt seinen Unteraufgaben. */
data class TaskGroup(val rec: TaskRecord, val children: List<TaskRecord>) {
    val uid: String get() = rec.item.uid

    /** Eindeutig auch über Listen hinweg (dieselbe UID kann in zwei Listen liegen). */
    val key: String get() = rec.id
}

sealed interface LoginState {
    data object Idle : LoginState
    data class Waiting(val url: String, val discovering: Boolean = false) : LoginState
    data class Failed(val message: String, val stage: Int? = null) : LoginState
}

sealed interface UiEvent {
    data class OpenUrl(val url: String) : UiEvent
    /** Snackbar mit „Rückgängig“; [text] beschreibt, was passiert ist. */
    data class Undoable(val undo: Undo, val text: String) : UiEvent
    data class Message(val text: String) : UiEvent
}

@OptIn(ExperimentalCoroutinesApi::class)
class MainViewModel(app: Application) : AndroidViewModel(app) {
    private val c = app.container
    private val repo = c.repository
    private val prefs = c.prefs

    /** Ein Nextcloud-Konto ist eingerichtet. Ohne Konto arbeitet die App rein lokal. */
    val signedIn = MutableStateFlow(prefs.signedIn)
    val onboarded = MutableStateFlow(prefs.onboarded)
    val layout = MutableStateFlow(prefs.layout)
    val sortMode = MutableStateFlow(runCatching { SortMode.valueOf(prefs.sortMode) }.getOrDefault(SortMode.CREATED))
    val search = MutableStateFlow("")
    val myDay = MutableStateFlow(prefs.myDay)
    val screen = MutableStateFlow(Screen.MAIN)
    val login = MutableStateFlow<LoginState>(LoginState.Idle)
    val dnsFallback = MutableStateFlow(prefs.dnsFallbackHost != null)
    val syncStatus: StateFlow<SyncStatus> = c.syncStatus
    val planwerkLinks: StateFlow<Map<String, PlanwerkLink>> = c.planwerkLinks
    val themeId = MutableStateFlow(prefs.themeId)
    val focusInput = MutableStateFlow(prefs.focusInputOnStart)
    val showCompleted = MutableStateFlow(prefs.showCompleted)
    val themes get() = c.themes

    /** Gewählte Liste (Href) oder [AppPrefs.ALL]. Beim Start die zuletzt benutzte. */
    val selection = MutableStateFlow(
        prefs.startList.let {
            when (it) {
                AppPrefs.START_LAST -> prefs.lastList ?: AppPrefs.ALL
                AppPrefs.START_TOP -> AppPrefs.ALL   // wird gesetzt, sobald die Listen gelesen sind (init)
                else -> it
            }
        },
    )

    /** In den Einstellungen gewählte Startliste ([AppPrefs.START_LAST], [AppPrefs.ALL] oder Href). */
    val startList = MutableStateFlow(prefs.startList)
    val detail = MutableStateFlow<Pair<String, String>?>(null)

    // SharedFlow statt Channel: Activity (Links) und Bildschirm (Snackbars) sammeln beide; ein Channel gäbe jedes Ereignis nur einem.
    private val events = kotlinx.coroutines.flow.MutableSharedFlow<UiEvent>(extraBufferCapacity = 16)
    val uiEvents: Flow<UiEvent> = events

    /** Null, solange die Datenbank noch nicht gelesen wurde. */
    val lists: StateFlow<List<TaskList>?> = repo.lists().stateIn(viewModelScope, SharingStarted.Eagerly, null)

    val openCounts: StateFlow<Map<String, Int>> = repo.openCounts().stateIn(viewModelScope, SharingStarted.Eagerly, emptyMap())

    /** Alle Einträge aller Listen (für die Zähler der intelligenten Listen). */
    private val everything: StateFlow<List<TaskRecord>> = repo.tasks(AppPrefs.ALL).stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())

    /** Offene Einträge je intelligenter Liste. */
    val dayProgress = combine(everything, myDay) { all, md ->
        val today = all.filter { it.item.parentUID == null && matches(AppPrefs.MY_DAY,it,md) }
        today.count { it.item.isCompleted } to today.size
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), 0 to 0)

    val smartCounts: StateFlow<Map<String, Int>> = combine(everything, myDay, c.planwerkTasks) { all, md, pw ->
        val open = all.filter { it.item.parentUID == null && !it.item.isCompleted }
        mapOf(
            AppPrefs.MY_DAY to open.count { matches(AppPrefs.MY_DAY, it, md) },
            AppPrefs.IMPORTANT to open.count { matches(AppPrefs.IMPORTANT, it, md) },
            AppPrefs.PLANNED to open.count { matches(AppPrefs.PLANNED, it, md) } + pw.size,
            AppPrefs.ALL to open.size,
        )
    }.stateIn(viewModelScope, SharingStarted.Eagerly, emptyMap())

    private fun matches(selection: String, rec: TaskRecord, md: Set<String>): Boolean = when (selection) {
        AppPrefs.MY_DAY -> rec.item.uid in md || rec.item.due?.localDay()?.let { !it.isAfter(java.time.LocalDate.now()) } == true
        AppPrefs.IMPORTANT -> rec.item.priority in 1..4
        AppPrefs.PLANNED -> rec.item.due != null
        AppPrefs.COMPLETED -> rec.item.isCompleted
        else -> true
    }

    /** Planwerk-Aufgaben erscheinen wie am Mac nur in „Geplant“. */
    private val rawTasks: Flow<List<TaskRecord>> = selection.flatMapLatest { sel ->
        if (sel == AppPrefs.PLANNED) combine(repo.tasks(sel), c.planwerkTasks) { own, pw -> own + pw } else repo.tasks(sel)
    }

    val groups: StateFlow<List<TaskGroup>?> = combine(
        combine(rawTasks, selection, myDay, ::Triple),
        combine(showCompleted, layout, sortMode, search) { a, b, c, d -> listOf(a, b, c, d) },
    ) { (all, sel, md), opts ->
        val completed = opts[0] as Boolean || opts[1] == AppPrefs.LAYOUT_TODO || sel == AppPrefs.COMPLETED
        val sort = opts[2] as SortMode
        val query = (opts[3] as String).trim()
        val byParent = all.filter { it.item.parentUID != null }.groupBy { it.item.parentUID }
        var tops = all.filter { it.item.parentUID == null }
            .filter { matches(sel, it, md) }
            .filter { completed || !it.item.isCompleted }
        if (query.isNotEmpty()) {
            tops = tops.filter { r ->
                listOf(r.item.title, r.item.notes).any { it.contains(query, ignoreCase = true) } ||
                    byParent[r.item.uid].orEmpty().any { it.item.title.contains(query, ignoreCase = true) }
            }
        }
        tops = when (sort) {
            SortMode.MANUAL -> if (sel == AppPrefs.PLANNED) tops.sortedBy { it.item.due?.valueString } else tops
            SortMode.IMPORTANCE -> tops.sortedBy { if (it.item.priority == 0) 10 else it.item.priority }
            SortMode.DUE -> tops.sortedWith(compareBy(nullsLast()) { it.item.due?.valueString })
            SortMode.ALPHA -> tops.sortedBy { it.item.title.lowercase() }
            // „Geplant“ bleibt nach Termin geordnet; sonst zuletzt Hinzugefügtes oben (ohne CREATED: letzte Änderung).
            SortMode.CREATED -> if (sel == AppPrefs.PLANNED) tops.sortedWith(compareBy(nullsLast()) { it.item.due?.valueString })
                else tops.sortedByDescending { it.item.created ?: it.item.lastModified }
        }
        tops.map { TaskGroup(it, byParent[it.item.uid].orEmpty()) }
    }.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    val currentList: StateFlow<TaskList?> = combine(lists, selection) { l, s -> l?.firstOrNull { it.href == s } }
        .stateIn(viewModelScope, SharingStarted.Eagerly, null)

    /** Liste, in die das Eingabefeld schreibt: die gewählte, sonst die zuletzt beschreibbare. */
    val entryTarget: StateFlow<TaskList?> = combine(lists, selection) { l, s ->
        val writable = l.orEmpty().filter { it.canWrite }
        writable.firstOrNull { it.href == s } ?: if (AppPrefs.isSmart(s)) writable.firstOrNull { it.href == prefs.lastWritableList } ?: writable.firstOrNull() else null
    }.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    init {
        // Auswahl prüfen, sobald die Listen da sind (zuletzt benutzte Liste kann inzwischen gelöscht sein).
        viewModelScope.launch {
            val l = lists.filterNotNull().first()
            // Gewählte Startliste existiert nicht mehr (gelöscht, Konto gewechselt): zurück auf „zuletzt benutzte“.
            val start = startList.value
            if (start != AppPrefs.START_LAST && start != AppPrefs.START_TOP && !AppPrefs.isSmart(start) && l.none { it.href == start }) setStartList(AppPrefs.START_TOP)
            if (startList.value == AppPrefs.START_TOP) l.firstOrNull()?.let { select(it.href) }
            if (!AppPrefs.isSmart(selection.value) && l.none { it.href == selection.value }) {
                select(l.firstOrNull()?.href ?: AppPrefs.ALL)
            }
        }
        if (signedIn.value) viewModelScope.launch(Dispatchers.Default) {
            c.planwerkLinks.value = prefs.loadPlanwerkLinks().associateBy { it.listPath }
            c.sync.ensurePeriodic()
        }
    }

    // MARK: Auswahl und Anzeige

    fun select(href: String) {
        selected.value = emptySet()
        selection.value = href
        prefs.lastList = href
        search.value = ""
        if (!AppPrefs.isSmart(href)) {
            val l = lists.value?.firstOrNull { it.href == href }
            if (l?.canWrite == true) prefs.lastWritableList = href
        }
    }

    fun setTheme(id: String) { themeId.value = id; prefs.themeId = id; c.widgets.update() }

    fun setStartList(value: String) { startList.value = value; prefs.startList = value }

    /** Favorit = feste Startliste; nochmal tippen hebt ihn auf. */
    /** Favorit wie am Mac: rückt an die oberste Stelle und öffnet damit beim Start; nochmal tippen hebt ihn auf. */
    fun toggleFavorite(href: String) {
        if (startList.value == href) { setStartList(AppPrefs.START_TOP); return }
        setStartList(href)
        lists.value?.indexOfFirst { it.href == href }?.takeIf { it > 0 }?.let { i -> lists.value?.get(i)?.let { moveList(it, -i) } }
    }

    fun moveList(list: TaskList, by: Int) {
        val order = lists.value.orEmpty().map { it.href }.toMutableList()
        val i = order.indexOf(list.href)
        if (i < 0 || i + by !in order.indices) return
        order.add(i + by, order.removeAt(i))
        viewModelScope.launch { repo.reorderLists(order) }
    }

    fun setFocusInput(on: Boolean) { focusInput.value = on; prefs.focusInputOnStart = on }

    fun setShowCompleted(on: Boolean) { showCompleted.value = on; prefs.showCompleted = on }

    fun setLayout(value: String) { layout.value = value; prefs.layout = value }

    fun setSort(mode: SortMode) { sortMode.value = mode; prefs.sortMode = mode.name }

    fun toggleMyDay(uid: String) {
        val now = prefs.myDay
        val next = if (uid in now) now - uid else now + uid
        prefs.myDay = next
        myDay.value = next
    }

    /** Stern wie in To Do: hohe Priorität an/aus. */
    fun toggleImportant(rec: TaskRecord) = if (PlanwerkTask.isPlanwerk(rec)) Unit else save(rec.item.copy(priority = if (rec.item.priority in 1..4) 0 else 1), rec.listHref)

    fun openDetail(rec: TaskRecord) {
        if (PlanwerkTask.isPlanwerk(rec)) { events.tryEmit(UiEvent.Message(c.app.getString(R.string.planwerk_readonly))); return }
        detail.value = rec.listHref to rec.item.uid
    }
    fun openDetail(listHref: String, uid: String) { detail.value = listHref to uid }
    fun closeDetail() { detail.value = null }
    fun recordFlow(listHref: String, uid: String): Flow<TaskRecord?> = repo.record(listHref, uid)

    fun childrenFlow(listHref: String, uid: String): Flow<List<TaskRecord>> =
        repo.observe { c.store.tasks(listHref).filter { it.item.parentUID == uid } }

    // MARK: Einträge

    fun addTask(title: String, color: String?, due: ICalDate?) {
        val target = entryTarget.value ?: return
        val sel = selection.value
        // Wie in To Do: in „Wichtig“ mit Stern, in „Geplant“ für heute, in „Mein Tag“ direkt im Tag.
        val today = java.time.LocalDate.now().let { ICalDate.day(it.year, it.monthValue, it.dayOfMonth) }
        viewModelScope.launch {
            val item = repo.addTask(
                target.href, title, color, due,
                priority = if (sel == AppPrefs.IMPORTANT) 1 else 0,
                quick = true,
                fallbackDue = today.takeIf { sel == AppPrefs.PLANNED },
            )
            if (item != null && sel == AppPrefs.MY_DAY) toggleMyDay(item.uid)
        }
    }

    fun addSubtask(parent: TaskRecord, title: String) {
        viewModelScope.launch { repo.addTask(parent.listHref, title, parentUid = parent.item.uid) }
    }

    fun save(item: TodoItem, listHref: String) { viewModelScope.launch { repo.save(item, listHref) } }

    fun toggleDone(rec: TaskRecord) = setDone(listOf(rec), !rec.item.isCompleted)

    private fun title(rec: TaskRecord) = rec.item.title.ifEmpty { c.app.getString(R.string.untitled) }

    /** Beschreibung für die Snackbar: Titel bei einem Eintrag, sonst die Anzahl. */
    private fun describe(recs: List<TaskRecord>, one: Int, many: Int) =
        if (recs.size == 1) c.app.getString(one, title(recs[0])) else c.app.getString(many, recs.size)

    /** Erledigt/offen; mehrere: sind alle erledigt, werden alle wieder geöffnet, sonst alle erledigt. */
    fun setDone(all: List<TaskRecord>, done: Boolean = !all.all { it.item.isCompleted }) {
        // Planwerk-Aufgaben werden in Planwerk abgehakt (ohne Rückgängig, wie am Mac).
        for (pw in all.filter(PlanwerkTask::isPlanwerk)) viewModelScope.launch {
            c.sync.completePlanwerk(pw)?.let { events.emit(UiEvent.Message(it)) }
        }
        val recs = all.filterNot(PlanwerkTask::isPlanwerk)
        if (recs.isEmpty()) return
        viewModelScope.launch {
            val undo = repo.setDone(recs, done) ?: return@launch
            val text = if (done) describe(recs, R.string.done_snackbar, R.string.done_many_snackbar)
            else describe(recs, R.string.reopened_snackbar, R.string.reopened_many_snackbar)
            events.emit(UiEvent.Undoable(undo, text))
        }
    }

    fun delete(rec: TaskRecord) = delete(listOf(rec))

    fun delete(all: List<TaskRecord>) {
        val recs = all.filterNot(PlanwerkTask::isPlanwerk)
        if (recs.isEmpty()) return
        viewModelScope.launch {
            val undo = repo.delete(recs)
            if (detail.value?.let { d -> recs.any { it.listHref == d.first && it.item.uid == d.second } } == true) closeDetail()
            events.emit(UiEvent.Undoable(undo, describe(recs, R.string.deleted_snackbar, R.string.deleted_many_snackbar)))
        }
    }

    fun undo(undo: Undo) { viewModelScope.launch { repo.undo(undo) } }

    fun move(rec: TaskRecord, to: String) = move(listOf(rec), to)

    fun move(all: List<TaskRecord>, to: String) {
        val recs = all.filterNot(PlanwerkTask::isPlanwerk)
        viewModelScope.launch {
            val undo = repo.move(recs, to) ?: return@launch
            detail.value?.let { d -> if (recs.any { it.item.uid == d.second && it.listHref == d.first }) detail.value = to to d.second }
            val name = lists.value?.firstOrNull { it.href == to }?.name.orEmpty()
            events.emit(UiEvent.Undoable(undo, c.app.getString(R.string.moved_snackbar, recs.size, name)))
        }
    }

    // MARK: Sicherung und PDF

    /** Alle Listen als JSON (gleiches Format wie am Mac) in die gewählte Datei. */
    fun exportBackup(uri: android.net.Uri) = io(R.string.backup_saved) {
        val text = c.store.exportBackup()
        c.app.contentResolver.openOutputStream(uri)!!.use { it.write(text.toByteArray()) }
        null
    }

    fun importBackup(uri: android.net.Uri) = io(R.string.backup_imported) {
        val text = c.app.contentResolver.openInputStream(uri)!!.use { String(it.readBytes()) }
        val home = c.store.account()?.homePath ?: app.listwerk.core.Store.LOCAL_HOME
        val (lists, tasks) = c.store.importBackup(text, home)
        c.sync.schedule(800); c.widgets.update()
        arrayOf(lists, tasks)
    }

    /** Abhakliste: alle Listen ([current] = false) oder die angezeigte Ansicht. */
    fun exportPdf(uri: android.net.Uri, current: Boolean) = io(R.string.pdf_saved) {
        val sections = if (current) {
            val title = currentList.value?.name ?: c.app.getString(R.string.app_name)
            listOf(app.listwerk.android.export.PdfExport.Section(title, groups.value.orEmpty().flatMap { listOf(it.rec) + it.children }))
        } else c.store.lists().map { app.listwerk.android.export.PdfExport.Section(it.name, c.store.tasks(it.href)) }
        c.app.contentResolver.openOutputStream(uri)!!.use { app.listwerk.android.export.PdfExport.write(sections, it) }
        null
    }

    /** Datei-Arbeit im Hintergrund, danach Meldung [ok] (mit Formatargumenten aus [block]) oder Fehler. */
    private fun io(ok: Int, block: () -> Array<Any>?) {
        viewModelScope.launch {
            val msg = try {
                val args = withContext(Dispatchers.IO) { block() }
                if (args == null) c.app.getString(ok) else c.app.getString(ok, *args)
            } catch (e: CancellationException) { throw e } catch (e: app.listwerk.core.BackupException) {
                c.app.getString(R.string.backup_invalid)
            } catch (e: Exception) {
                c.app.getString(R.string.file_failed, e.message ?: e.javaClass.simpleName)
            }
            events.emit(UiEvent.Message(msg))
        }
    }

    // MARK: Mehrfachauswahl (langes Drücken)

    /** Markierte Einträge (Schlüssel [TaskRecord.id]). Nicht leer = Auswahlmodus. */
    val selected = MutableStateFlow<Set<String>>(emptySet())

    fun toggleSelected(rec: TaskRecord) {
        selected.value = selected.value.let { if (rec.id in it) it - rec.id else it + rec.id }
    }

    fun clearSelection() { selected.value = emptySet() }

    /** Markierte, noch sichtbare Einträge (Haupt- und Unterebene). */
    fun selectedRecords(): List<TaskRecord> {
        val ids = selected.value
        return groups.value.orEmpty().flatMap { listOf(it.rec) + it.children }.filter { it.id in ids }
    }

    fun doneSelected() { setDone(selectedRecords()); clearSelection() }
    fun deleteSelected() { delete(selectedRecords()); clearSelection() }
    fun moveSelected(to: String) { move(selectedRecords(), to); clearSelection() }

    fun importantSelected() {
        val recs = selectedRecords().filterNot(PlanwerkTask::isPlanwerk)
        if (recs.isEmpty()) return
        val important = !recs.all { it.item.priority in 1..4 }
        viewModelScope.launch {
            val undo = repo.setImportant(recs, important)
            events.emit(UiEvent.Undoable(undo, c.app.getString(if (important) R.string.important_many_snackbar else R.string.unimportant_many_snackbar, recs.size)))
        }
        clearSelection()
    }

    fun myDaySelected() {
        val recs = selectedRecords()
        val add = !recs.all { it.item.uid in myDay.value }
        for (r in recs) if ((r.item.uid in myDay.value) != add) toggleMyDay(r.item.uid)
        clearSelection()
    }

    fun reorder(uid: String, afterUid: String?) {
        val list = currentList.value ?: return
        if (!list.canWrite || sortMode.value != SortMode.MANUAL || search.value.isNotBlank()) return
        viewModelScope.launch { repo.reorder(uid, list.href, afterUid) }
    }

    // MARK: Listen

    fun createList(name: String, color: String?) {
        viewModelScope.launch {
            val l = repo.createList(name, color)
            if (l != null) select(l.href)
        }
    }

    fun editList(list: TaskList, name: String, color: String?) { viewModelScope.launch { repo.renameList(list.href, name, color) } }

    fun deleteList(list: TaskList) {
        viewModelScope.launch {
            repo.deleteList(list.href)
            if (selection.value == list.href) select(AppPrefs.ALL)
            if (prefs.startList == list.href) setStartList(AppPrefs.START_TOP)
        }
    }

    // MARK: Abgleich

    fun syncNow() { viewModelScope.launch { c.sync.syncNow() } }

    // MARK: Anmeldung (Login Flow v2)

    private var loginJob: Job? = null

    /** Die Freigabe bezieht sich nur auf den in der Anmeldung ausgewählten Nextcloud-Host. */
    fun setDnsFallback(enabled: Boolean, serverUrl: String? = null) {
        dnsFallback.value = enabled
        if (!enabled) prefs.dnsFallbackHost = null
        else if (serverUrl != null) prefs.dnsFallbackHost = serverUrl.toHttpUrlOrNull()?.host
    }

    fun startLogin(serverInput: String) {
        loginJob?.cancel()
        val app = c.app
        var text = serverInput.trim().trimEnd('/')
        if (text.isEmpty()) return
        if (!text.contains("://")) text = "https://$text"
        if (!text.startsWith("https://", ignoreCase = true)) {
            login.value = LoginState.Failed(app.getString(R.string.login_https_only))
            return
        }
        val baseUrl = text.toHttpUrlOrNull()
        if (baseUrl == null || baseUrl.scheme != "https" || baseUrl.username.isNotEmpty() || baseUrl.password.isNotEmpty() || baseUrl.query != null || baseUrl.fragment != null) {
            login.value = LoginState.Failed(app.getString(R.string.login_invalid_address))
            return
        }
        prefs.dnsFallbackHost = if (dnsFallback.value) baseUrl.host else null
        login.value = LoginState.Waiting("")
        loginJob = viewModelScope.launch {
            var stage = R.string.login_stage_start
            try {
                val flow = LoginFlowV2(c.transport)
                val session = retryTransientNetwork { flow.start(baseUrl.toString()) }
                stage = R.string.login_stage_poll
                login.value = LoginState.Waiting(session.loginUrl)
                events.emit(UiEvent.OpenUrl(session.loginUrl))
                val creds = flow.waitForCredentials(session)
                stage = R.string.login_stage_discover
                login.value = LoginState.Waiting(session.loginUrl, discovering = true)
                // Wiederhole nur die lesende CalDAV-Entdeckung, nicht die erfolgreiche Einmal-Anmeldung.
                val client = CalDAVClient(creds.serverUrl, creds.loginName, creds.appPassword, c.transport)
                val found = retryTransientNetwork { client.discover() }
                stage = R.string.login_stage_save
                val account = Account(creds.serverUrl, creds.loginName, found.principal, found.home)
                val moved = withContext(Dispatchers.IO) {
                    c.secrets.put(c.sync.accountKey(account), creds.appPassword)
                    c.store.saveAccount(account)
                    // Ohne Anmeldung angelegte Listen gehen ins Konto und werden beim folgenden Abgleich hochgeladen.
                    c.store.adoptLocalLists(found.home)
                }
                prefs.remapLists(moved)
                moved[selection.value]?.let { selection.value = it }
                moved[startList.value]?.let { startList.value = it }
                prefs.signedIn = true
                prefs.onboarded = true
                signedIn.value = true
                onboarded.value = true
                login.value = LoginState.Idle
                screen.value = Screen.MAIN
                c.sync.ensurePeriodic()
                c.sync.syncNow()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                login.value = LoginState.Failed(e.message ?: e.javaClass.simpleName, stage)
            }
        }
    }

    /** „Ohne Anmeldung nutzen“: lokal arbeiten, eine erste Liste anlegen. */
    fun skipLogin() {
        setDnsFallback(false)
        prefs.onboarded = true
        onboarded.value = true
        screen.value = Screen.MAIN
        viewModelScope.launch {
            if (withContext(Dispatchers.IO) { c.store.lists().isEmpty() }) {
                repo.createList(c.app.getString(R.string.default_list_name), null)?.let { select(it.href) }
            }
        }
    }

    fun cancelLogin() { loginJob?.cancel(); login.value = LoginState.Idle }

    fun logout() {
        viewModelScope.launch {
            c.sync.cancelAll()
            withContext(Dispatchers.IO) {
                c.store.account()?.let { c.secrets.remove(c.sync.accountKey(it)) }
                c.store.wipe()
                c.reminders.reschedule()
            }
            prefs.clearAccountData()
            dnsFallback.value = false
            c.planwerkLinks.value = emptyMap()
            c.syncStatus.value = SyncStatus()
            c.widgets.update()
            signedIn.value = false
            onboarded.value = false
            selection.value = AppPrefs.ALL
            screen.value = Screen.MAIN
        }
    }

    // MARK: Planwerk

    val planwerkUrl = MutableStateFlow(prefs.planwerkUrl)
    val planwerkTokenSaved = MutableStateFlow(false)

    init {
        viewModelScope.launch(Dispatchers.IO) { planwerkTokenSaved.value = !c.secrets.get(SyncRunner.PLANWERK_TOKEN).isNullOrBlank() }
    }

    fun savePlanwerk(url: String, token: String) {
        viewModelScope.launch {
            val app = c.app
            val cleanUrl = url.trim().trimEnd('/')
            if (cleanUrl.isEmpty()) {
                prefs.planwerkUrl = ""
                withContext(Dispatchers.IO) { c.secrets.remove(SyncRunner.PLANWERK_TOKEN) }
                planwerkUrl.value = ""; planwerkTokenSaved.value = false
                c.planwerkLinks.value = emptyMap(); prefs.planwerkLinksJson = ""
                events.emit(UiEvent.Message(app.getString(R.string.planwerk_removed)))
                return@launch
            }
            val finalUrl = if (cleanUrl.contains("://")) cleanUrl else "https://$cleanUrl"
            val effectiveToken = token.trim().ifEmpty { withContext(Dispatchers.IO) { c.secrets.get(SyncRunner.PLANWERK_TOKEN) }.orEmpty() }
            try {
                val rev = PlanwerkClient(finalUrl, effectiveToken, c.transport).currentRevision()
                prefs.planwerkUrl = finalUrl
                planwerkUrl.value = finalUrl
                withContext(Dispatchers.IO) { c.secrets.put(SyncRunner.PLANWERK_TOKEN, effectiveToken) }
                planwerkTokenSaved.value = true
                events.emit(UiEvent.Message(app.getString(R.string.planwerk_connected, rev)))
                c.sync.schedule(0)
            } catch (e: CancellationException) {
                throw e
            } catch (e: DavError.Unauthorized) {
                events.emit(UiEvent.Message(app.getString(R.string.planwerk_token_rejected)))
            } catch (e: Exception) {
                events.emit(UiEvent.Message(app.getString(R.string.planwerk_failed, e.message ?: "")))
            }
        }
    }

    val lastSyncAt: Long get() = prefs.lastSyncAt
    fun account(): Flow<Account?> = signedIn.map { if (it) repo.account() else null }
}
