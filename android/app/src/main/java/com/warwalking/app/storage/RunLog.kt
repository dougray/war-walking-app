// RunLog.kt
// Ported from Pocket Nomad (Mesh module, DriveLog.kt).
// SPDX-License-Identifier: Apache-2.0 (this file; WarWalker as a whole is GPL-3.0)
//
// "Run log": a plain-text diary of one walk - start and stop (and why), GPS
// fix found or lost, Pi scanner link up/down, upload results, and a heartbeat
// each minute with the running totals. It never leaves the phone unless the
// user shares it from History, so a walk that logged nothing can be explained
// afterwards. Locations are never written to it.

package com.warwalking.app.storage

import android.content.Context
import java.io.File
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

class RunLog(private val file: File, private val now: () -> Long = System::currentTimeMillis) {
    companion object {
        /** Oldest lines are dropped past this many. */
        const val MAX_LINES = 4000
        private val STAMP = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss").withZone(ZoneId.systemDefault())

        fun fileFor(context: Context, walkStartMs: Long): File =
            File(File(context.applicationContext.filesDir, "runlogs"), "walk-$walkStartMs.txt")

        fun read(context: Context, walkStartMs: Long): String? =
            fileFor(context, walkStartMs).takeIf { it.exists() }?.let { runCatching { it.readText() }.getOrNull() }
    }

    private val lines: MutableList<String> =
        runCatching { file.readLines().filter { it.isNotEmpty() }.toMutableList() }.getOrElse { mutableListOf() }

    val text: String get() = synchronized(lines) { lines.joinToString("\n") }

    fun note(event: String) {
        synchronized(lines) {
            lines += "${STAMP.format(Instant.ofEpochMilli(now()))} $event"
            if (lines.size > MAX_LINES) lines.subList(0, lines.size - MAX_LINES).clear()
            runCatching {
                file.parentFile?.mkdirs()
                val tmp = File(file.path + ".tmp")
                tmp.writeText(lines.joinToString("\n"))
                tmp.renameTo(file)
            }
        }
    }
}
