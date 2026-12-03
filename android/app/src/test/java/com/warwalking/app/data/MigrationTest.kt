package com.warwalking.app.data

import androidx.sqlite.db.SupportSQLiteDatabase
import com.google.gson.JsonObject
import com.google.gson.JsonParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.lang.reflect.Proxy

/**
 * No device/Robolectric here, so this checks MIGRATION_4_5 against Room's
 * exported schemas: the SQL it runs adds exactly the walk_sessions columns
 * 5.json has and 4.json lacks, with the same affinity and nullability.
 */
class MigrationTest {
    private val dir = File("schemas/com.warwalking.app.data.AppDatabase")

    private fun schema(v: Int): JsonObject = JsonParser.parseString(File(dir, "$v.json").readText()).asJsonObject.getAsJsonObject("database")

    private fun walkColumns(v: Int): Map<String, JsonObject> =
        schema(v).getAsJsonArray("entities").map { it.asJsonObject }.first { it.get("tableName").asString == "walk_sessions" }
            .getAsJsonArray("fields").map { it.asJsonObject }.associateBy { it.get("columnName").asString }

    private fun sqlRunBy(migration: androidx.room.migration.Migration): List<String> {
        val sql = mutableListOf<String>()
        val db = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(SupportSQLiteDatabase::class.java)) { _, m, args ->
            if (m.name == "execSQL") sql += args[0] as String else error("unexpected call ${m.name}")
            null
        } as SupportSQLiteDatabase
        migration.migrate(db)
        return sql
    }

    @Test fun schemaV5IsExported() {
        assertEquals(5, schema(5).get("version").asInt)
        val col = walkColumns(5).getValue("simulated")
        assertEquals("INTEGER", col.get("affinity").asString)
        assertTrue(col.get("notNull")?.asBoolean != true)
    }

    @Test fun migration4to5MatchesExportedSchema() {
        assertEquals(4, AppDatabase.MIGRATION_4_5.startVersion)
        assertEquals(5, AppDatabase.MIGRATION_4_5.endVersion)
        val added = walkColumns(5) - walkColumns(4).keys
        val pattern = Regex("""ALTER TABLE walk_sessions ADD COLUMN (\w+) (\w+)( NOT NULL)?""")
        val ran = sqlRunBy(AppDatabase.MIGRATION_4_5).map { s -> pattern.matchEntire(s.trim()) ?: error("unexpected SQL: $s") }
        assertEquals(added.keys, ran.map { it.groupValues[1] }.toSet())
        for (m in ran) {
            val col = added.getValue(m.groupValues[1])
            assertEquals(col.get("affinity").asString, m.groupValues[2])
            assertEquals(col.get("notNull")?.asBoolean == true, m.groupValues[3].isNotEmpty())
        }
        // Other tables unchanged.
        fun tables(v: Int) = schema(v).getAsJsonArray("entities").map { it.asJsonObject.get("tableName").asString }.toSet()
        assertEquals(tables(4), tables(5))
        assertTrue(AppDatabase.MIGRATION_4_5 in AppDatabase.ALL_MIGRATIONS)
    }
}
