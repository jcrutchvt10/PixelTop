package com.androidex.companion

import android.app.Notification
import android.app.PendingIntent
import android.content.Intent
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap

class DexNotificationListenerService : NotificationListenerService() {

    private val tag = "DexNotificationListener"

    /** key -> (reply PendingIntent, RemoteInput result key) for notifications with a free-form reply action. */
    private val replyActions = ConcurrentHashMap<String, Pair<PendingIntent, String>>()
    private val appLabels = ConcurrentHashMap<String, String>()

    override fun onListenerConnected() {
        super.onListenerConnected()
        Log.i(tag, "notification listener connected")
        DexConnectionService.send(
            JSONObject().put("type", "listener.connected")
        )
        syncActive()
    }

    override fun onListenerDisconnected() {
        Log.w(tag, "notification listener disconnected (permission revoked or service rebound)")
        replyActions.clear()
        DexConnectionService.send(
            JSONObject().put("type", "listener.disconnected")
        )
        super.onListenerDisconnected()
    }

    fun syncActive() {
        val active = try {
            activeNotifications
        } catch (e: Exception) {
            Log.w(tag, "activeNotifications failed: ${e.message}")
            null
        } ?: return
        for (sbn in active) {
            sendNotification(sbn, removed = false)
        }
    }

    fun cancelByKey(key: String) {
        replyActions.remove(key)
        try {
            cancelNotification(key)
        } catch (e: Exception) {
            Log.w(tag, "cancelNotification($key) failed: ${e.message}")
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        sendNotification(sbn, removed = false)
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        replyActions.remove(sbn.key)
        sendNotification(sbn, removed = true)
    }

    /** Clear every notification on the device (`NotificationListenerService.cancelAllNotifications`). */
    fun clearAll() {
        try {
            cancelAllNotifications()
        } catch (e: Exception) {
            Log.w(tag, "cancelAllNotifications failed: ${e.message}")
        }
    }

    /** Reply to a notification on behalf of the user, as the system reply UI would. */
    fun reply(key: String, text: String): Boolean {
        val entry = replyActions[key] ?: run {
            Log.w(tag, "no reply action cached for key=$key")
            return false
        }
        val (pendingIntent, resultKey) = entry
        val remoteInputs = arrayOf(
            android.app.RemoteInput.Builder(resultKey).setLabel("Reply").build()
        )
        val results = Bundle().apply { putCharSequence(resultKey, text) }
        val intent = Intent().apply {
            android.app.RemoteInput.addResultsToIntent(remoteInputs, this, results)
        }
        return try {
            pendingIntent.send(this, 0, intent)
            Log.i(tag, "sent reply for key=$key")
            true
        } catch (e: Exception) {
            Log.w(tag, "reply failed for key=$key: ${e.message}")
            false
        }
    }

    private fun findReplyAction(notification: Notification): Pair<PendingIntent, String>? {
        val actions = notification.actions ?: return null
        for (action in actions) {
            val inputs = action.remoteInputs ?: continue
            val freeForm = inputs.firstOrNull { it.allowFreeFormInput } ?: continue
            return action.actionIntent to freeForm.resultKey
        }
        return null
    }

    private fun sendNotification(sbn: StatusBarNotification, removed: Boolean) {
        val notification = sbn.notification
        val flags = notification.flags

        // The bridge's own foreground notification must never echo to the
        // desktop; group summaries carry no body of their own.
        val isSelf = sbn.packageName == "com.androidex.companion"
        val isGroupSummary = (flags and Notification.FLAG_GROUP_SUMMARY) != 0
        if (!removed && (isSelf || isGroupSummary)) {
            return
        }

        // Ongoing notifications (media players, navigation, calls, downloads)
        // are forwarded: they are exactly what a desktop tray wants to show.
        val isOngoing = sbn.isOngoing || (flags and Notification.FLAG_ONGOING_EVENT) != 0

        val extras: Bundle? = notification.extras
        val title = extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.take(256)
        val text = extras?.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.take(512)
        val bigText = extras?.getCharSequence(Notification.EXTRA_BIG_TEXT)
            ?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.take(1024)
        val subText = extras?.getCharSequence(Notification.EXTRA_SUB_TEXT)
            ?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.take(256)

        val replyAction = if (removed) null else findReplyAction(notification)
        if (replyAction != null) replyActions[sbn.key] = replyAction

        val message = JSONObject()
            .put("type", "notification")
            // sbn.key is stable across updates and unique across users and
            // profiles; package:id collides in both cases.
            .put("key", sbn.key)
            .put("package", sbn.packageName)
            .put("id", sbn.id)
            .put("posted_at", sbn.postTime)
            .put("removed", removed)
            .put("is_ongoing", isOngoing)
            .put("category", notification.category ?: JSONObject.NULL)
            .also { if (sbn.groupKey != null) it.put("group", sbn.groupKey) }
            .put("replyable", replyAction != null)
        if (removed) {
            message.put("text", JSONObject.NULL)
        } else {
            val appLabel = appLabelFor(sbn.packageName)
            if (appLabel != null) {
                message.put("app_label", appLabel)
            }
            message.put("title", title ?: JSONObject.NULL)
            message.put("text", text ?: JSONObject.NULL)
            if (bigText != null) message.put("big_text", bigText)
            if (subText != null) message.put("sub_text", subText)
        }

        if (!DexConnectionService.send(message)) {
            Log.d(tag, "bridge offline; dropping ${if (removed) "removal" else "post"} for ${sbn.packageName}")
        }
    }

    private fun appLabelFor(packageName: String): String? {
        appLabels[packageName]?.let { return it }
        return try {
            val pm = packageManager
            val label = pm.getApplicationLabel(pm.getApplicationInfo(packageName, 0)).toString()
            if (label.isBlank()) null else label.also { appLabels[packageName] = it }
        } catch (_: Exception) {
            null
        }
    }

    companion object {
        @Volatile
        private var instance: DexNotificationListenerService? = null

        fun reply(key: String, text: String): Boolean = instance?.reply(key, text) ?: false

        fun clearAllNotifications() { instance?.clearAll() }

        fun cancelNotificationByKey(key: String) { instance?.cancelByKey(key) }

        fun syncActiveNotifications() { instance?.syncActive() }
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }
}
