package com.zarz.mornye

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ExtensionWebViewsTest {
    @Test
    fun aSignInEndsAtItsCallbackWhateverComesAfterIt() {
        assertTrue(isCallback("example://done?code=1#x", "example://done"))
        assertTrue(isCallback("example://DONE/", "example://done"))
        assertTrue(isCallback("https://App.example.invalid/back?code=1", "https://app.example.invalid/back/"))
    }

    @Test
    fun anotherPlaceIsNotTheCallback() {
        assertFalse(isCallback("https://app.example.invalid/back/more", "https://app.example.invalid/back"))
        assertFalse(isCallback("https://app.example.invalid/Back", "https://app.example.invalid/back"))
        assertFalse(isCallback("https://app.example.invalid.evil.invalid/back", "https://app.example.invalid/back"))
        assertFalse(isCallback("https://evil.invalid/?to=example://done", "example://done"))
    }
}
