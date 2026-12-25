package io.github.cliophate.paper.auth

import io.github.cliophate.paper.data.api.PaperError
import io.github.cliophate.paper.data.auth.DeviceSignIn
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceSignInTest {
    private val code = "A".repeat(42) + "_"
    private val state = "state-value"

    @Test fun `challenge matches RFC 7636 appendix B`() {
        assertEquals(
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            DeviceSignIn.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
        )
    }

    @Test fun `verifiers are 32 random bytes in base64url`() {
        val value = DeviceSignIn.randomString()
        assertTrue(Regex("[A-Za-z0-9_-]{43}").matches(value))
        assertNotEquals(value, DeviceSignIn.randomString())
    }

    @Test fun `accepts the exact callback`() {
        assertEquals(code, DeviceSignIn.code("${DeviceSignIn.REDIRECT_URI}?code=$code&state=$state", state))
        assertEquals(code, DeviceSignIn.code("${DeviceSignIn.REDIRECT_URI}?state=$state&code=$code", state))
    }

    @Test fun `rejects every other callback`() {
        val base = DeviceSignIn.REDIRECT_URI
        for (callback in listOf(
            "$base?code=$code&state=other", "$base?code=$code", "$base?state=$state", "$base",
            "$base?code=$code&code=$code&state=$state", "$base?code=$code&state=$state&state=$state",
            "$base?code=short&state=$state", "$base?code=${code}A&state=$state", "$base?code=${"é".repeat(43)}&state=$state",
            "$base?code=$code&state=$state#x", "$base/?code=$code&state=$state",
            "io.github.cliophate.paper://other/callback?code=$code&state=$state",
            "io.github.cliophate.paper://signin:80/callback?code=$code&state=$state",
            "io.github.cliophate.paper://a@signin/callback?code=$code&state=$state",
            "https://signin/callback?code=$code&state=$state", "$base?code=$code&state=%zz",
        )) {
            assertThrows(callback, PaperError.InvalidCallback::class.java) { DeviceSignIn.code(callback, state) }
        }
    }
}
