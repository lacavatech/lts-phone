package com.lacavatech.softphone

import com.lacavatech.softphone.messages.Parse
import com.lacavatech.softphone.messages.PhoneFormat
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant

/** Numbers are made up (555). */
class PhoneFormatTest {
    @Test fun display() {
        assertEquals("(770) 555-0109", PhoneFormat.display("+17705550109"))
        assertEquals("(770) 555-0109", PhoneFormat.display("7705550109"))
        assertEquals("+447700900123", PhoneFormat.display("+447700900123"))
        assertEquals("2010", PhoneFormat.display("2010"))
    }

    @Test fun e164() {
        assertEquals("+17705550109", PhoneFormat.e164("(770) 555-0109"))
        assertEquals("+17705550109", PhoneFormat.e164("1 770 555 0109"))
        assertEquals("+447700900123", PhoneFormat.e164("+44 7700 900123"))
        assertNull(PhoneFormat.e164("2010"))
        assertNull(PhoneFormat.e164("hello"))
    }

    @Test fun keyIgnoresFormatting() {
        assertEquals(PhoneFormat.key("+1 (770) 555-0109"), PhoneFormat.key("770.555.0109"))
        assertNull(PhoneFormat.key("2010"))
    }
}

class ParseTest {
    @Test fun conversation() {
        val c = Parse.conversation(JSONObject("""{"local":"+17705550100","remote":"+17705550109","message_group_uuid":null,
            "recipients":["+17705550109"],"unread":2,"last_message":{"id":"m1","direction":"in","text":"Hi",
            "has_media":true,"created_at":"2026-12-14T23:30:00+00:00"}}"""))
        assertEquals("+17705550100", c.local)
        assertNull(c.groupUuid)
        assertEquals(2, c.unread)
        assertFalse(c.last.outgoing)
        assertTrue(c.last.hasMedia)
        assertEquals(Instant.parse("2026-12-14T23:30:00Z"), c.last.createdAt)
    }

    @Test fun groupConversation() {
        val c = Parse.conversation(JSONObject("""{"local":"+17705550100","remote":"0b7c1f0e-1111-4222-8333-944455556666",
            "message_group_uuid":"0b7c1f0e-1111-4222-8333-944455556666","recipients":["+17705550101","+17705550102"],
            "unread":0,"last_message":{"id":"m2","direction":"out","text":"","has_media":false,"created_at":"2026-12-14T23:31:00+00:00"}}"""))
        assertEquals("0b7c1f0e-1111-4222-8333-944455556666", c.groupUuid)
        assertEquals(2, c.recipients.size)
        assertTrue(c.last.outgoing)
    }

    @Test fun messageWithPicture() {
        val m = Parse.message(JSONObject("""{"id":"m3","direction":"in","text":"","status":"success","source":"+17705550109",
            "created_at":"2026-12-14T23:32:00+00:00","media":[{"index":0,"name":"photo.jpg","mime_type":"image/jpeg",
            "path":"/api/softphone/v1/media/m3/0"}]}"""))
        assertEquals(1, m.media.size)
        assertEquals("/api/softphone/v1/media/m3/0", m.media[0].path)
        assertEquals("image/jpeg", m.media[0].mimeType)
    }
}
