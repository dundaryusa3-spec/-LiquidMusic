package com.music.laya.ios

import com.music.laya.data.settings.AppSettings
import kotlinx.coroutines.flow.MutableStateFlow
import platform.Foundation.NSUserDefaults

internal object IosTrackLyricsOffset {
    val offset = MutableStateFlow(0)
    private var currentId: String? = null
    private const val PREFIX = "sosy.lyrics.offset."

    fun select(id: String?) {
        if (currentId == id) return
        currentId = id
        offset.value = id?.let {
            val defaults = NSUserDefaults.standardUserDefaults
            val key = PREFIX + it
            if (defaults.objectForKey(key) == null) AppSettings.lyricsOffsetMs.value
            else defaults.integerForKey(key).toInt()
        } ?: 0
    }

    fun set(value: Int) {
        val id = currentId ?: return
        val normalized = value.coerceIn(AppSettings.MIN_LYRICS_OFFSET_MS, AppSettings.MAX_LYRICS_OFFSET_MS)
        offset.value = normalized
        NSUserDefaults.standardUserDefaults.setInteger(normalized.toLong(), PREFIX + id)
    }
}
