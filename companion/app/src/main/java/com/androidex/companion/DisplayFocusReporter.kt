package com.androidex.companion

import android.app.usage.UsageEvents
import android.app.usage.UsageStatsManager
import android.content.Context
import android.os.Build
import org.json.JSONObject
import java.lang.reflect.Method
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Polls UsageStats for the latest foreground activity per display and
 * reports changes as `display.focus` frames. Lets the host know which app
 * is focused on the phone (display 0) and on each virtual display without
 * scraping `dumpsys activity`.
 *
 * Requires Android 14+ (UsageEvents.Event.getDisplayId) and PACKAGE_USAGE_STATS.
 */
class DisplayFocusReporter(
    private val context: Context,
    private val send: (JSONObject) -> Boolean,
) {
    private val executor = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "DisplayFocusReporter").apply { isDaemon = true }
    }
    private var pollFuture: ScheduledFuture<*>? = null
    @Volatile
    private var running = false
    private val latestByDisplay = mutableMapOf<Int, Pair<String, Long>>()

    fun start() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
        if (displayIdMethod == null) return
        if (running) return
        running = true
        pollFuture = executor.scheduleWithFixedDelay(
            {
                if (!running) return@scheduleWithFixedDelay
                try {
                    report()
                } catch (_: Exception) {
                    // Stats unavailable (permission revoked etc.): retry next tick.
                }
            },
            0L,
            POLL_MS,
            TimeUnit.MILLISECONDS,
        )
    }

    fun stop() {
        running = false
        pollFuture?.cancel(false)
        pollFuture = null
        executor.execute { latestByDisplay.clear() }
    }

    fun shutdown() {
        stop()
        executor.shutdownNow()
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
            if (display < 0) continue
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
        val method = displayIdMethod ?: return -1
        return try {
            method.invoke(ev) as Int
        } catch (_: Exception) {
            -1
        }
    }

    companion object {
        private const val POLL_MS = 2000L
        private const val WINDOW_MS = 15000L

        private val displayIdMethod: Method? by lazy {
            try {
                UsageEvents.Event::class.java.getMethod("getDisplayId")
            } catch (_: Exception) {
                null
            }
        }
    }
}
