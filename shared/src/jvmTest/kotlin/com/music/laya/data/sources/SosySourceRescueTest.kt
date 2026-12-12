package com.music.laya.data.sources

import com.music.laya.data.model.Song
import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class SosySourceRescueTest {
    @Test
    fun originalSlowedAndUltraSlowedAreDifferentRecordings() {
        val target = TrackMatcher.Target("LUZ ROJA (Ultra Slowed)", "bxkq", 155)
        fun recording(title: String) = Song(videoId = "test", title = title, artist = "bxkq", thumbnailUrl = null, fromAutoplay = false, durationText = "2:35")
        assertTrue(TrackMatcher.score(recording("LUZ ROJA (Ultra Slowed)"), target) != null)
        assertFalse(TrackMatcher.score(recording("LUZ ROJA (Slowed)"), target) != null)
        assertFalse(TrackMatcher.score(recording("LUZ ROJA"), target) != null)
    }
}
