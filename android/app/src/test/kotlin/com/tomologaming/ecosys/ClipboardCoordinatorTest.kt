package com.tomologaming.ecosys

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ClipboardCoordinatorTest {

    private class Harness(allowed: Set<String> = setOf("noise-peer")) {
        var canSend = true
        var sendStateResult = true
        var sendSetResult = true
        val states = mutableListOf<Pair<Boolean, Int>>()
        val sets = mutableListOf<ClipboardUpdate>()
        val applied = mutableListOf<String>()
        var persisted: Set<String>? = null
        var changes = 0

        val coordinator = ClipboardCoordinator(
            allowedPeers = allowed,
            canSend = { canSend },
            sendState = { enabled, maxChars ->
                states.add(enabled to maxChars)
                sendStateResult
            },
            sendSet = { update ->
                sets.add(update)
                sendSetResult
            },
            applyRemote = { applied.add(it) },
            persistAllowed = { persisted = it },
            onChanged = { changes++ }
        )
    }

    @Test
    fun `allowlisted peer receives state only after authenticated peer and ready channel`() {
        val h = Harness()
        h.canSend = false
        h.coordinator.onPeerAuthenticated("noise-peer")
        assertTrue(h.states.isEmpty())
        assertFalse(h.coordinator.snapshot().canEnable)

        val fresh = Harness()
        fresh.coordinator.onPeerAuthenticated("noise-peer")
        assertEquals(listOf(true to ClipboardSync.MAX_CHARS), fresh.states)
        assertTrue(fresh.coordinator.snapshot().sharingEnabled)
        assertTrue(fresh.coordinator.snapshot().canEnable)
    }

    @Test
    fun `unknown peer sends no state and can be allowed explicitly`() {
        val h = Harness(allowed = emptySet())
        h.coordinator.onPeerAuthenticated("noise-new")
        assertTrue(h.states.isEmpty())
        assertFalse(h.coordinator.snapshot().sharingEnabled)
        assertFalse(h.coordinator.snapshot().canSendNow)

        assertEquals(true, h.coordinator.toggleSharing())
        assertEquals(setOf("noise-new"), h.persisted)
        assertEquals(listOf(true to ClipboardSync.MAX_CHARS), h.states)
        assertTrue(h.coordinator.snapshot().sharingEnabled)

        assertEquals(false, h.coordinator.toggleSharing())
        assertEquals(emptySet<String>(), h.persisted)
        assertEquals(listOf(true to ClipboardSync.MAX_CHARS, false to ClipboardSync.MAX_CHARS), h.states)
        assertFalse(h.coordinator.snapshot().sharingEnabled)
    }

    @Test
    fun `toggle requires an authenticated peer and ready channel`() {
        val h = Harness()
        assertNull(h.coordinator.toggleSharing())
        h.coordinator.onPeerAuthenticated("noise-peer")
        h.canSend = false
        assertNull(h.coordinator.toggleSharing())
        assertTrue(h.persisted == null)
    }

    @Test
    fun `auto send waits for remote consent and then sends each new value once`() {
        val h = Harness()
        h.coordinator.onPeerAuthenticated("noise-peer")
        assertEquals(ClipboardSendResult.WAITING_FOR_PEER, h.coordinator.pollLocalClipboard("hallo"))
        assertTrue(h.sets.isEmpty())

        h.coordinator.onRemoteState(true, ClipboardSync.MAX_CHARS)
        assertEquals(ClipboardSendResult.SENT, h.coordinator.pollLocalClipboard("hallo"))
        assertEquals(listOf("hallo"), h.sets.map { it.text })
        assertEquals(ClipboardSendResult.IGNORED, h.coordinator.pollLocalClipboard("hallo"))
        assertEquals(1, h.sets.size)
        assertEquals(ClipboardSendResult.SENT, h.coordinator.pollLocalClipboard("welt"))
        assertEquals(2, h.sets.size)
    }

    @Test
    fun `remote state disables sending`() {
        val h = Harness()
        h.coordinator.onPeerAuthenticated("noise-peer")
        h.coordinator.onRemoteState(true, ClipboardSync.MAX_CHARS)
        h.coordinator.onRemoteState(false, ClipboardSync.MAX_CHARS)
        assertEquals(ClipboardSendResult.WAITING_FOR_PEER, h.coordinator.pollLocalClipboard("hallo"))
        assertTrue(h.sets.isEmpty())
        assertFalse(h.coordinator.snapshot().canSendNow)
    }

    @Test
    fun `incoming set needs peer consent, valid fields and supported format`() {
        val h = Harness()
        h.coordinator.onPeerAuthenticated("noise-peer")
        val update = ClipboardSync.create("von windows")!!

        assertNull(h.coordinator.onRemoteSet("text/html", update.text, update.hash, update.bytes))
        assertNull(h.coordinator.onRemoteSet(ClipboardSync.FORMAT, update.text, "sha256:0000000000000000", update.bytes))
        assertNull(h.coordinator.onRemoteSet(ClipboardSync.FORMAT, update.text, update.hash, update.bytes + 1))
        assertTrue(h.applied.isEmpty())

        assertNotNull(h.coordinator.onRemoteSet(ClipboardSync.FORMAT, update.text, update.hash, update.bytes))
        assertEquals(listOf("von windows"), h.applied)
        h.coordinator.onRemoteState(true, ClipboardSync.MAX_CHARS)
        assertEquals(ClipboardSendResult.IGNORED, h.coordinator.pollLocalClipboard("von windows"))
    }

    @Test
    fun `incoming set from a peer without consent is ignored`() {
        val h = Harness(allowed = emptySet())
        h.coordinator.onPeerAuthenticated("noise-peer")
        val update = ClipboardSync.create("geheim")!!
        assertNull(h.coordinator.onRemoteSet(ClipboardSync.FORMAT, update.text, update.hash, update.bytes))
        assertTrue(h.applied.isEmpty())
    }

    @Test
    fun `send now pushes unchanged and remote applied values but still requires remote consent`() {
        val h = Harness()
        h.coordinator.onPeerAuthenticated("noise-peer")
        assertEquals(ClipboardSendResult.WAITING_FOR_PEER, h.coordinator.sendNow("hallo"))
        h.coordinator.onRemoteState(true, ClipboardSync.MAX_CHARS)
        assertEquals(ClipboardSendResult.SENT, h.coordinator.sendNow("hallo"))
        assertEquals(ClipboardSendResult.SENT, h.coordinator.sendNow("hallo"))
        assertEquals(2, h.sets.size)

        val remote = ClipboardSync.create("remote")!!
        assertNotNull(h.coordinator.onRemoteSet(ClipboardSync.FORMAT, remote.text, remote.hash, remote.bytes))
        assertEquals(ClipboardSendResult.SENT, h.coordinator.sendNow("remote"))
        assertEquals("remote", h.sets.last().text)
    }

    @Test
    fun `failed send can be retried and oversized or empty text is rejected`() {
        val h = Harness()
        h.coordinator.onPeerAuthenticated("noise-peer")
        h.coordinator.onRemoteState(true, ClipboardSync.MAX_CHARS)
        h.sendSetResult = false
        assertEquals(ClipboardSendResult.SEND_FAILED, h.coordinator.pollLocalClipboard("hallo"))
        h.sendSetResult = true
        assertEquals(ClipboardSendResult.SENT, h.coordinator.pollLocalClipboard("hallo"))

        assertEquals(ClipboardSendResult.IGNORED, h.coordinator.pollLocalClipboard(""))
        assertEquals(ClipboardSendResult.IGNORED, h.coordinator.pollLocalClipboard(null))
    }

    @Test
    fun `remote character limit is enforced`() {
        val h = Harness()
        h.coordinator.onPeerAuthenticated("noise-peer")
        h.coordinator.onRemoteState(true, 4)
        assertEquals(ClipboardSendResult.TOO_LARGE, h.coordinator.pollLocalClipboard("hallo"))
        assertEquals(ClipboardSendResult.SENT, h.coordinator.pollLocalClipboard("hallo".take(4)))
    }

    @Test
    fun `session end clears remote state and ignores late messages`() {
        val h = Harness()
        h.coordinator.onPeerAuthenticated("noise-peer")
        h.coordinator.onRemoteState(true, ClipboardSync.MAX_CHARS)
        assertTrue(h.coordinator.snapshot().remoteEnabled)

        h.coordinator.onSessionEnded()
        val snap = h.coordinator.snapshot()
        assertNull(snap.peerId)
        assertFalse(snap.sessionReady)
        assertFalse(snap.remoteEnabled)
        assertFalse(snap.sharingEnabled)
        assertEquals(ClipboardSendResult.NOT_READY, h.coordinator.pollLocalClipboard("hallo"))
        val update = ClipboardSync.create("spät")!!
        assertNull(h.coordinator.onRemoteSet(ClipboardSync.FORMAT, update.text, update.hash, update.bytes))
        assertTrue(h.applied.isEmpty())
    }

    @Test
    fun `peer allowlist survives session end`() {
        val h = Harness()
        h.coordinator.onPeerAuthenticated("noise-peer")
        h.coordinator.onSessionEnded()
        h.states.clear()
        h.coordinator.onPeerAuthenticated("noise-peer")
        assertEquals(listOf(true to ClipboardSync.MAX_CHARS), h.states)
        assertTrue(h.coordinator.snapshot().sharingEnabled)
    }
}
