package com.androidex.companion

import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.Log
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

class MediaBridge(private val context: Context, private val send: (JSONObject) -> Boolean) {
    private val tag = "MediaBridge"
    private val handler = Handler(Looper.getMainLooper())
    private var manager: MediaSessionManager? = null
    private val component = ComponentName(context, DexNotificationListenerService::class.java)
    private data class ControllerEntry(val controller: MediaController, val callback: MediaController.Callback)
    private val controllers = mutableMapOf<String, ControllerEntry>()
    private var started = false

    private val sessionsChangedListener = MediaSessionManager.OnActiveSessionsChangedListener { sessions ->
        if (sessions != null) {
            refresh(sessions)
        } else {
            refresh()
        }
    }

    private val ticker = object : Runnable {
        override fun run() {
            // Position heartbeats only for sessions that are actually
            // playing; paused/idle sessions do not change between reports.
            for (entry in controllers.values.toList()) {
                val playing = entry.controller.playbackState?.state == PlaybackState.STATE_PLAYING
                if (playing) {
                    sendState(entry.controller, includeArtwork = false)
                }
            }
            handler.postDelayed(this, 5_000L)
        }
    }

    fun start() {
        if (started) return
        started = true
        try {
            val service = context.getSystemService(Context.MEDIA_SESSION_SERVICE) as MediaSessionManager
            manager = service
            service.addOnActiveSessionsChangedListener(sessionsChangedListener, component)
            refresh()
            handler.postDelayed(ticker, 5_000L)
        } catch (e: SecurityException) {
            Log.w(tag, "notification listener permission missing: ${e.message}")
        } catch (e: Exception) {
            Log.w(tag, "failed to start media bridge: ${e.message}")
        }
    }

    fun stop() {
        started = false
        handler.removeCallbacks(ticker)
        val service = manager
        if (service != null) {
            try {
                service.removeOnActiveSessionsChangedListener(sessionsChangedListener)
            } catch (_: Exception) {
            }
        }
        manager = null
        for (entry in controllers.values) {
            try {
                entry.controller.unregisterCallback(entry.callback)
            } catch (_: Exception) {
            }
        }
        controllers.clear()
    }

    fun syncAll() {
        handler.post {
            if (started) refresh(forceArtwork = true)
        }
    }

    private fun refresh(sessions: List<MediaController>? = null, forceArtwork: Boolean = false) {
        val service = manager ?: return
        val active = try {
            sessions ?: service.getActiveSessions(component)
        } catch (e: SecurityException) {
            Log.w(tag, "notification listener permission missing: ${e.message}")
            return
        } catch (e: Exception) {
            Log.w(tag, "failed to enumerate media sessions: ${e.message}")
            return
        }

        val activePackages = active.map { it.packageName }.toSet()
        val stale = controllers.keys - activePackages
        for (packageName in stale) {
            val entry = controllers.remove(packageName)
            if (entry != null) {
                try { entry.controller.unregisterCallback(entry.callback) } catch (_: Exception) {}
            }
            send(JSONObject().put("type", "media.remove").put("package", packageName))
        }

        for (controller in active) {
            val packageName = controller.packageName
            val existing = controllers[packageName]
            if (existing == null) {
                val callback = callbackFor(controller)
                controller.registerCallback(callback, handler)
                controllers[packageName] = ControllerEntry(controller, callback)
                sendState(controller, includeArtwork = true)
            } else if (existing.controller != controller) {
                try { existing.controller.unregisterCallback(existing.callback) } catch (_: Exception) {}
                val callback = callbackFor(controller)
                controller.registerCallback(callback, handler)
                controllers[packageName] = ControllerEntry(controller, callback)
                sendState(controller, includeArtwork = true)
            } else {
                sendState(controller, includeArtwork = forceArtwork)
            }
        }
    }

    fun command(action: String, packageName: String? = null) {
        handler.post {
            val entry = packageName?.let { controllers[it] } ?: controllers.values.firstOrNull() ?: return@post
            val controller = entry.controller
            val controls = controller.transportControls
            when (action) {
                "media.play" -> controls.play()
                "media.pause" -> controls.pause()
                "media.playpause" -> {
                    val state = controller.playbackState?.state
                    if (state == PlaybackState.STATE_PLAYING) controls.pause() else controls.play()
                }
                "media.next" -> controls.skipToNext()
                "media.prev" -> controls.skipToPrevious()
            }
            handler.postDelayed({ sendState(controller, includeArtwork = false) }, 250L)
        }
    }

    private fun callbackFor(controller: MediaController): MediaController.Callback {
        return object : MediaController.Callback() {
            override fun onMetadataChanged(metadata: MediaMetadata?) {
                sendState(controller, includeArtwork = true)
            }

            override fun onPlaybackStateChanged(state: PlaybackState?) {
                sendState(controller, includeArtwork = false)
            }

            override fun onSessionDestroyed() {
                controllers.remove(controller.packageName)
                send(JSONObject().put("type", "media.remove").put("package", controller.packageName))
            }
        }
    }

    private fun sendState(controller: MediaController, includeArtwork: Boolean) {
        val metadata = controller.metadata
        val playback = controller.playbackState
        val packageName = controller.packageName
        val duration = metadata?.getLong(MediaMetadata.METADATA_KEY_DURATION)?.takeIf { it > 0 } ?: 0L
        val position = playback?.position ?: 0L
        val state = playback?.state ?: PlaybackState.STATE_NONE
        val playing = state == PlaybackState.STATE_PLAYING
        // Playback rate + the anchor time let the host interpolate position
        // between reports instead of stepping every 5 s.
        val speed = playback?.playbackSpeed ?: 0f

        val message = JSONObject()
            .put("type", "media.state")
            .put("package", packageName)
            .put("title", metadata?.getString(MediaMetadata.METADATA_KEY_TITLE) ?: JSONObject.NULL)
            .put("artist", metadata?.getString(MediaMetadata.METADATA_KEY_ARTIST) ?: JSONObject.NULL)
            .put("album", metadata?.getString(MediaMetadata.METADATA_KEY_ALBUM) ?: JSONObject.NULL)
            .put("position_ms", position)
            .put("duration_ms", duration)
            .put("playing", playing)
            .put("speed", speed.toDouble())
            .put("position_updated_at", playback?.lastPositionUpdateTime ?: 0L)

        if (includeArtwork) {
            val artwork = artworkBase64(metadata)
            if (artwork != null) {
                message.put("artwork_base64", artwork)
            }
        }
        send(message)
    }

    private fun artworkBase64(metadata: MediaMetadata?): String? {
        val bitmap = metadata?.getBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART)
            ?: metadata?.getBitmap(MediaMetadata.METADATA_KEY_ART)
            ?: return null
        val scaled = scaleToMax(bitmap, 512)
        return try {
            val output = ByteArrayOutputStream()
            if (!scaled.compress(Bitmap.CompressFormat.JPEG, 70, output)) return null
            val encoded = Base64.encodeToString(output.toByteArray(), Base64.NO_WRAP)
            encoded.takeIf { it.length <= 1_500_000 }
        } finally {
            if (scaled !== bitmap) {
                scaled.recycle()
            }
        }
    }

    private fun scaleToMax(bitmap: Bitmap, maxDimension: Int): Bitmap {
        val longest = max(bitmap.width, bitmap.height)
        if (longest <= maxDimension) return bitmap
        val scale = maxDimension.toFloat() / longest.toFloat()
        return Bitmap.createScaledBitmap(bitmap, (bitmap.width * scale).roundToInt(), (bitmap.height * scale).roundToInt(), true)
    }
}
