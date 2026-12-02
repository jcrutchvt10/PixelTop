package com.androidex.companion

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.util.Base64
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.concurrent.Executors

class AppCatalogBridge(
    private val context: Context,
    private val sendJson: (JSONObject) -> Boolean,
) {
    private val tag = "AppCatalogBridge"
    private val executor = Executors.newSingleThreadExecutor()

    fun sendCatalog(knownIconPackages: Set<String> = emptySet(), knownIconHashes: Map<String, String> = emptyMap()) {
        executor.execute {
            try {
                val pm = context.packageManager
                val processedPackages = mutableSetOf<String>()
                val batchSize = 12
                var currentBatch = JSONArray()

                val intent = Intent(Intent.ACTION_MAIN, null).apply {
                    addCategory(Intent.CATEGORY_LAUNCHER)
                }
                val resolveInfos = pm.queryIntentActivities(intent, 0)
                Log.i(tag, "found ${resolveInfos.size} launcher activities")

                for (info in resolveInfos) {
                    val pkg = info.activityInfo.packageName
                    if (processedPackages.contains(pkg)) continue
                    processedPackages.add(pkg)

                    val label = try {
                        info.loadLabel(pm).toString()
                    } catch (e: Exception) {
                        pkg.substringAfterLast('.')
                    }

                    val iconData = try { drawableToIconData(info.loadIcon(pm)) } catch (_: Exception) { null }
                    val knownHash = knownIconHashes[pkg]
                    val shouldSendIcon = iconData != null && (knownHash == null || knownHash != iconData.second) && !knownIconPackages.contains(pkg)

                    val appObj = JSONObject().apply {
                        put("package", pkg)
                        put("label", label)
                        if (iconData != null) put("icon_hash", iconData.second)
                        if (shouldSendIcon) put("icon", iconData!!.first)
                    }
                    currentBatch.put(appObj)

                    if (currentBatch.length() >= batchSize) {
                        sendBatch(currentBatch)
                        currentBatch = JSONArray()
                        Thread.sleep(20)
                    }
                }

                val installedApps = pm.getInstalledApplications(0)
                Log.i(tag, "found ${installedApps.size} installed applications total")
                for (appInfo in installedApps) {
                    val pkg = appInfo.packageName
                    if (processedPackages.contains(pkg)) continue
                    processedPackages.add(pkg)

                    val label = try {
                        appInfo.loadLabel(pm).toString()
                    } catch (e: Exception) {
                        pkg.substringAfterLast('.')
                    }

                    val iconData = try { drawableToIconData(appInfo.loadIcon(pm)) } catch (_: Exception) { null }
                    val knownHash = knownIconHashes[pkg]
                    val shouldSendIcon = iconData != null && (knownHash == null || knownHash != iconData.second) && !knownIconPackages.contains(pkg)

                    val appObj = JSONObject().apply {
                        put("package", pkg)
                        put("label", label)
                        if (iconData != null) put("icon_hash", iconData.second)
                        if (shouldSendIcon) put("icon", iconData!!.first)
                    }
                    currentBatch.put(appObj)

                    if (currentBatch.length() >= batchSize) {
                        sendBatch(currentBatch)
                        currentBatch = JSONArray()
                        Thread.sleep(20)
                    }
                }

                if (currentBatch.length() > 0) {
                    sendBatch(currentBatch)
                }
                Log.i(tag, "finished sending app catalog (${processedPackages.size} apps total)")
            } catch (e: Exception) {
                Log.e(tag, "failed to send app catalog: ${e.message}", e)
            }
        }
    }

    private fun sendBatch(apps: JSONArray) {
        val payload = JSONObject().apply {
            put("type", "apps.catalog")
            put("apps", apps)
        }
        sendJson(payload)
    }

    private fun drawableToIconData(drawable: Drawable, size: Int = 96): Pair<String, String>? {
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        drawable.setBounds(0, 0, size, size)
        drawable.draw(canvas)
        val stream = ByteArrayOutputStream()
        val success = bitmap.compress(Bitmap.CompressFormat.PNG, 95, stream)
        bitmap.recycle()
        if (!success) return null
        val bytes = stream.toByteArray()
        val digest = MessageDigest.getInstance("SHA-1").digest(bytes)
        val hash = digest.joinToString("") { b -> "%02x".format(b) }.take(16)
        return Base64.encodeToString(bytes, Base64.NO_WRAP) to hash
    }

    fun stop() {
        executor.shutdownNow()
    }
}
