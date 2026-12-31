package com.androidex.companion

import org.json.JSONArray
import org.json.JSONObject

/**
 * The host/companion wire protocol, versioned once.
 *
 * The prose lives in `docs/PROTOCOL.md`; the machine-checkable contract lives
 * in `protocol/fixtures/`. Both `app/src/test/.../ProtocolContractTest.kt` and
 * `host/test/protocol_contract_test.dart` replay the same fixtures, so bumping
 * [VERSION] on one side without the other fails CI on both sides.
 */
object Protocol {

    /** Protocol revision. Integer, bumped on any breaking frame change. */
    const val VERSION = 2

    /**
     * Capabilities advertised in `companion.hello`.
     *
     * The host keeps the same list in `host/lib/src/protocol.dart`; the
     * contract test asserts they are identical.
     */
    val CAPABILITIES: List<String> =
        listOf("notifications", "volume", "ping", "media", "state", "shell-rpc", "clipboard")

    /**
     * The first frame sent after the socket opens.
     *
     * Takes the device facts as arguments rather than reading [android.os.Build]
     * so a plain JVM unit test can build the frame without the Android runtime.
     */
    fun hello(device: String, android: Int, token: String? = null): JSONObject =
        JSONObject()
            .put("type", "companion.hello")
            .put("version", VERSION)
            .put("device", device)
            .put("android", android)
            .put("capabilities", JSONArray(CAPABILITIES))
            .also { frame -> if (!token.isNullOrBlank()) frame.put("token", token) }

    /** Latest foreground package on one display (UsageStats-based). */
    fun displayFocus(packageName: String, displayId: Int, timestamp: Long): JSONObject =
        JSONObject()
            .put("type", "display.focus")
            .put("version", VERSION)
            .put("package", packageName)
            .put("display_id", displayId)
            .put("timestamp", timestamp)
}
