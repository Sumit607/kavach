package app.kavach.vpn

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.appcompat.app.AlertDialog
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * Self-update from GitHub Releases.
 * Every CI build publishes tag v1.0.<N> with Kavach.apk; N is the versionCode.
 */
object Updater {
    data class Release(val build: Int, val name: String, val apkUrl: String)

    private fun latest(): Release? {
        val conn = URL("https://api.github.com/repos/${BuildConfig.UPDATE_REPO}/releases/latest")
            .openConnection() as HttpURLConnection
        conn.setRequestProperty("Accept", "application/vnd.github+json")
        conn.setRequestProperty("User-Agent", "Kavach-Android")
        conn.connectTimeout = 10_000
        conn.readTimeout = 10_000
        try {
            if (conn.responseCode != 200) return null
            val json = JSONObject(conn.inputStream.bufferedReader().readText())
            val tag = json.optString("tag_name")
            val build = tag.substringAfterLast('.').toIntOrNull() ?: return null
            val assets = json.optJSONArray("assets") ?: return null
            for (i in 0 until assets.length()) {
                val a = assets.getJSONObject(i)
                if (a.optString("name").equals("Kavach.apk", ignoreCase = true)) {
                    return Release(build, tag, a.getString("browser_download_url"))
                }
            }
            return null
        } finally {
            conn.disconnect()
        }
    }

    /** Checks in the background; shows a dialog if a newer version exists. */
    fun check(activity: Activity, silent: Boolean) {
        Thread {
            val release = try { latest() } catch (e: Exception) { null }
            activity.runOnUiThread {
                if (activity.isFinishing) return@runOnUiThread
                when {
                    release != null && release.build > BuildConfig.VERSION_CODE ->
                        AlertDialog.Builder(activity)
                            .setTitle("Update available")
                            .setMessage("Kavach ${release.name} is ready (you have v${BuildConfig.VERSION_NAME}). Update now?")
                            .setPositiveButton("Update") { _, _ -> download(activity, release) }
                            .setNegativeButton("Later", null)
                            .show()
                    !silent -> AlertDialog.Builder(activity)
                        .setMessage(if (release == null) "Couldn't check for updates. Try again later."
                                    else "You have the latest version (v${BuildConfig.VERSION_NAME}).")
                        .setPositiveButton("OK", null)
                        .show()
                }
            }
        }.start()
    }

    private fun download(activity: Activity, release: Release) {
        val dialog = AlertDialog.Builder(activity)
            .setMessage("Downloading update…")
            .setCancelable(false)
            .show()
        Thread {
            val result = try {
                val dir = File(activity.cacheDir, "updates").apply { mkdirs() }
                val apk = File(dir, "Kavach.apk")
                var url = URL(release.apkUrl)
                var conn: HttpURLConnection
                var hops = 0
                while (true) {   // follow GitHub's redirect to its file host
                    conn = url.openConnection() as HttpURLConnection
                    conn.instanceFollowRedirects = false
                    conn.setRequestProperty("User-Agent", "Kavach-Android")
                    val code = conn.responseCode
                    if (code in 300..399 && hops++ < 5) {
                        url = URL(url, conn.getHeaderField("Location"))
                        conn.disconnect()
                        continue
                    }
                    if (code != 200) throw Exception("HTTP $code")
                    break
                }
                conn.inputStream.use { input -> apk.outputStream().use { input.copyTo(it) } }
                conn.disconnect()
                apk
            } catch (e: Exception) {
                e
            }
            activity.runOnUiThread {
                dialog.dismiss()
                if (result is File) install(activity, result)
                else AlertDialog.Builder(activity)
                    .setMessage("Download failed: ${(result as Exception).message}")
                    .setPositiveButton("OK", null).show()
            }
        }.start()
    }

    private fun install(activity: Activity, apk: File) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !activity.packageManager.canRequestPackageInstalls()
        ) {
            AlertDialog.Builder(activity)
                .setMessage("Allow Kavach to install updates, then tap Update again.")
                .setPositiveButton("Open settings") { _, _ ->
                    activity.startActivity(
                        Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:${activity.packageName}"))
                    )
                }
                .show()
            return
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", apk)
        activity.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }
}
