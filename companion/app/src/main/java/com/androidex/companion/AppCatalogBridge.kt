package com.androidex.companion

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.util.Base64
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class AppCatalogBridge(
    private val context: Context,
    private val sendJson: (JSONObject) -> Boolean,
) {
    private val tag = "AppCatalogBridge"
    private val executor = Executors.newSingleThreadExecutor()
    private val generation = AtomicInteger(0)
    private val iconCache = ConcurrentHashMap<String, Pair<Long, Pair<String, String>>>()

    fun sendCatalog(knownIconPackages: Set<String> = emptySet(), knownIconHashes: Map<String, String> = emptyMap()) {
        val myGen = generation.incrementAndGet()
        executor.execute {
            try {
                val pm = context.packageManager
                val processedPackages = mutableSetOf<String>()
                val batchSize = 12
                var currentBatch = JSONArray()

                val pkgInfos = try {
                    pm.getInstalledPackages(0)
                } catch (_: Exception) {
                    emptyList()
                }
                val updateTimes = HashMap<String, Long>(pkgInfos.size)
                for (pi in pkgInfos) {
                    updateTimes[pi.packageName] = pi.lastUpdateTime
                }

                val intent = Intent(Intent.ACTION_MAIN, null).apply {
                    addCategory(Intent.CATEGORY_LAUNCHER)
                }
                val resolveInfos = pm.queryIntentActivities(intent, 0)
                Log.i(tag, "found ${resolveInfos.size} launcher activities")

                for (info in resolveInfos) {
                    if (generation.get() != myGen) return@execute
                    val pkg = info.activityInfo.packageName
                    if (!processedPackages.add(pkg)) continue

                    val label = try {
                        info.loadLabel(pm).toString()
                    } catch (e: Exception) {
                        pkg.substringAfterLast('.')
                    }

                    val lastUpdate = updateTimes[pkg] ?: 0L
                    val iconData = cachedIconData(pkg, lastUpdate) {
                        try { drawableToIconData(info.loadIcon(pm)) } catch (_: Exception) { null }
                    }
                    val sendIcon = shouldSendIcon(pkg, iconData?.second, knownIconPackages, knownIconHashes)

                    val appObj = JSONObject().apply {
                        put("package", pkg)
                        put("label", label)
                        put("is_launchable", true)
                        put("screen_orientation", info.activityInfo.screenOrientation)
                        if (iconData != null) put("icon_hash", iconData.second)
                        if (sendIcon && iconData != null) put("icon", iconData.first)
                    }
                    currentBatch.put(appObj)

                    if (currentBatch.length() >= batchSize) {
                        sendBatch(currentBatch)
                        currentBatch = JSONArray()
                        Thread.sleep(20)
                    }
                }

                val installedApps = if (pkgInfos.isNotEmpty()) {
                    pkgInfos.mapNotNull { it.applicationInfo }
                } else {
                    pm.getInstalledApplications(0)
                }
                Log.i(tag, "found ${installedApps.size} installed applications total")
                for (appInfo in installedApps) {
                    if (generation.get() != myGen) return@execute
                    val pkg = appInfo.packageName
                    if (!processedPackages.add(pkg)) continue

                    val label = try {
                        appInfo.loadLabel(pm).toString()
                    } catch (e: Exception) {
                        pkg.substringAfterLast('.')
                    }

                    val lastUpdate = updateTimes[pkg] ?: 0L
                    val iconData = if (appInfo.icon != 0) {
                        cachedIconData(pkg, lastUpdate) {
                            try { drawableToIconData(appInfo.loadIcon(pm)) } catch (_: Exception) { null }
                        }
                    } else {
                        null
                    }
                    val sendIcon = shouldSendIcon(pkg, iconData?.second, knownIconPackages, knownIconHashes)

                    val appObj = JSONObject().apply {
                        put("package", pkg)
                        put("label", label)
                        put("is_launchable", false)
                        if (iconData != null) put("icon_hash", iconData.second)
                        if (sendIcon && iconData != null) put("icon", iconData.first)
                    }
                    currentBatch.put(appObj)

                    if (currentBatch.length() >= batchSize) {
                        sendBatch(currentBatch)
                        currentBatch = JSONArray()
                        Thread.sleep(20)
                    }
                }

                if (generation.get() == myGen && currentBatch.length() > 0) {
                    sendBatch(currentBatch)
                }
                Log.i(tag, "finished sending app catalog (${processedPackages.size} apps total)")
            } catch (_: InterruptedException) {
                // Stopped during shutdown.
            } catch (e: Exception) {
                Log.e(tag, "failed to send app catalog: ${e.message}", e)
            }
        }
    }

    private fun cachedIconData(
        pkg: String,
        lastUpdateTime: Long,
        render: () -> Pair<String, String>?,
    ): Pair<String, String>? {
        val cached = iconCache[pkg]
        if (cached != null && lastUpdateTime > 0L && cached.first == lastUpdateTime) {
            return cached.second
        }
        val rendered = render() ?: return null
        if (lastUpdateTime > 0L) {
            iconCache[pkg] = lastUpdateTime to rendered
        }
        return rendered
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
        generation.incrementAndGet()
        executor.shutdownNow()
        iconCache.clear()
    }

    companion object {
        /**
         * Compare icon hash first so updated app icons are re-sent even when
         * the package is already present on the host; fall back to
         * [knownIconPackages] only if the host did not report a hash.
         */
        fun shouldSendIcon(
            pkg: String,
            hash: String?,
            knownIconPackages: Set<String>,
            knownIconHashes: Map<String, String>,
        ): Boolean {
            if (hash == null) return false
            val knownHash = knownIconHashes[pkg]
            if (knownHash != null) return knownHash != hash
            return !knownIconPackages.contains(pkg)
        }
    }
}
