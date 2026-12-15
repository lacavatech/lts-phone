package com.lacavatech.softphone

import com.lacavatech.softphone.features.FeatureApi
import com.lacavatech.softphone.features.FeatureParse
import com.lacavatech.softphone.features.ForwardType
import com.lacavatech.softphone.features.Presence
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Shapes from the module's API; numbers are made up (555). */
class FeaturesTest {
    @Test fun calls() {
        val (calls, more) = FeatureParse.calls(JSONObject("""{"calls":[
            {"id":"c1","direction":"in","result":"missed","name":"Pat","number":"+17705550109","started_at":"2026-12-14T20:00:00+00:00","duration":0,"via":{"type":"ring_group","name":"Sales"}},
            {"id":"c2","direction":"out","result":"answered","name":null,"number":"2011","started_at":"2026-12-14T19:00:00+00:00","duration":75,"via":null}],
            "has_more":true}"""))
        assertTrue(more)
        assertTrue(calls[0].missed)
        assertEquals("Sales", calls[0].viaName)
        assertFalse(calls[1].missed)
        assertNull(calls[1].name)
        assertEquals(75, calls[1].duration)
    }

    @Test fun voicemails() {
        val list = FeatureParse.voicemails(JSONObject("""{"mailbox":"2010","messages":[
            {"id":"v1","caller_name":"","caller_number":"+17705550109","received_at":"2026-12-14T20:00:00+00:00","duration":12,"heard":false,"transcription":null}]}"""))
        assertEquals("+17705550109", list[0].caller)
        assertFalse(list[0].heard)
        assertNull(list[0].transcription)
    }

    @Test fun callSettings() {
        val s = FeatureParse.callSettings(JSONObject("""{"do_not_disturb":{"enabled":true,"allowed":true},
            "forwarding":{"all":{"enabled":true,"destination":"+17705550109","allowed":true},"busy":{"enabled":false,"destination":null,"allowed":false}}}"""))
        assertTrue(s.dnd)
        assertEquals("+17705550109", s.forwardingAllTo)
        assertNull(s.forward(ForwardType.Busy).destination)
        assertFalse(s.forward(ForwardType.NotRegistered).allowed)
    }

    @Test fun presence() {
        assertEquals(mapOf("2011" to Presence.Busy, "2012" to Presence.Dnd),
            FeatureParse.presence(JSONObject("""{"states":{"2011":"busy","2012":"dnd","2013":"weird"}}""")))
        assertNull(FeatureParse.presence(JSONObject("""{"states":null}""")))
    }

    @Test fun forwardingDestination() {
        assertEquals("+17705550109", FeatureApi.dialableDestination("+1 (770) 555-0109"))
        assertEquals("2011", FeatureApi.dialableDestination("2011"))
        assertNull(FeatureApi.dialableDestination("1"))
        assertNull(FeatureApi.dialableDestination("call me"))
        assertNull(FeatureApi.dialableDestination("1+2"))
    }
}
