package app.listwerk.android.sync

import app.listwerk.android.AppContainer
import app.listwerk.android.data.AppPrefs
import app.listwerk.core.Account
import app.listwerk.core.ICalDate
import app.listwerk.core.PlanwerkMeta
import app.listwerk.core.QuickEntry
import app.listwerk.core.Recurrence
import app.listwerk.core.Store
import app.listwerk.core.TaskList
import app.listwerk.core.TaskRecord
import app.listwerk.core.TodoItem
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.mapLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Rückgängig-Marke: vorheriger Zustand (Momentaufnahmen) oder ein Verschieben, das zurückverschoben wird. */
sealed interface Undo {
    class Restore(val snapshots: List<Store.Snapshot>) : Undo
    /** Zurückverschieben statt neu anlegen, damit auf dem Server kein Duplikat entsteht. */
    class Move(val back: List<Pair<String, String>>, val to: String) : Undo
}

/**
 * Einzige Schreibstelle der Oberfläche. Jede Änderung geht in den lokalen Speicher; danach werden Abgleich (gebündelt),
 * Widget und Erinnerungen angestoßen. Die Oberfläche greift nie selbst aufs Netz zu.
 */
class Repository(private val c: AppContainer) {
    private val store get() = c.store

    private suspend fun <T> io(block: () -> T): T = withContext(Dispatchers.IO) { block() }

    // MARK: Lesen (reaktiv über die Revision des Speichers)

    @OptIn(ExperimentalCoroutinesApi::class)
    fun <T> observe(query: () -> T): Flow<T> = store.revision.mapLatest { io(query) }

    fun lists(): Flow<List<TaskList>> = observe { store.lists() }

    fun openCounts(): Flow<Map<String, Int>> = observe { store.lists().associate { it.href to store.openTaskCount(it.href) } }

    /** Einträge einer Liste (Unteraufgaben inklusive) bzw. aller Listen bei [AppPrefs.ALL]. */
    fun tasks(selection: String): Flow<List<TaskRecord>> = observe {
        if (AppPrefs.isSmart(selection)) {
            val visible = store.lists().map { it.href }.toSet()
            store.allTasks().filter { it.listHref in visible }
        } else store.tasks(selection)
    }

    /** Offene Einträge der obersten Ebene für das Widget (einmalige Abfrage). */
    suspend fun openTopLevel(selection: String): List<TaskRecord> = io {
        val all = if (AppPrefs.isSmart(selection)) {
            val visible = store.lists().map { it.href }.toSet()
            store.allTasks().filter { it.listHref in visible }
        } else store.tasks(selection)
        all.filter { it.item.parentUID == null && !it.item.isCompleted && !it.isDeleted }
    }

    fun record(listHref: String, uid: String): Flow<TaskRecord?> = observe { store.record(uid, listHref)?.takeIf { !it.isDeleted } }

    suspend fun account(): Account? = io { store.account() }

    suspend fun writableTarget(preferred: String?): TaskList? = io {
        val lists = store.lists().filter { it.canWrite }
        lists.firstOrNull { it.href == preferred } ?: lists.firstOrNull { it.href == c.prefs.lastList } ?: lists.firstOrNull()
    }

    // MARK: Einträge

    suspend fun addTask(
        listHref: String,
        title: String,
        color: String? = null,
        due: ICalDate? = null,
        notes: String = "",
        parentUid: String? = null,
        priority: Int = 0,
        /** Schnelleingabe auswerten („Elternbrief morgen 8 Uhr !“, „Call mom tomorrow 8am“). */
        quick: Boolean = false,
        /** Termin, falls weder [due] noch die Schnelleingabe einen liefert (z. B. „Geplant“: heute). */
        fallbackDue: ICalDate? = null,
    ): TodoItem? {
        val trimmed = title.trim()
        if (trimmed.isEmpty()) return null
        val q = if (quick) QuickEntry.parse(trimmed) else QuickEntry(trimmed)
        val item = io {
            val list = store.list(listHref) ?: return@io null
            if (!list.canWrite) return@io null
            val base = TodoItem(
                title = q.title, notes = notes, color = color, due = due ?: q.due ?: fallbackDue, parentUID = parentUid,
                priority = if (q.important && priority == 0) 1 else priority, recurrence = q.recurrence,
                planwerk = if (list.isPlanwerkLinked) PlanwerkMeta() else null,
            )
            store.save(base, listHref).item
        }
        if (item != null) changed(delayMs = 800)
        return item
    }

    /** Eintrag aus Schnelleintrag, Teilen-Dialog oder Widget: landet lokal in der Zielliste und wird später abgeglichen. */
    suspend fun quickAdd(text: String, preferredList: String?): TodoItem? {
        val target = writableTarget(preferredList) ?: return null
        val lines = text.trim().lines()
        val title = lines.firstOrNull { it.isNotBlank() }?.trim() ?: return null
        val notes = lines.dropWhile { it.isBlank() }.drop(1).joinToString("\n").trim()
        return addTask(target.href, title, notes = notes, quick = true)
    }

    suspend fun save(item: TodoItem, listHref: String) {
        io { store.save(item, listHref) }
        changed(delayMs = 2500)
    }

    /** Merkt den Zustand der genannten Einträge (je Liste), führt [block] aus und liefert die Rückgängig-Marke. */
    private suspend fun undoable(recs: List<TaskRecord>, extra: Map<String, List<String>> = emptyMap(), delayMs: Long, block: () -> Unit): Undo {
        val targets = recs.groupBy({ it.listHref }, { it.item.uid }).toMutableMap()
        for ((l, uids) in extra) targets[l] = targets[l].orEmpty() + uids
        val undo = io {
            val snaps = targets.map { (l, uids) -> store.snapshot(uids, l) }
            block()
            Undo.Restore(snaps)
        }
        changed(delayMs)
        return undo
    }

    /**
     * Erledigt/offen für einen oder mehrere Einträge. Wiederkehrende (wie To Do): der Eintrag wird erledigt,
     * ein neuer mit dem nächsten Termin entsteht. Liefert null, wenn sich nichts ändert.
     */
    suspend fun setDone(recs: List<TaskRecord>, done: Boolean): Undo? {
        val changing = recs.filter { it.item.isCompleted != done }
        if (changing.isEmpty()) return null
        val copies = changing.associate { rec ->
            val item = rec.item
            val due = item.due
            val nextDay = if (done && due != null) item.recurrence?.let { Recurrence.next(it, due.localDay(java.time.ZoneId.systemDefault())) } else null
            rec.id to if (nextDay != null && due != null) item.copy(
                uid = java.util.UUID.randomUUID().toString().lowercase(), due = Recurrence.shift(due, nextDay),
                start = null, created = null, lastModified = null, attachments = emptyList(),
                reminders = item.reminders.filter { it.trigger is app.listwerk.core.ReminderTrigger.Relative }.map { it.copy() },
            ) else null
        }
        val extra = changing.mapNotNull { r -> copies[r.id]?.let { r.listHref to it.uid } }.groupBy({ it.first }, { it.second })
        return undoable(changing, extra, delayMs = 4000) {
            for (rec in changing) {
                val copy = copies[rec.id]
                if (copy != null) store.save(copy, rec.listHref)
                store.save(
                    rec.item.copy(
                        recurrence = if (copy != null) null else rec.item.recurrence,
                        isCompleted = done,
                        completedAt = if (done) java.time.Instant.now() else null,
                        percentComplete = if (done) 100 else 0,
                    ),
                    rec.listHref,
                )
            }
        }
    }

    /** Widget und Erinnerung: Eintrag per Liste und UID abhaken. */
    suspend fun setDone(listHref: String, uid: String, done: Boolean) {
        val rec = io { store.record(uid, listHref) }?.takeIf { !it.isDeleted } ?: return
        setDone(listOf(rec), done)
    }

    suspend fun toggleDone(rec: TaskRecord): Undo? = setDone(listOf(rec), !rec.item.isCompleted)

    /** Wichtig (Stern) für mehrere: Priorität 1 bzw. 0. */
    suspend fun setImportant(recs: List<TaskRecord>, important: Boolean): Undo =
        undoable(recs, delayMs = 2500) {
            for (rec in recs) store.save(rec.item.copy(priority = if (important) 1 else 0), rec.listHref)
        }

    // 4 s: Zeit für „Rückgängig“, bevor der Abgleich löscht
    suspend fun delete(recs: List<TaskRecord>): Undo =
        undoable(recs, delayMs = 4000) { for (rec in recs) store.delete(rec.item.uid, rec.listHref) }

    suspend fun undo(undo: Undo) {
        io {
            when (undo) {
                is Undo.Restore -> undo.snapshots.forEach { store.restore(it) }
                is Undo.Move -> undo.back.forEach { (uid, from) -> store.move(uid, undo.to, from) }
            }
        }
        changed(delayMs = 1500)
    }

    suspend fun move(recs: List<TaskRecord>, to: String): Undo? {
        val moving = recs.filter { it.listHref != to }
        if (moving.isEmpty()) return null
        io { for (r in moving) store.move(r.item.uid, r.listHref, to) }
        changed(delayMs = 1500)
        return Undo.Move(moving.map { it.item.uid to it.listHref }, to)
    }

    suspend fun reorder(uid: String, listHref: String, afterUid: String?) {
        io { store.reorder(uid, listHref, afterUid) }
        changed(delayMs = 2500)
    }

    // MARK: Listen

    suspend fun createList(name: String, color: String?): TaskList? {
        // Ohne Konto entstehen lokale Listen; sie werden beim Anmelden übernommen (Store.adoptLocalLists).
        val home = account()?.homePath ?: Store.LOCAL_HOME
        val created = io { store.createList(name.trim(), color, home) }
        changed(delayMs = 800)
        return created
    }

    suspend fun renameList(href: String, name: String, color: String?) {
        io {
            store.renameList(href, name.trim())
            store.setListColor(href, color)
        }
        changed(delayMs = 800)
    }

    suspend fun reorderLists(hrefs: List<String>) {
        io { store.reorderLists(hrefs) }
        changed(delayMs = 800)
    }

    suspend fun deleteList(href: String) {
        io { store.deleteList(href) }
        changed(delayMs = 800)
    }

    private fun changed(delayMs: Long) {
        c.sync.schedule(delayMs)
        c.widgets.update()
        c.scope.launch(Dispatchers.IO) { c.reminders.reschedule() }
    }
}
