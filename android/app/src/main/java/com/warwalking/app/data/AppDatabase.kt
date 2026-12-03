package com.warwalking.app.data

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

@Database(
    entities = [WalkSessionEntity::class, SeenNetworkEntity::class, WigleCellEntity::class],
    version = 5,
    exportSchema = true,
)
abstract class AppDatabase : RoomDatabase() {
    abstract fun walkSessionDao(): WalkSessionDao
    abstract fun seenNetworkDao(): SeenNetworkDao
    abstract fun wigleCellDao(): WigleCellDao

    companion object {
        /** v3 keeps unsent scan data and records where a walk's steps came from. */
        val MIGRATION_2_3 = object : Migration(2, 3) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE walk_sessions ADD COLUMN csvPath TEXT")
                db.execSQL("ALTER TABLE walk_sessions ADD COLUMN syncError TEXT")
                db.execSQL("ALTER TABLE walk_sessions ADD COLUMN stepSource TEXT")
                db.execSQL("ALTER TABLE walk_sessions ADD COLUMN sensorSteps INTEGER")
            }
        }

        /** v4: training track, per-band counts, new-to-me/WiGLE, Strava; seen networks + WiGLE cell cache. */
        val MIGRATION_3_4 = object : Migration(3, 4) {
            override fun migrate(db: SupportSQLiteDatabase) {
                listOf(
                    "trackPoints TEXT", "hrSamples TEXT", "distanceM REAL", "movingSeconds REAL",
                    "wifi24Count INTEGER", "wifi5Count INTEGER", "wifi6Count INTEGER", "bleCount INTEGER",
                    "newToMe INTEGER", "newToWigle INTEGER", "usedScanner INTEGER",
                    "stravaUploadId TEXT", "stravaActivityId TEXT", "stravaError TEXT",
                ).forEach { db.execSQL("ALTER TABLE walk_sessions ADD COLUMN $it") }
                db.execSQL("CREATE TABLE IF NOT EXISTS `seen_networks` (`mac` TEXT NOT NULL, `firstSeen` INTEGER NOT NULL, PRIMARY KEY(`mac`))")
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `wigle_cells` (`key` TEXT NOT NULL, `total` INTEGER NOT NULL, " +
                        "`medianLastSeenEpochDay` INTEGER, `fetchedAt` INTEGER NOT NULL, PRIMARY KEY(`key`))"
                )
            }
        }

        /** v5: walks recorded with a simulated scanner are flagged (never uploaded, never in stats). */
        val MIGRATION_4_5 = object : Migration(4, 5) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL("ALTER TABLE walk_sessions ADD COLUMN simulated INTEGER")
            }
        }

        val ALL_MIGRATIONS = arrayOf(MIGRATION_2_3, MIGRATION_3_4, MIGRATION_4_5)

        @Volatile private var instance: AppDatabase? = null

        fun get(context: Context): AppDatabase = instance ?: synchronized(this) {
            instance ?: Room.databaseBuilder(
                context.applicationContext,
                AppDatabase::class.java,
                "warwalker.db"
            )
                .addMigrations(*ALL_MIGRATIONS)
                // Only reached for schema jumps without a Migration (pre-v2
                // test installs); v2 -> v3 is migrated in place above.
                .fallbackToDestructiveMigration(true)
                .build().also { instance = it }
        }
    }
}
