package com.tomologaming.ecosys

/**
 * Process-local throttle for repeated pairing attempts. The Bluetooth address
 * is only a throttle key, never an authenticated identity or trust pin.
 *
 * Allows five attempts per peer per ten minutes and bounds the peer table to
 * prevent arbitrary transport identifiers from causing unbounded memory use.
 */
internal object PairingAttemptLimiter {
    private const val MAX_ATTEMPTS = 5
    private const val WINDOW_MS = 10 * 60 * 1000L
    private const val MAX_PEERS = 256
    private val attempts = LinkedHashMap<String, MutableList<Long>>()

    @Synchronized
    fun tryAcquire(peerId: String, nowMs: Long = System.nanoTime() / 1_000_000L): Boolean {
        val key = peerId.trim().lowercase()
        if (key.isEmpty()) return false

        val cutoff = nowMs - WINDOW_MS
        val iterator = attempts.entries.iterator()
        while (iterator.hasNext()) {
            val entry = iterator.next()
            entry.value.removeAll { it <= cutoff }
            if (entry.value.isEmpty()) iterator.remove()
        }

        if (!attempts.containsKey(key) && attempts.size >= MAX_PEERS) return false
        val recent = attempts[key] ?: mutableListOf<Long>().also { attempts[key] = it }
        if (recent.size >= MAX_ATTEMPTS) return false
        recent.add(nowMs)
        return true
    }
}
