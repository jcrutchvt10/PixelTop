package com.androidex.companion

import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import android.view.Gravity
import android.widget.Button
import android.widget.EditText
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
            text = getString(R.string.app_name)
            textSize = 22f
        }
        val subtitle = TextView(this).apply {
            text = getString(R.string.subtitle)
            textSize = 14f
            setPadding(0, 16, 0, 32)
        }
        statusView = TextView(this).apply {
            textSize = 14f
        }
        val startButton = Button(this).apply { text = getString(R.string.action_start_bridge) }
        val stopButton = Button(this).apply { text = getString(R.string.action_stop_bridge) }
        val grantButton = Button(this).apply { text = getString(R.string.action_grant_notification_access) }
        val autoStartButton = Button(this).apply { text = getString(R.string.action_toggle_auto_start) }
        val hostUrlField = EditText(this).apply {
            hint = "Host URL (ws://127.0.0.1:18765)"
            setText(CompanionPrefs.hostUrl(this@MainActivity))
        }
        val tokenField = EditText(this).apply {
            hint = "Auth token (must match host; blank = off)"
            setText(CompanionPrefs.authToken(this@MainActivity))
        }
        val saveButton = Button(this).apply { text = "Save connection settings" }

        startButton.setOnClickListener { DexConnectionService.start(this); refreshStatus() }
        stopButton.setOnClickListener { DexConnectionService.stop(this); refreshStatus() }
        grantButton.setOnClickListener {
            startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
        }
        autoStartButton.setOnClickListener {
            CompanionPrefs.setAutoStart(this, !CompanionPrefs.autoStart(this))
            refreshStatus()
        }
        saveButton.setOnClickListener {
            CompanionPrefs.setHostUrl(this, hostUrlField.text.toString().trim().ifBlank { CompanionPrefs.DEFAULT_HOST_URL })
            CompanionPrefs.setAuthToken(this, tokenField.text.toString())
            // Reconnect so the new URL/token take effect immediately.
            DexConnectionService.stop(this)
            DexConnectionService.start(this)
            refreshStatus()
        }

        root.addView(title)
        root.addView(subtitle)
        root.addView(statusView)
        root.addView(startButton)
        root.addView(stopButton)
        root.addView(grantButton)
        root.addView(autoStartButton)
        root.addView(hostUrlField)
        root.addView(tokenField)
        root.addView(saveButton)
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
        statusView.text = getString(
            R.string.status_line,
            getString(if (DexConnectionService.isConnected()) R.string.status_yes else R.string.status_no),
            getString(if (listenerEnabled) R.string.status_granted else R.string.status_not_granted),
            CompanionPrefs.autoStart(this).toString(),
            CompanionPrefs.hostUrl(this),
        )
    }

    private fun notificationListenerEnabled(): Boolean {
        val enabled = Settings.Secure.getString(contentResolver, "enabled_notification_listeners") ?: return false
        return enabled.contains(packageName)
    }
}
