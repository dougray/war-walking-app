package com.warwalking.app.data

import androidx.room.Dao
import androidx.room.Delete
import androidx.room.Insert
import androidx.room.Query
import androidx.room.Update
import kotlinx.coroutines.flow.Flow

@Dao
interface WalkSessionDao {
    @Insert
    suspend fun insert(session: WalkSessionEntity): Long

    @Update
    suspend fun update(session: WalkSessionEntity)

    @Query("SELECT * FROM walk_sessions ORDER BY createdAt DESC")
    fun observeAll(): Flow<List<WalkSessionEntity>>

    @Query("SELECT * FROM walk_sessions ORDER BY createdAt DESC")
    suspend fun getAll(): List<WalkSessionEntity>

    /** A walk is saved once; used so a restarted service never resurrects a saved walk. */
    @Query("SELECT COUNT(*) FROM walk_sessions WHERE startTime = :startTime")
    suspend fun countByStart(startTime: Long): Int

    @Query("SELECT * FROM walk_sessions WHERE id = :id")
    suspend fun getById(id: Long): WalkSessionEntity?

    @Delete
    suspend fun delete(session: WalkSessionEntity)
}
