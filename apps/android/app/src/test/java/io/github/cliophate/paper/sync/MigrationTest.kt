package io.github.cliophate.paper.sync

import android.database.sqlite.SQLiteDatabase
import androidx.room.Room
import io.github.cliophate.paper.context
import io.github.cliophate.paper.data.api.PaperJson
import io.github.cliophate.paper.data.local.HighlightEditRow
import io.github.cliophate.paper.data.local.PaperDatabase
import java.io.File
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class MigrationTest {
    private fun JsonObject.text(name: String) = getValue(name).jsonPrimitive.content

    @Test fun `version 1 gains the highlight tables and keeps its queue`() = runBlocking {
        val schema = PaperJson.parseToJsonElement(File("schemas/${PaperDatabase::class.java.name}/1.json").readText())
            .jsonObject.getValue("database").jsonObject
        val name = "migration.db"
        SQLiteDatabase.openOrCreateDatabase(context.getDatabasePath(name).apply { parentFile!!.mkdirs() }, null).use { old ->
            for (table in schema.getValue("entities").jsonArray.map { it.jsonObject }) {
                fun run(sql: String) = old.execSQL(sql.replace("\${TABLE_NAME}", table.text("tableName")))
                run(table.text("createSql"))
                table["indices"]?.jsonArray?.forEach { run(it.jsonObject.text("createSql")) }
            }
            for (view in schema.getValue("views").jsonArray.map { it.jsonObject }) {
                old.execSQL(view.text("createSql").replace("\${VIEW_NAME}", view.text("viewName")))
            }
            schema.getValue("setupQueries").jsonArray.forEach { old.execSQL(it.jsonPrimitive.content) }
            old.execSQL("INSERT INTO edits (entry, read_change, desired, base_read, base_starred, attempts) VALUES ('a', 1, 1, 0, 0, 0)")
            old.version = 1
        }
        val database = Room.databaseBuilder(context, PaperDatabase::class.java, name).build()
        assertEquals("a", database.library().edits().single().entry)
        database.highlights().replaceEdits(listOf(HighlightEditRow(0, "id", "a", "{}")))
        assertEquals(1, database.highlights().edits().size)
        database.close()
    }
}
