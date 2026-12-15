package com.lacavatech.softphone.messages

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.ContactsContract
import androidx.core.content.ContextCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext

/** The phone's own address book, read only to show names and pick recipients. Nothing here leaves the phone. */
object DeviceContacts {
    data class Entry(val name: String, val label: String, val number: String)

    private val _names = MutableStateFlow<Map<String, String>>(emptyMap())
    /** Number key ([PhoneFormat.key]) → contact name. */
    val names: StateFlow<Map<String, String>> = _names
    private var entries: List<Entry> = emptyList()
    private var loadedAt = 0L

    fun canRead(context: Context) =
        ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED

    fun name(number: String): String? = PhoneFormat.key(number)?.let { _names.value[it] }

    /** One lookup without loading the whole address book: for a notification when the app is not open. */
    fun lookup(context: Context, number: String): String? {
        name(number)?.let { return it }
        if (!canRead(context) || number.isBlank()) return null
        return try {
            val uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(number))
            context.contentResolver.query(uri, arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        } catch (e: Exception) {
            null
        }
    }

    suspend fun loadIfStale(context: Context, force: Boolean = false) {
        if (!canRead(context)) return
        if (!force && System.currentTimeMillis() - loadedAt < 300_000) return
        val list = withContext(Dispatchers.IO) {
            val out = mutableListOf<Entry>()
            context.contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                arrayOf(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME, ContactsContract.CommonDataKinds.Phone.TYPE,
                    ContactsContract.CommonDataKinds.Phone.LABEL, ContactsContract.CommonDataKinds.Phone.NUMBER),
                null, null, ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME + " COLLATE LOCALIZED ASC",
            )?.use { c ->
                while (c.moveToNext()) {
                    val name = c.getString(0) ?: continue
                    val number = c.getString(3) ?: continue
                    val label = ContactsContract.CommonDataKinds.Phone.getTypeLabel(context.resources, c.getInt(1), c.getString(2)).toString()
                    out += Entry(name, label, number)
                }
            }
            out
        }
        entries = list
        _names.value = list.mapNotNull { e -> PhoneFormat.key(e.number)?.let { it to e.name } }.toMap()
        loadedAt = System.currentTimeMillis()
    }

    /** Contacts whose name or number matches what was typed, for picking a recipient. */
    fun suggestions(query: String, limit: Int = 8): List<Entry> {
        val text = query.trim()
        if (text.isEmpty()) return emptyList()
        val digits = text.filter { it.isDigit() }
        return entries.asSequence().filter { e ->
            e.name.contains(text, ignoreCase = true) || (digits.length >= 3 && e.number.filter { it.isDigit() }.contains(digits))
        }.take(limit).toList()
    }
}
