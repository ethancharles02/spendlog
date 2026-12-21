package io.github.ethancharles02.finance_viewer

import android.Manifest
import android.content.Intent
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

private const val PICK_FILE = 1

class MainActivity : FlutterActivity() {
    private var pendingPick: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        CardListener.openDb(this).close() // creates the table before Flutter reads it
        if (Build.VERSION.SDK_INT >= 33) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 0)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "platform").setMethodCallHandler { call, result ->
            when (call.method) {
                "hasAccess" -> result.success(
                    Settings.Secure.getString(contentResolver, "enabled_notification_listeners")
                        ?.contains(packageName) == true
                )
                "updateNotice" -> {
                    CardListener.updateNotice(this, alert = false)
                    result.success(null)
                }
                "openSettings" -> {
                    startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    result.success(null)
                }
                // Returns the picked file's text, or null if the user cancels.
                "pickTextFile" -> {
                    pendingPick?.success(null)
                    pendingPick = result
                    startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("text/*", "application/vnd.ms-excel", "application/octet-stream"))
                    }, PICK_FILE)
                }
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("FlutterActivity still routes results here")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_FILE) return
        val result = pendingPick ?: return
        pendingPick = null
        try {
            result.success(data?.data?.let { uri -> contentResolver.openInputStream(uri)?.use { it.readBytes().decodeToString() } })
        } catch (e: Exception) {
            result.error("read_failed", e.message, null)
        }
    }
}
