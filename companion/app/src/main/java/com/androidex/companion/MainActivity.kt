package com.androidex.companion

import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity

class MainActivity : AppCompatActivity() {

    private lateinit var statusView: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(48, 96, 48, 48)
        }

        val title = TextView(this).apply {
            text = "Android Desktop Companion"
            textSize = 22f
        }
        val subtitle = TextView(this).apply {
            text = "Bridges notifications, media and volume to the Android Desktop host over a local WebSocket (adb reverse tcp:18765)."
            textSize = 14f
            setPadding(0, 16, 0, 32)
        }
        statusView = TextView(this).apply {
            text = "Status: unknown"
            textSize = 14f
        }
        val startButton = Button(this).apply { text = "Start bridge" }
        val stopButton = Button(this).apply { text = "Stop bridge" }
        val grantButton = Button(this).apply { text = "Grant notification access" }
        val autoStartButton = Button(this).apply { text = "Toggle auto-start on boot" }

        startButton.setOnClickListener { DexConnectionService.start(this); refreshStatus() }
        stopButton.setOnClickListener { DexConnectionService.stop(this); refreshStatus() }
        grantButton.setOnClickListener {
            startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        }
        autoStartButton.setOnClickListener {
            CompanionPrefs.setAutoStart(this, !CompanionPrefs.autoStart(this))
            refreshStatus()
        }

        root.addView(title)
        root.addView(subtitle)
        root.addView(statusView)
        root.addView(startButton)
        root.addView(stopButton)
        root.addView(grantButton)
        root.addView(autoStartButton)
        setContentView(root)

        if (CompanionPrefs.autoStart(this)) {
            DexConnectionService.start(this)
        }
    }

    override fun onResume() {
        super.onResume()
        refreshStatus()
    }

    private fun refreshStatus() {
        val listenerEnabled = notificationListenerEnabled()
        statusView.text = buildString {
            append("Connected: ")
            append(if (DexConnectionService.isConnected()) "yes" else "no")
            append('\n')
            append("Notification access: ")
            append(if (listenerEnabled) "granted" else "not granted")
            append('\n')
            append("Auto-start on boot: ")
            append(CompanionPrefs.autoStart(this@MainActivity))
            append('\n')
            append("Host URL: ")
            append(CompanionPrefs.hostUrl(this@MainActivity))
        }
    }

    private fun notificationListenerEnabled(): Boolean {
        val enabled = Settings.Secure.getString(contentResolver, "enabled_notification_listeners") ?: return false
        return enabled.contains(packageName)
    }
}
