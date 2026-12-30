package com.tomologaming.ecosys

import android.nfc.cardemulation.HostApduService
import android.os.Bundle

/**
 * Host Card Emulation endpoint for Android-to-Android (and Android-to-iOS /
 * Android-to-Windows reader) NFC pairing and transfer triggers.
 *
 * The service holds no state of its own. [NfcPairingCoordinator] decides
 * whether a SELECT/EXCHANGE is answered, based on the foreground activity,
 * the explicitly armed NFC mode and the active pairing SAS. While disarmed the
 * service answers 6A82 and discloses no token.
 */
class EcosysHceService : HostApduService() {
    override fun processCommandApdu(commandApdu: ByteArray?, extras: Bundle?): ByteArray {
        if (commandApdu == null) return NfcApdu.statusWord(NfcApdu.SW_WRONG_DATA)
        return NfcPairingCoordinator.processHceCommand(commandApdu)
    }

    override fun onDeactivated(reason: Int) {
        // One-shot exchange: no background continuation.
    }
}
