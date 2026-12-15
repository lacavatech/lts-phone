package com.lacavatech.softphone

import com.lacavatech.softphone.accounts.EnrollmentCode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** The same cases as the Apple app's EnrollmentCodeTests. Tokens here are made up. */
class EnrollmentCodeTest {
    private val token = "spe_abcdefghijklmnopqrstuvwxyz012345"

    private fun rejects(text: String, message: String) {
        try {
            EnrollmentCode.parse(text)
            fail("accepted: $text")
        } catch (e: EnrollmentCode.ParseError) {
            assertEquals(message, e.message)
        }
    }

    @Test fun qrJson() {
        val code = EnrollmentCode.parse("""{"v":1,"url":"https://pbx.example.com","token":"$token"}""")
        assertEquals("https://pbx.example.com", code.server)
        assertEquals(token, code.token)
    }

    @Test fun qrJsonWithoutVersionAndWhitespace() {
        val code = EnrollmentCode.parse("""  {"url":"https://pbx.example.com/","token":"$token"}
""")
        assertEquals("https://pbx.example.com", code.server)
    }

    @Test fun link() {
        val code = EnrollmentCode.parse("ltsphone://enroll?url=https%3A%2F%2Fpbx.example.com&token=$token")
        assertEquals("https://pbx.example.com", code.server)
        assertEquals(token, code.token)
    }

    @Test fun rejectsOtherVersions() = rejects("""{"v":2,"url":"https://pbx.example.com","token":"$token"}""", "This is not a softphone enrollment code.")
    @Test fun rejectsHttp() = rejects("""{"v":1,"url":"http://pbx.example.com","token":"$token"}""", "The enrollment code points to a server without HTTPS.")
    @Test fun rejectsOtherLinks() = rejects("https://pbx.example.com/?token=$token", "This is not a softphone enrollment code.")
    @Test fun rejectsWrongHost() = rejects("ltsphone://other?url=https://pbx.example.com&token=$token", "This is not a softphone enrollment code.")
    @Test fun rejectsNoServer() = rejects("""{"v":1,"token":"$token"}""", "This is not a softphone enrollment code.")
    @Test fun rejectsBadPrefix() = rejects("""{"v":1,"url":"https://pbx.example.com","token":"abc_abcdefghijklmnopqrstuvwxyz"}""", "The enrollment code is incomplete.")
    @Test fun rejectsShortToken() = rejects("""{"v":1,"url":"https://pbx.example.com","token":"spe_short"}""", "The enrollment code is incomplete.")
    @Test fun rejectsOddCharacters() = rejects("""{"v":1,"url":"https://pbx.example.com","token":"spe_abcdefghijklmnop/qrstuv"}""", "The enrollment code is incomplete.")
    @Test fun rejectsNonAscii() = rejects("""{"v":1,"url":"https://pbx.example.com","token":"spe_abcdefghijklmnopqrstuvé"}""", "The enrollment code is incomplete.")
    @Test fun rejectsGarbage() = rejects("hello", "This is not a softphone enrollment code.")
}

class DialingTest {
    @Test fun keepsDialableCharacters() {
        assertEquals("+15551234567", Dialing.dialableNumber("+1 (555) 123-4567"))
        assertEquals("*97", Dialing.dialableNumber("*97"))
        assertEquals("2010#", Dialing.dialableNumber("2010#"))
    }

    @Test fun rejectsEmptyAndInnerPlus() {
        assertNull(Dialing.dialableNumber("abc"))
        assertNull(Dialing.dialableNumber("1+2"))
    }

    @Test fun emergencyNumbers() {
        assertTrue(Dialing.isEmergencyNumber("911"))
        assertTrue(Dialing.isEmergencyNumber("112"))
        assertFalse(Dialing.isEmergencyNumber("*911"))
        assertFalse(Dialing.isEmergencyNumber("9110"))
        assertFalse(Dialing.isEmergencyNumber("2010"))
    }
}
