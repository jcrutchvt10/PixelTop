package com.androidex.companion

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.util.Log
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

class DexConnectionService : Service() {

    private val tag = "DexConnectionService"
    private val running = AtomicBoolean(false)
    private var socket: WebSocket? = null
    private var backoffMillis = 1000L
    private val lastPongAt = AtomicLong(0L)
    private val watchdogHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val reconnectHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private val reconnectRunnable = Runnable {
        if (!running.get()) return@Runnable
        if (socket != null) return@Runnable // already connecting/connected
        connect()
    }
    private lateinit var stateReporter: DeviceStateReporter
    private lateinit var mediaBridge: MediaBridge
    private lateinit var appCatalogBridge: AppCatalogBridge
    private lateinit var displayFocusReporter: DisplayFocusReporter

    private val watchdog = object : Runnable {
        override fun run() {
            if (!running.get()) return
            val last = lastPongAt.get()
            if (last > 0L && System.currentTimeMillis() - last > 45_000L) {
                Log.w(tag, "companion watchdog: no pong/frame for 45s, reconnecting")
                sendLog("warn", "watchdog: no pong/frame for 45s, reconnecting")
                socket?.cancel()
                socket = null
                scheduleReconnect()
                return
            }
            watchdogHandler.postDelayed(this, 15_000L)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        stateReporter = DeviceStateReporter(this, this::sendJson)
        mediaBridge = MediaBridge(this, this::sendJson)
        appCatalogBridge = AppCatalogBridge(this, this::sendJson)
        displayFocusReporter = DisplayFocusReporter(this, this::sendJson)
        ensureChannel()
        startForeground(NOTIFICATION_ID, buildNotification())
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            running.set(false)
            watchdogHandler.removeCallbacks(watchdog)
            stateReporter.stop()
            mediaBridge.stop()
            appCatalogBridge.stop()
            displayFocusReporter.stop()
            sendJson(JSONObject().put("type", "companion.disconnected"))
            socket?.close(1000, "host requested stop")
            socket = null
            stopSelf()
            return START_NOT_STICKY
        }
        // Auth token delivered by the host as an intent extra on each
        // (re)start; persist it and rotate the socket so the new token is
        // presented in companion.hello on the fresh connection.
        val token = intent?.getStringExtra("auth_token")?.trim().orEmpty()
        if (token.isNotEmpty() && token != CompanionPrefs.authToken(this)) {
            CompanionPrefs.setAuthToken(this, token)
            if (running.get()) {
                socket?.close(1000, "auth token updated")
                socket = null
                scheduleReconnect()
            }
        }
        if (running.compareAndSet(false, true)) {
            stateReporter.start()
            mediaBridge.start()
            displayFocusReporter.start()
            connect()
            watchdogHandler.removeCallbacks(watchdog)
            watchdogHandler.postDelayed(watchdog, 15_000L)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        running.set(false)
        watchdogHandler.removeCallbacks(watchdog)
        if (::stateReporter.isInitialized) stateReporter.stop()
        if (::mediaBridge.isInitialized) mediaBridge.stop()
        if (::appCatalogBridge.isInitialized) appCatalogBridge.stop()
        if (::displayFocusReporter.isInitialized) displayFocusReporter.stop()
        sendJson(JSONObject().put("type", "companion.disconnected"))
        socket?.close(1000, "service destroyed")
        socket = null
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    private fun ensureChannel() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.channel_status),
            NotificationManager.IMPORTANCE_LOW,
        )
        channel.description = "Android Desktop companion bridge"
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(): Notification =
        Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Android Desktop")
            .setContentText(getString(R.string.notification_text))
            .setSmallIcon(R.drawable.ic_notification)
            .setOngoing(true)
            .build()

    private fun connect() {
        // Never stack sockets: a second live socket makes the host supersede
        // the first, whose onClosed would schedule yet another connect —
        // a self-sustaining reconnect loop (flapping offline indicator).
        if (socket != null) return
        val url = CompanionPrefs.hostUrl(this)
        Log.i(tag, "connecting to $url")
        val client = OkHttpClient.Builder()
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(15, TimeUnit.SECONDS)
            .build()
        val request = Request.Builder().url(url).build()
        socket = client.newWebSocket(request, BridgeListener(url))
    }

    private fun scheduleReconnect() {
        if (!running.get()) return
        val delay = backoffMillis
        backoffMillis = (backoffMillis * 2).coerceAtMost(30_000L)
        // Coalesce: one pending reconnect at a time. removeCallbacks only
        // matches callbacks posted through the same Handler instance, so
        // this must reuse reconnectHandler (not a fresh Handler per call).
        reconnectHandler.removeCallbacks(reconnectRunnable)
        reconnectHandler.postDelayed(reconnectRunnable, delay)
    }

    private inner class BridgeListener(private val url: String) : WebSocketListener() {
        override fun onOpen(webSocket: WebSocket, response: Response) {
            if (socket !== webSocket) {
                webSocket.close(1000, "superseded locally")
                return
            }
            backoffMillis = 1000L
            lastPongAt.set(System.currentTimeMillis())
            Log.i(tag, "connected to $url")
            sendHello(webSocket)
            stateReporter.sendAll()
            appCatalogBridge.sendCatalog()
        }

        override fun onMessage(webSocket: WebSocket, text: String) {
            lastPongAt.set(System.currentTimeMillis())
            handleHostMessage(text)
        }

        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
            webSocket.close(code, reason)
        }

        override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
            Log.i(tag, "closed: $code $reason")
            if (socket !== webSocket) return // stale socket; current one unaffected
            socket = null
            scheduleReconnect()
        }

        override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
            Log.w(tag, "connection failed: ${t.message}")
            if (socket !== webSocket) return // stale socket; current one unaffected
            socket = null
            scheduleReconnect()
        }
    }

    private fun sendHello(webSocket: WebSocket) {
        webSocket.send(
            Protocol.hello(
                device = Build.MODEL ?: "unknown",
                android = Build.VERSION.SDK_INT,
                token = CompanionPrefs.authToken(this),
            ).toString(),
        )
    }

    private fun handleHostMessage(text: String) {
        val message = try {
            JSONObject(text)
        } catch (e: Exception) {
            Log.w(tag, "ignoring non-JSON frame: ${e.message}")
            return
        }
        when (message.optString("type")) {
            "host.hello" -> Log.i(tag, "host hello (version ${message.optInt("version")})")
            "device.ping" -> {
                lastPongAt.set(System.currentTimeMillis())
                sendJson(JSONObject().put("type", "device.pong").put("nonce", message.optString("nonce")))
            }
            "volume.set" -> handleVolumeSet(message)
            "clipboard.set" -> handleClipboardSet(message)
            "notification.clear_all" -> DexNotificationListenerService.clearAllNotifications()
            "notification.reply" -> {
                val ok = DexNotificationListenerService.reply(
                    message.optString("key"),
                    message.optString("text"),
                )
                if (!ok) {
                    Log.w(tag, "notification.reply could not be delivered")
                    sendLog("warn", "notification.reply could not be delivered")
                }
            }
            "apps.request_catalog" -> {
                val known = mutableSetOf<String>()
                val arr = message.optJSONArray("known_icon_packages")
                if (arr != null) {
                    for (i in 0 until arr.length()) {
                        val pkg = arr.optString(i)
                        if (pkg.isNotBlank()) known.add(pkg)
                    }
                }
                val knownHashes = mutableMapOf<String, String>()
                val hashes = message.optJSONObject("known_icon_hashes")
                if (hashes != null) {
                    for (key in hashes.keys()) {
                        val value = hashes.optString(key)
                        if (value.isNotBlank()) knownHashes[key] = value
                    }
                }
                appCatalogBridge.sendCatalog(known, knownHashes)
            }
            "media.play",
            "media.pause",
            "media.playpause",
            "media.next",
            "media.prev" -> mediaBridge.command(message.optString("type"), message.optString("package").ifBlank { null })
            else -> Log.d(tag, "ignoring unknown message type '${message.optString("type")}'")
        }
    }

    private fun handleClipboardSet(message: JSONObject) {
        val text = message.optString("text")
        if (text.isEmpty()) {
            Log.w(tag, "clipboard.set ignored: empty text")
            sendLog("warn", "clipboard.set ignored: empty text")
            return
        }
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        clipboard.setPrimaryClip(ClipData.newPlainText("Android Desktop", text))
        Log.i(tag, "clipboard.set: ${text.length} chars")
    }

    private fun handleVolumeSet(message: JSONObject) {
        val stream = message.optInt("stream", -1)
        val index = message.optInt("index", -1)
        val audio = getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
        val max = audio.getStreamMaxVolume(stream)
        if (stream < 0 || max <= 0) {
            Log.w(tag, "volume.set ignored: invalid stream $stream")
            sendLog("warn", "volume.set ignored: invalid stream $stream")
            return
        }
        audio.setStreamVolume(stream, index.coerceIn(0, max), 0)
        Log.i(tag, "stream $stream volume set to ${index.coerceIn(0, max)}/$max")
        stateReporter.sendAll()
    }

    /** Emit a `log` frame (free-form diagnostic) to the host. */
    fun sendLog(level: String, message: String): Boolean =
        sendJson(JSONObject().put("type", "log").put("level", level).put("message", message))

    fun sendJson(payload: JSONObject): Boolean {
        val current = socket
        if (current == null) {
            Log.d(tag, "dropping message: not connected (${payload.optString("type")})")
            return false
        }
        return current.send(payload.toString())
    }

    companion object {
        const val ACTION_STOP = "com.androidex.companion.ACTION_STOP"
        private const val CHANNEL_ID = "android_dex_status"
        private const val NOTIFICATION_ID = 42

        @Volatile
        private var instance: DexConnectionService? = null

        fun send(payload: JSONObject): Boolean = instance?.sendJson(payload) ?: false

        fun isConnected(): Boolean = instance?.socket != null

        fun start(context: Context) {
            // minSdk 26 means startForegroundService is always available.
            context.startForegroundService(Intent(context, DexConnectionService::class.java))
        }

        fun stop(context: Context) {
            val intent = Intent(context, DexConnectionService::class.java).setAction(ACTION_STOP)
            context.startService(intent)
        }
    }
}
