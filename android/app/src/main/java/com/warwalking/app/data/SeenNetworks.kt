package com.warwalking.app.data

import androidx.room.Dao
import androidx.room.Entity
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.PrimaryKey
import androidx.room.Query

/** Every transmitter this phone has ever logged, for "new to me" counts. */
@Entity(tableName = "seen_networks")
data class SeenNetworkEntity(
    @PrimaryKey val mac: String,
    val firstSeen: Long,
)

/** Cached WiGLE density for one ~250 m grid cell (routes: "fresh for everyone" / "stale"). */
@Entity(tableName = "wigle_cells")
data class WigleCellEntity(
    @PrimaryKey val key: String,
    val total: Int,
    val medianLastSeenEpochDay: Long?,
    val fetchedAt: Long,
)

@Dao
interface SeenNetworkDao {
    /** Returns the row id per item, -1 where it was already known. */
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertAll(items: List<SeenNetworkEntity>): List<Long>

    @Query("SELECT mac FROM seen_networks")
    suspend fun allMacs(): List<String>

    @Query("SELECT COUNT(*) FROM seen_networks")
    suspend fun count(): Int
}

@Dao
interface WigleCellDao {
    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(cell: WigleCellEntity)

    @Query("SELECT * FROM wigle_cells WHERE `key` IN (:keys)")
    suspend fun get(keys: List<String>): List<WigleCellEntity>
}
