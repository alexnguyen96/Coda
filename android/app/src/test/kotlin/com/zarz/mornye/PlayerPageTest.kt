package com.zarz.mornye

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PlayerPageTest {
    @Test
    fun thePageIsAskedForAsADesktopBrowserDoes() {
        assertEquals(
            "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36",
            desktopAgent(
                "Mozilla/5.0 (Linux; Android 16; Phone Build/AB1; wv) AppleWebKit/537.36 (KHTML, like Gecko) " +
                    "Version/4.0 Chrome/143.0.0.0 Mobile Safari/537.36",
            ),
        )
        // A tablet does not say "Mobile".
        assertEquals(
            "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36",
            desktopAgent(
                "Mozilla/5.0 (Linux; Android 16; Tablet; wv) AppleWebKit/537.36 (KHTML, like Gecko) " +
                    "Version/4.0 Chrome/143.0.0.0 Safari/537.36",
            ),
        )
    }

    @Test
    fun aRuleBlocksAHostAndWhatIsBelowIt() {
        val rules = listOf("ads.example.invalid", "example.invalid/ad-logic/")
        assertTrue(isBlocked("ads.example.invalid", "/a.js", rules))
        assertTrue(isBlocked("one.Ads.example.invalid", "", rules))
        assertTrue(isBlocked("one.example.invalid", "/ad-logic/state", rules))
        assertFalse(isBlocked("one.example.invalid", "/songs", rules))
        assertFalse(isBlocked("badads.example.invalid", "/", rules))
        assertFalse(isBlocked("ads.example.invalid.other.invalid", "/", rules))
    }

    @Test
    fun aSignInIsKnownByItsCookie() {
        assertTrue(hasCookie("a=1; pass=xyz", "pass"))
        assertTrue(hasCookie("pass=xyz", "pass"))
        assertFalse(hasCookie("a=pass=1; mypass=xyz", "pass"))
        assertFalse(hasCookie("pass=", "pass"))
        assertFalse(hasCookie(null, "pass"))
    }
}
