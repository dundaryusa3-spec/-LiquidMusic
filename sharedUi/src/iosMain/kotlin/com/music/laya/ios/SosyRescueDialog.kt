package com.music.laya.ios

import androidx.compose.foundation.layout.Column
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import kotlinx.coroutines.launch

@Composable
internal fun SosyRescueDialog(player: IosPlayer, rescue: IosPlayer.PlaybackRescue) {
    val scope = rememberCoroutineScope()
    var searched by remember(rescue) { mutableStateOf(false) }
    var searching by remember(rescue) { mutableStateOf(false) }
    var candidate by remember(rescue) { mutableStateOf<IosPlayer.RescueCandidate?>(null) }
    AlertDialog(
        onDismissRequest = player::dismissRescue,
        title = { Text("Source Rescue") },
        text = {
            Column {
                Text(rescue.song.title)
                Text(rescue.reason)
                TextButton(
                    enabled = !searching && !player.isLoading,
                    onClick = {
                        searching = true
                        scope.launch {
                            try {
                                candidate = player.findRescueSource(rescue)
                            } catch (failure: Throwable) {
                                if (failure is kotlinx.coroutines.CancellationException) throw failure
                                candidate = null
                            } finally {
                                searching = false
                                searched = true
                            }
                        }
                    },
                ) { Text(if (searching) "Looking for another source…" else "Find another source") }
                candidate?.let { match ->
                    Text(if (match.canResume) "Matching recording" else "Possible match")
                    TextButton(
                        enabled = !player.isLoading,
                        onClick = { player.playRescueSource(rescue, match) },
                    ) {
                        Text(if (match.canResume) "Resume on ${match.name}" else "Play from the beginning on ${match.name}")
                    }
                }
                if (searched && candidate == null) Text("No matching source found. Your queue is saved.")
            }
        },
        confirmButton = { TextButton(enabled = !player.isLoading, onClick = player::retryRescue) { Text("Retry") } },
        dismissButton = { TextButton(enabled = !player.isLoading, onClick = player::skipRescue) { Text("Skip") } },
    )
}
