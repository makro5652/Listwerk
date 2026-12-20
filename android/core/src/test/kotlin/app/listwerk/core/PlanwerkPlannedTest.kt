package app.listwerk.core

import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Wie PlanwerkPlannedTests.swift. */
class PlanwerkPlannedTest {
    private val json = """
    {"rev":7,"projects":[{"id":1,"name":"12 Chemie","color":"#1e66f5","archived":0},
      {"id":2,"name":"Alt","archived":1},
      {"id":3,"name":"9a","nc_calendar":"https://c.example.org/remote.php/dav/calendars/m/9a/"}],
     "groups":[{"id":4,"project_id":1,"name":"Kurs A"}],"members":[{"id":1,"name":"Alex"}],
     "tasks":[{"id":10,"project_id":1,"title":"Klausur","kind":"milestone","end_date":"2026-12-03","done":0,"group_id":4,"assignee_id":1},
              {"id":11,"project_id":1,"title":"Erledigt","end_date":"2026-12-03","done":1},
              {"id":12,"project_id":2,"title":"Archiviert","end_date":"2026-12-03","done":0},
              {"id":13,"project_id":3,"title":"Über Nextcloud","end_date":"2026-12-03","done":0},
              {"id":14,"project_id":1,"title":"Ohne Datum","done":0}]}
    """

    @Test fun plannedRecordsSkipDoneArchivedUndatedAndSyncedLists() {
        val state = PlanwerkJson.parseState(json)
        val recs = state.plannedRecords(setOf("/remote.php/dav/calendars/m/9a/"))
        assertEquals(listOf("Klausur"), recs.map { it.item.title })
        val r = recs[0]
        assertEquals(ICalDate.day(2026, 12, 3), r.item.due)
        assertEquals(listOf("12 Chemie"), r.item.tags)
        assertEquals(PlanwerkMeta(PlanwerkKind.MILESTONE, "Kurs A", "Alex"), r.item.planwerk)
        assertEquals(10, PlanwerkTask.taskID(r))
        assertTrue(PlanwerkTask.isPlanwerk(r))
        assertEquals(2, state.plannedRecords().size, "ohne lokale Liste kommt das Nextcloud-Projekt mit")
    }

    @Test fun stateWithoutTasksStillDecodes() {
        assertTrue(PlanwerkJson.parseState("""{"rev":1,"projects":[],"groups":[],"members":[]}""").plannedRecords().isEmpty())
    }

    @Test fun setDoneSendsPut() = runBlocking {
        val sent = mutableListOf<HttpRequest>()
        val t = object : HttpTransport {
            override suspend fun send(request: HttpRequest): HttpResponse { sent += request; return HttpResponse(200, emptyMap(), "{}".toByteArray()) }
        }
        PlanwerkClient("https://p.example.org", "pwk_x", t).setDone(10, true)
        assertEquals("PUT", sent.single().method)
        assertEquals("https://p.example.org/api/tasks/10", sent.single().url)
        assertEquals("""{"done":1}""", String(sent.single().body!!))
    }
}
