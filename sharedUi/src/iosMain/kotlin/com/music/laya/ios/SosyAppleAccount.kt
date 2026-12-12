package com.music.laya.ios

import kotlinx.coroutines.flow.MutableStateFlow

interface SosyAppleAccountNative {
    fun open()
}

object SosyAppleAccount {
    var native: SosyAppleAccountNative? = null
    internal val signedIn = MutableStateFlow(false)
    fun updateSignedIn(value: Boolean) { signedIn.value = value }
}
