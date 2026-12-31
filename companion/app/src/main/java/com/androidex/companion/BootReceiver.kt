package com.androidex.companion

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED && CompanionPrefs.autoStart(context)) {
            try {
                DexConnectionService.start(context)
            } catch (e: Exception) {
                Log.w("BootReceiver", "Could not start foreground service on boot: ${e.message}")
            }
        }
    }
}
