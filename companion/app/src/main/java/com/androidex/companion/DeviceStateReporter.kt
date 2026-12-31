package com.androidex.companion

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.ContextCompat
import org.json.JSONArray
import org.json.JSONObject

class DeviceStateReporter(private val context: Context, private val send: (JSONObject) -> Boolean) {
    private val handler = Handler(Looper.getMainLooper())
    private var registered = false
    private var torchRegistered = false
    @Volatile
    private var torchEnabled = false

    private val ticker = object : Runnable {
        override fun run() {
            sendAll()
            handler.postDelayed(this, 15_000L)
        }
    }

    private val debouncedStateRunnable = Runnable { sendStatesAndBattery() }
    private val debouncedVolumeRunnable = Runnable { sendVolumeUpdate() }

    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_BATTERY_CHANGED) {
                scheduleStatesAndBattery()
            }
        }
    }

    private val volumeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == VOLUME_CHANGED_ACTION) {
                handler.removeCallbacks(debouncedVolumeRunnable)
                handler.postDelayed(debouncedVolumeRunnable, 150L)
            }
        }
    }

    private val torchCallback = object : CameraManager.TorchCallback() {
        override fun onTorchModeChanged(cameraId: String, enabled: Boolean) {
            if (torchEnabled != enabled) {
                torchEnabled = enabled
                scheduleStatesAndBattery()
            }
        }
    }

    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) { scheduleStatesAndBattery() }
        override fun onLost(network: Network) { scheduleStatesAndBattery() }
        override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) { scheduleStatesAndBattery() }
    }

    private fun scheduleStatesAndBattery() {
        handler.removeCallbacks(debouncedStateRunnable)
        handler.postDelayed(debouncedStateRunnable, 500L)
    }

    fun start() {
        if (!registered) {
            ContextCompat.registerReceiver(
                context,
                batteryReceiver,
                IntentFilter(Intent.ACTION_BATTERY_CHANGED),
                ContextCompat.RECEIVER_EXPORTED,
            )
            ContextCompat.registerReceiver(
                context,
                volumeReceiver,
                IntentFilter(VOLUME_CHANGED_ACTION),
                ContextCompat.RECEIVER_EXPORTED,
            )
            try {
                val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                val request = NetworkRequest.Builder().build()
                connectivity.registerNetworkCallback(request, networkCallback)
            } catch (_: Exception) {
                // Connectivity updates will still be covered by periodic ticker.
            }
            try {
                val cameraManager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
                cameraManager.registerTorchCallback(torchCallback, handler)
                torchRegistered = true
            } catch (_: Exception) {}
            registered = true
        }
        handler.removeCallbacks(ticker)
        sendAll()
        handler.postDelayed(ticker, 15_000L)
    }

    fun stop() {
        handler.removeCallbacks(ticker)
        handler.removeCallbacks(debouncedStateRunnable)
        handler.removeCallbacks(debouncedVolumeRunnable)
        if (registered) {
            try { context.unregisterReceiver(batteryReceiver) } catch (_: IllegalArgumentException) {}
            try { context.unregisterReceiver(volumeReceiver) } catch (_: IllegalArgumentException) {}
            try {
                val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                connectivity.unregisterNetworkCallback(networkCallback)
            } catch (_: Exception) {}
            if (torchRegistered) {
                try {
                    val cameraManager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
                    cameraManager.unregisterTorchCallback(torchCallback)
                } catch (_: Exception) {}
                torchRegistered = false
            }
            registered = false
        }
    }

    fun sendAll() {
        val battery = batteryIntent()
        val states = statesJson()
        if (battery != null) {
            sendBatterySmall(battery, states)
            sendBatteryUpdate(battery, states)
        }
        sendVolumeUpdate()
        sendPermissions()
    }

    private fun sendStatesAndBattery() {
        val battery = batteryIntent()
        if (battery != null) {
            sendBatteryUpdate(battery, statesJson())
        }
        sendVolumeUpdate()
    }

    private fun batteryIntent(): Intent? =
        context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))

    private fun sendBatterySmall(battery: Intent, states: JSONObject) {
        val level = battery.getIntExtra("level", 0)
        val scale = battery.getIntExtra("scale", 100).coerceAtLeast(1)
        val status = battery.getIntExtra("status", 0)
        val plugged = battery.getIntExtra("plugged", 0)
        val saver = batterySaverEnabled()
        val message = JSONObject()
            .put("type", "battery_small")
            .put("percentage", (level * 100L / scale).toInt())
            .put("charging", status == 2 || status == 5)
            .put("plugged", plugged)
            .put("battery_saver", saver)
            .put("states", states)
        send(message)
    }

    private fun sendBatteryUpdate(battery: Intent, states: JSONObject) {
        val level = battery.getIntExtra("level", 0)
        val scale = battery.getIntExtra("scale", 100).coerceAtLeast(1)
        val status = battery.getIntExtra("status", 0)
        val plugged = battery.getIntExtra("plugged", 0)
        val voltage = battery.getIntExtra("voltage", 0) / 1000.0
        val temp = battery.getIntExtra("temperature", 0) / 10.0
        val health = healthName(battery.getIntExtra("health", 0))
        val technology = battery.getStringExtra("technology") ?: "unknown"

        val message = JSONObject()
            .put("type", "battery_update")
            .put("battery", JSONObject()
                .put("percentage", (level * 100L / scale).toInt())
                .put("charging", status == 2 || status == 5)
                .put("plugged", plugged)
                .put("voltage", voltage)
                .put("temperature", temp)
                .put("current_ma", batteryCurrentMa())
                .put("health", health)
                .put("technology", technology)
                .put("plug_type", plugTypeName(plugged))
                .put("battery_saver", batterySaverEnabled()))
            .put("states", states)
        send(message)
    }

    private fun batteryCurrentMa(): Int {
        return try {
            val manager = context.getSystemService(Context.BATTERY_SERVICE) as android.os.BatteryManager
            // BATTERY_PROPERTY_CURRENT_NOW is reported in microamps.
            val microamps = manager.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CURRENT_NOW)
            if (microamps == Int.MIN_VALUE) 0 else microamps / 1000
        } catch (_: Exception) {
            0
        }
    }

    private fun batterySaverEnabled(): Boolean {
        return try {
            Settings.Global.getInt(context.contentResolver, "low_power", 0) == 1
        } catch (_: Exception) {
            false
        }
    }

    private fun statesJson(): JSONObject {
        val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val activeNetwork = connectivity.activeNetwork
        val capabilities = activeNetwork?.let { connectivity.getNetworkCapabilities(it) }
        val wifiEnabled = capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        val mobileData = capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true
        val wifiName = readWifiName(capabilities)
        val (bluetoothEnabled, bluetoothName) = readBluetooth()
        val airplane = try {
            Settings.Global.getInt(context.contentResolver, Settings.Global.AIRPLANE_MODE_ON, 0) == 1
        } catch (_: Exception) {
            false
        }
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val mute = audio.ringerMode == AudioManager.RINGER_MODE_SILENT
        val rotationLock = try {
            Settings.System.getInt(context.contentResolver, Settings.System.ACCELEROMETER_ROTATION, 1) == 0
        } catch (_: Exception) {
            false
        }
        val location = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && try {
            (context.getSystemService(Context.LOCATION_SERVICE) as android.location.LocationManager).isLocationEnabled
        } catch (_: Exception) {
            false
        }

        return JSONObject()
            .put("wifi", wifiEnabled)
            .put("wifi_name", wifiName)
            .put("bluetooth", bluetoothEnabled)
            .put("bluetooth_name", bluetoothName)
            .put("mobile_data", mobileData)
            .put("airplane_mode", airplane)
            .put("mute", mute)
            .put("rotation_lock", rotationLock)
            .put("location", location)
            .put("torch", torchEnabled)
    }

    private fun readWifiName(capabilities: NetworkCapabilities?): String {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val info = capabilities?.transportInfo as? android.net.wifi.WifiInfo
                val ssid = info?.ssid?.trim('"')?.takeIf { it != "<unknown ssid>" && it.isNotBlank() }
                if (ssid != null) return ssid
            }
            @Suppress("DEPRECATION")
            val manager = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as android.net.wifi.WifiManager
            @Suppress("DEPRECATION")
            manager.connectionInfo?.ssid?.trim('"')?.takeIf { it != "<unknown ssid>" && it.isNotBlank() } ?: ""
        } catch (_: Exception) {
            ""
        }
    }

    private fun readBluetooth(): Pair<Boolean, String> {
        return try {
            val adapter = android.bluetooth.BluetoothAdapter.getDefaultAdapter()
            if (adapter == null) {
                false to ""
            } else {
                val enabled = adapter.isEnabled
                val name = if (enabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    if (context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED) adapter.name ?: "" else ""
                } else if (enabled) {
                    @Suppress("DEPRECATION")
                    adapter.name ?: ""
                } else {
                    ""
                }
                enabled to name
            }
        } catch (_: Exception) {
            false to ""
        }
    }

    private fun sendVolumeUpdate() {
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val streams = listOf(
            "music" to AudioManager.STREAM_MUSIC,
            "ring" to AudioManager.STREAM_RING,
            "notification" to AudioManager.STREAM_NOTIFICATION,
            "alarm" to AudioManager.STREAM_ALARM,
        )
        val json = JSONArray()
        for ((name, stream) in streams) {
            val current = audio.getStreamVolume(stream)
            val max = audio.getStreamMaxVolume(stream)
            json.put(JSONObject()
                .put("stream_name", name)
                .put("current", current)
                .put("max", max)
                .put("available", true))
        }
        send(JSONObject().put("type", "volume_update").put("streams", json))
    }

    private fun sendPermissions() {
        val notificationAccess = notificationListenerEnabled()
        val postNotifications = Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        val data = JSONObject()
            .put("BIND_NOTIFICATION_LISTENER_SERVICE", notificationAccess)
            .put("POST_NOTIFICATIONS", postNotifications)
        val missingCritical = !notificationAccess
        val level = if (!missingCritical) "success" else "warning"
        val message = if (!missingCritical) {
            "All required companion permissions are granted."
        } else {
            "Notification access is not granted. Media and notifications will be limited."
        }
        send(JSONObject()
            .put("type", "companion.permissions")
            .put("level", level)
            .put("message", message)
            .put("timestamp", System.currentTimeMillis())
            .put("data", data))
    }

    private fun notificationListenerEnabled(): Boolean {
        return try {
            // isNotificationListenerAccessGranted landed in API 27 (O_MR1); minSdk is 26,
            // so API 26 falls through to the settings string the platform itself reads.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
                manager.isNotificationListenerAccessGranted(
                    android.content.ComponentName(context, DexNotificationListenerService::class.java)
                )
            } else {
                enabledNotificationListeners()
            }
        } catch (_: Exception) {
            // Some OEM builds throw from the manager; the setting is the ground truth.
            enabledNotificationListeners()
        }
    }

    private fun enabledNotificationListeners(): Boolean {
        val enabled = Settings.Secure.getString(
            context.contentResolver,
            "enabled_notification_listeners",
        ) ?: return false
        return enabled.contains(context.packageName)
    }

    private fun healthName(value: Int): String = when (value) {
        2 -> "Good"
        3 -> "Overheat"
        4 -> "Dead"
        5 -> "Over voltage"
        6 -> "Unspecified failure"
        7 -> "Cold"
        else -> "Unknown"
    }

    private fun plugTypeName(value: Int): String = when (value) {
        1 -> "AC"
        2 -> "USB"
        4 -> "Wireless"
        else -> "None"
    }

    companion object {
        private const val VOLUME_CHANGED_ACTION = "android.media.VOLUME_CHANGED_ACTION"
    }
}
