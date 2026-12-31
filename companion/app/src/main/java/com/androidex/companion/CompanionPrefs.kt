package com.androidex.companion

import android.content.Context
import java.net.URI

object CompanionPrefs {
    private const val FILE = "android_desktop_companion"
    private const val KEY_AUTO_START = "auto_start"
    private const val KEY_HOST_URL = "host_url"
    private const val KEY_AUTH_TOKEN = "auth_token"

    /**
     * Cleartext `ws://` is restricted to `127.0.0.1` / `localhost` (adb reverse
     * tunnel) by network_security_config.xml; remote hosts must use `wss://`.
     */
    fun isAllowedHostUrl(url: String): Boolean {
        val trimmed = url.trim()
        if (trimmed.isEmpty()) return false
        return try {
            val uri = URI(trimmed)
            val scheme = uri.scheme?.lowercase() ?: return false
            val host = uri.host?.lowercase() ?: return false
            when (scheme) {
                "wss" -> host.isNotEmpty()
                "ws" -> host == "127.0.0.1" || host == "localhost"
                else -> false
            }
        } catch (_: Exception) {
            false
        }
    }

    fun autoStart(context: Context): Boolean =
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            .getBoolean(KEY_AUTO_START, false)

    fun setAutoStart(context: Context, enabled: Boolean) {
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_AUTO_START, enabled)
            .apply()
    }

    fun hostUrl(context: Context): String =
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            .getString(KEY_HOST_URL, DEFAULT_HOST_URL) ?: DEFAULT_HOST_URL

    fun setHostUrl(context: Context, url: String) {
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_HOST_URL, url)
            .apply()
    }

    fun authToken(context: Context): String =
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            .getString(KEY_AUTH_TOKEN, "") ?: ""

    fun setAuthToken(context: Context, token: String) {
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_AUTH_TOKEN, token.trim())
            .apply()
    }

    const val DEFAULT_HOST_URL = "ws://127.0.0.1:18765"
}
