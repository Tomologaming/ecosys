package com.tomologaming.ecosys

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.Toast

/**
 * Share-sheet entry "Mit NFC senden".
 *
 * It shows no UI and performs no transfer itself: it forwards the shared file
 * URI to MainActivity, which arms NFC only after the user explicitly starts
 * the action (and only once a secure Noise session exists). The transfer
 * starts after the NFC tap and then uses the existing encrypted transport.
 */
class NfcShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val uri = firstSharedUri(intent)
        if (uri == null) {
            Toast.makeText(this, "Keine Datei zum Senden gefunden.", Toast.LENGTH_SHORT).show()
            finish()
            return
        }
        val target = Intent(this, MainActivity::class.java).apply {
            action = MainActivity.ACTION_NFC_SEND
            putExtra(MainActivity.EXTRA_NFC_SEND_URI, uri.toString())
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        runCatching { startActivity(target) }
            .onFailure { Toast.makeText(this, "Ecosys konnte nicht geöffnet werden.", Toast.LENGTH_SHORT).show() }
        finish()
    }

    private fun firstSharedUri(intent: Intent?): Uri? {
        if (intent == null) return null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)?.let { return it }
        } else {
            @Suppress("DEPRECATION")
            (intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))?.let { return it }
        }
        val clip = intent.clipData ?: return null
        for (index in 0 until clip.itemCount) {
            clip.getItemAt(index)?.uri?.let { return it }
        }
        return null
    }
}
