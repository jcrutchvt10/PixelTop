package com.androidex.companion

import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONObject

/**
 * Polls UsageStats for the latest foreground activity per display and
 * reports changes as `display.focus` frames. Lets the host know which app
 * is focused on the phone (display 0) and on each virtual display without
 * scraping `dumpsys activity`.
 *
 * Requires PACKAGE_USAGE_STATS (granted zero-touch by the host via
 * `pm grant`). Without it queryEvents returns nothing and this stays quiet.
 */
class DisplayFocusReporter(
    private val context: Context,
    private val send: (JSONObject) -> Boolean,
) {
    private val handler = Handler(Looper.getMainLooper())
    private var running = false
    private val latestByDisplay = mutableMapOf<Int, Pair<String, Long>>()

    private val poll = object : Runnable {
        override fun run() {
            if (!running) return
            try {
                report()
            } catch (e: Exception) {
                // Stats unavailable (permission revoked etc.): retry next tick.
            }
            handler.postDelayed(this, POLL_MS)
        }
    }

    fun start() {
        if (running) return
        running = true
        handler.post(poll)
    }

    fun stop() {
        running = false
        handler.removeCallbacks(poll)
    }

    private fun report() {
        val usm = context.getSystemService(Context.USAGE_STATS_SERVICE) as? UsageStatsManager ?: return
        val now = System.currentTimeMillis()
        val events = usm.queryEvents(now - WINDOW_MS, now) ?: return
        val ev = UsageEvents.Event()
        val changed = mutableMapOf<Int, Pair<String, Long>>()
        while (events.hasNextEvent()) {
            events.getNextEvent(ev)
            if (ev.eventType != UsageEvents.Event.MOVE_TO_FOREGROUND &&
                ev.eventType != UsageEvents.Event.ACTIVITY_RESUMED
            ) {
                continue
            }
            val pkg = ev.packageName ?: continue
            val display = displayIdOf(ev)
            val prev = changed[display] ?: latestByDisplay[display]
            if (prev == null || ev.timeStamp >= prev.second) {
                changed[display] = pkg to ev.timeStamp
            }
        }
        for ((display, pair) in changed) {
            if (latestByDisplay[display] != pair) {
                latestByDisplay[display] = pair
                send(Protocol.displayFocus(pair.first, display, pair.second))
            }
        }
    }

    private fun displayIdOf(ev: UsageEvents.Event): Int {
        // getDisplayId() exists on API 34+; reflection keeps older builds safe.
        return try {
            ev.javaClass.getMethod("getDisplayId").invoke(ev) as Int
        } catch (e: Exception) {
            -1
        }
    }

    companion object {
        private const val POLL_MS = 2000L
        private const val WINDOW_MS = 15000L
    }
}
