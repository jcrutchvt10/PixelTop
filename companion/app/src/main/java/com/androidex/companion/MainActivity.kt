package com.androidex.companion

import android.Manifest
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat

class MainActivity : AppCompatActivity() {

    private lateinit var statusView: TextView
    private var showToken = false
    private val connectionListener: (Boolean) -> Unit = {
        runOnUiThread { refreshStatus() }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(48, 64, 48, 48)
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
            setPadding(0, 0, 0, 16)
        }
        val startButton = Button(this).apply { text = getString(R.string.action_start_bridge) }
        val stopButton = Button(this).apply { text = getString(R.string.action_stop_bridge) }
        val grantButton = Button(this).apply { text = getString(R.string.action_grant_notification_access) }
        val postNotifButton = Button(this).apply { text = getString(R.string.action_grant_post_notifications) }
        val usageAccessButton = Button(this).apply { text = getString(R.string.action_grant_usage_access) }
        val batteryButton = Button(this).apply { text = getString(R.string.action_battery_optimization) }
        val autoStartButton = Button(this).apply { text = getString(R.string.action_toggle_auto_start) }
        val hostUrlField = EditText(this).apply {
            hint = "Host URL (ws://127.0.0.1:18765)"
            setText(CompanionPrefs.hostUrl(this@MainActivity))
        }
        val tokenField = EditText(this).apply {
            hint = "Auth token (must match host; blank = off)"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            setText(CompanionPrefs.authToken(this@MainActivity))
        }
        val toggleTokenButton = Button(this).apply { text = getString(R.string.action_show_token) }
        val saveButton = Button(this).apply { text = getString(R.string.action_save_settings) }

        startButton.setOnClickListener { DexConnectionService.start(this); refreshStatus() }
        stopButton.setOnClickListener { DexConnectionService.stop(this); refreshStatus() }
        grantButton.setOnClickListener {
            openSettingsScreen(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
        }
        postNotifButton.setOnClickListener {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQ_POST_NOTIFICATIONS,
                )
            } else {
                Toast.makeText(this, "Notification posting is granted automatically below Android 13.", Toast.LENGTH_SHORT).show()
            }
        }
        usageAccessButton.setOnClickListener {
            openSettingsScreen(Settings.ACTION_USAGE_ACCESS_SETTINGS)
        }
        batteryButton.setOnClickListener {
            openSettingsScreen(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
        }
        autoStartButton.setOnClickListener {
            CompanionPrefs.setAutoStart(this, !CompanionPrefs.autoStart(this))
            refreshStatus()
        }
        toggleTokenButton.setOnClickListener {
            showToken = !showToken
            tokenField.inputType = if (showToken) {
                InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
            } else {
                InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            }
            tokenField.setSelection(tokenField.text.length)
            toggleTokenButton.text = getString(
                if (showToken) R.string.action_hide_token else R.string.action_show_token
            )
        }
        saveButton.setOnClickListener {
            val candidateUrl = hostUrlField.text.toString().trim().ifBlank { CompanionPrefs.DEFAULT_HOST_URL }
            if (!CompanionPrefs.isAllowedHostUrl(candidateUrl)) {
                Toast.makeText(
                    this,
                    "Cleartext ws:// is allowed only for 127.0.0.1/localhost; use wss:// for remote hosts.",
                    Toast.LENGTH_LONG,
                ).show()
                return@setOnClickListener
            }
            CompanionPrefs.setHostUrl(this, candidateUrl)
            CompanionPrefs.setAuthToken(this, tokenField.text.toString())
            DexConnectionService.reconnect(this)
            refreshStatus()
        }

        root.addView(title)
        root.addView(subtitle)
        root.addView(statusView)
        root.addView(startButton)
        root.addView(stopButton)
        root.addView(grantButton)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            root.addView(postNotifButton)
        }
        root.addView(usageAccessButton)
        root.addView(batteryButton)
        root.addView(autoStartButton)
        root.addView(hostUrlField)
        root.addView(tokenField)
        root.addView(toggleTokenButton)
        root.addView(saveButton)

        val scroll = ScrollView(this).apply {
            isFillViewport = true
            addView(root)
        }
        setContentView(scroll)

        if (CompanionPrefs.autoStart(this)) {
            DexConnectionService.start(this)
        }
    }

    override fun onStart() {
        super.onStart()
        DexConnectionService.addConnectionListener(connectionListener)
        refreshStatus()
    }

    override fun onStop() {
        DexConnectionService.removeConnectionListener(connectionListener)
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        refreshStatus()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_POST_NOTIFICATIONS) {
            refreshStatus()
        }
    }

    private fun openSettingsScreen(action: String) {
        try {
            startActivity(Intent(action))
        } catch (_: Exception) {
            Toast.makeText(this, "Settings screen unavailable on this device.", Toast.LENGTH_SHORT).show()
        }
    }

    private fun refreshStatus() {
        val listenerEnabled = notificationListenerEnabled()
        val postGranted = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        statusView.text = getString(
            R.string.status_line,
            getString(if (DexConnectionService.isConnected()) R.string.status_yes else R.string.status_no),
            getString(if (listenerEnabled) R.string.status_granted else R.string.status_not_granted),
            CompanionPrefs.autoStart(this).toString(),
            CompanionPrefs.hostUrl(this),
            getString(if (postGranted) R.string.status_granted else R.string.status_not_granted),
        )
    }

    private fun notificationListenerEnabled(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                manager.isNotificationListenerAccessGranted(
                    ComponentName(this, DexNotificationListenerService::class.java)
                )
            } else {
                val enabled = Settings.Secure.getString(contentResolver, "enabled_notification_listeners") ?: return false
                enabled.contains(packageName)
            }
        } catch (_: Exception) {
            val enabled = Settings.Secure.getString(contentResolver, "enabled_notification_listeners") ?: return false
            enabled.contains(packageName)
        }
    }

    companion object {
        private const val REQ_POST_NOTIFICATIONS = 101
    }
}
