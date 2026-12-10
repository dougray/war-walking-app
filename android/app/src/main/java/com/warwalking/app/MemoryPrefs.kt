package com.warwalking.app

import android.content.SharedPreferences

/** SharedPreferences that never touches disk: everything is gone when the process ends. */
internal class MemoryPrefs : SharedPreferences {
    private val values = HashMap<String, Any>()
    private val listeners = LinkedHashSet<SharedPreferences.OnSharedPreferenceChangeListener>()

    override fun getAll(): MutableMap<String, *> = synchronized(values) { HashMap(values) }
    override fun contains(key: String?): Boolean = read(key) != null
    override fun getString(key: String?, defValue: String?): String? = read(key) as String? ?: defValue
    override fun getInt(key: String?, defValue: Int): Int = read(key) as Int? ?: defValue
    override fun getLong(key: String?, defValue: Long): Long = read(key) as Long? ?: defValue
    override fun getFloat(key: String?, defValue: Float): Float = read(key) as Float? ?: defValue
    override fun getBoolean(key: String?, defValue: Boolean): Boolean = read(key) as Boolean? ?: defValue

    @Suppress("UNCHECKED_CAST")
    override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
        (read(key) as Set<String>?)?.toMutableSet() ?: defValues

    private fun read(key: String?): Any? = synchronized(values) { values[key] }

    override fun edit(): SharedPreferences.Editor = Editor()

    override fun registerOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener) {
        synchronized(values) { listeners.add(l) }
    }

    override fun unregisterOnSharedPreferenceChangeListener(l: SharedPreferences.OnSharedPreferenceChangeListener) {
        synchronized(values) { listeners.remove(l) }
    }

    private inner class Editor : SharedPreferences.Editor {
        /** A null value means "remove this key". */
        private val changes = LinkedHashMap<String, Any?>()
        private var clearFirst = false

        private fun change(key: String?, value: Any?) = apply { if (key != null) changes[key] = value }

        override fun putString(key: String?, value: String?) = change(key, value)
        override fun putStringSet(key: String?, values: MutableSet<String>?) = change(key, values?.toSet())
        override fun putInt(key: String?, value: Int) = change(key, value)
        override fun putLong(key: String?, value: Long) = change(key, value)
        override fun putFloat(key: String?, value: Float) = change(key, value)
        override fun putBoolean(key: String?, value: Boolean) = change(key, value)
        override fun remove(key: String?) = change(key, null)
        override fun clear() = apply { clearFirst = true }

        override fun commit(): Boolean {
            val notify = synchronized(values) {
                if (clearFirst) values.clear()
                changes.forEach { (key, value) -> if (value == null) values.remove(key) else values[key] = value }
                listeners.toList()
            }
            notify.forEach { l -> changes.keys.forEach { l.onSharedPreferenceChanged(this@MemoryPrefs, it) } }
            return true
        }

        override fun apply() {
            commit()
        }
    }
}
