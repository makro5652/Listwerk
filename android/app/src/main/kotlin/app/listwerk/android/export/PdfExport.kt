package app.listwerk.android.export

import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import app.listwerk.core.TaskRecord
import java.io.OutputStream
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

/**
 * Abhakliste zum Ausdrucken (wie PDFExport.swift am Mac): je Liste eine Überschrift, darunter offene Einträge mit
 * Kästchen, Unteraufgaben eingerückt, Fälligkeit rechts. A4, neue Seite bei Bedarf.
 */
object PdfExport {
    data class Section(val title: String, val records: List<TaskRecord>)

    private const val W = 595  // A4 in Punkt
    private const val H = 842
    private const val M = 48f

    fun write(sections: List<Section>, out: OutputStream) {
        val doc = PdfDocument()
        val title = Paint().apply { textSize = 18f; typeface = Typeface.DEFAULT_BOLD; isAntiAlias = true }
        val text = Paint().apply { textSize = 11f; isAntiAlias = true }
        val small = Paint().apply { textSize = 9f; color = 0xFF666666.toInt(); isAntiAlias = true }
        val box = Paint().apply { style = Paint.Style.STROKE; strokeWidth = 0.8f; isAntiAlias = true }
        val dateFmt = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)
        var pageNo = 0
        var page: PdfDocument.Page? = null
        var y = 0f

        fun newPage() {
            page?.let { doc.finishPage(it) }
            pageNo++
            page = doc.startPage(PdfDocument.PageInfo.Builder(W, H, pageNo).create())
            y = M
        }
        fun ensure(space: Float) { if (page == null || y + space > H - M) newPage() }

        for (s in sections) {
            ensure(60f)
            y += 18f
            page!!.canvas.drawText(s.title, M, y, title)
            y += 14f
            val open = s.records.filter { !it.item.isCompleted && !it.isDeleted }
            val kids = open.filter { it.item.parentUID != null }.groupBy { it.item.parentUID }
            val rows = open.filter { it.item.parentUID == null }.flatMap { listOf(it to 0) + kids[it.item.uid].orEmpty().map { k -> k to 1 } }
            if (rows.isEmpty()) { ensure(16f); y += 14f; page!!.canvas.drawText("—", M, y, small) }
            for ((rec, depth) in rows) {
                ensure(18f)
                y += 16f
                val x = M + depth * 20f
                page!!.canvas.drawRect(x, y - 9f, x + 9f, y, box)
                val due = rec.item.due?.localDay(ZoneId.systemDefault())?.format(dateFmt)
                val maxW = W - M - x - 16f - (if (due != null) 80f else 0f)
                page!!.canvas.drawText(ellipsize(rec.item.title, text, maxW), x + 16f, y, text)
                if (due != null) page!!.canvas.drawText(due, W - M - small.measureText(due), y, small)
            }
            y += 10f
        }
        if (page == null) newPage()
        doc.finishPage(page)
        doc.writeTo(out)
        doc.close()
    }

    private fun ellipsize(s: String, p: Paint, max: Float): String {
        if (p.measureText(s) <= max) return s
        var t = s
        while (t.isNotEmpty() && p.measureText("$t…") > max) t = t.dropLast(1)
        return "$t…"
    }
}
