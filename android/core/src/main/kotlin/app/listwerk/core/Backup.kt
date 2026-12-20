package app.listwerk.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import java.time.Instant
import java.time.temporal.ChronoUnit

class BackupException : Exception("Die Datei ist keine Listwerk-Sicherung.")

/**
 * Unverschlüsselte Sicherung aller Listen als JSON, gleiches Format wie am Mac (Backup.swift): Einträge als
 * iCalendar-Text, damit nichts verloren geht. Eine Sicherung vom Mac lässt sich hier einlesen und umgekehrt.
 */
fun Store.exportBackup(now: Instant = Instant.now()): String {
    val root = buildJsonObject {
        put("format", "listwerk-backup")
        put("version", 1)
        put("exported", now.truncatedTo(ChronoUnit.SECONDS).toString())   // ISO 8601 ohne Bruchteile: liest auch der Mac
        putJsonArray("lists") {
            for (l in lists()) add(buildJsonObject {
                put("name", l.name)
                l.color?.let { put("color", it) }
                putJsonArray("tasks") { for (t in tasks(l.href).filter { !it.isDeleted }) add(JsonPrimitive(t.ics)) }
            })
        }
    }
    return Json { prettyPrint = true }.encodeToString(JsonObject.serializer(), root)
}

/**
 * Stellt eine Sicherung wieder her. Listen mit gleichem Namen werden ergänzt, Einträge mit gleicher UID überschrieben;
 * nichts wird gelöscht. Ein erneuter Import derselben Datei verdoppelt also nichts. Liefert (Listen, Einträge).
 */
fun Store.importBackup(text: String, homePath: String): Pair<Int, Int> {
    val root = runCatching { Json.parseToJsonElement(text) as JsonObject }.getOrNull() ?: throw BackupException()
    if ((root["format"] as? JsonPrimitive)?.contentOrNull != "listwerk-backup") throw BackupException()
    if (((root["version"] as? JsonPrimitive)?.intOrNull ?: 1) > 1) throw BackupException()
    val lists = (root["lists"] as? JsonArray)?.mapNotNull { it as? JsonObject } ?: throw BackupException()
    var count = 0
    val existing = lists()
    for (l in lists) {
        val name = (l["name"] as? JsonPrimitive)?.contentOrNull ?: continue
        val color = (l["color"] as? JsonPrimitive)?.contentOrNull
        val href = existing.firstOrNull { it.name == name }?.href ?: createList(name, color, homePath).href
        for (t in (l["tasks"] as? JsonArray).orEmpty()) {
            val ics = (t as? JsonPrimitive)?.contentOrNull ?: continue
            if (saveICS(ics, href) != null) count++
        }
    }
    return lists.size to count
}
