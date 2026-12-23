package io.github.ethancharles02.spendlog

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.provider.ContactsContract.CommonDataKinds.Email
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

private const val PICK_FILE = 1
private const val PICK_EMAIL = 2
private const val SAVE_FILE = 3

class MainActivity : FlutterActivity() {
    private var pendingPick: MethodChannel.Result? = null
    private var pendingEmail: MethodChannel.Result? = null
    private var pendingSave: Pair<MethodChannel.Result, String>? = null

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
                // Returns [package, label] pairs of the apps in the launcher.
                "apps" -> result.success(
                    CardListener.smsApps(this).let { sms ->
                        packageManager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
                            .filter { it.activityInfo.packageName !in sms }
                            .map { listOf(it.activityInfo.packageName, it.loadLabel(packageManager).toString()) }
                            .distinctBy { it[0] }
                    }
                )
                // Returns the app's icon as a PNG, or null if the app is not installed.
                "icon" -> result.success(runCatching {
                    val d = packageManager.getApplicationIcon(call.arguments as String)
                    val b = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888)
                    d.setBounds(0, 0, 96, 96)
                    d.draw(Canvas(b))
                    java.io.ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
                }.getOrNull())
                "smsApps" -> result.success(CardListener.smsApps(this).toList())
                // Returns false if no app can open the link.
                "openUrl" -> result.success(
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String)))
                        true
                    } catch (e: ActivityNotFoundException) {
                        false
                    }
                )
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
                // Asks where to save the text, then saves it. Returns false if the user cancels.
                "saveTextFile" -> {
                    pendingSave?.first?.success(false)
                    pendingSave = result to call.argument<String>("text")!!
                    startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "text/csv"
                        putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                    }, SAVE_FILE)
                }
                // Opens the system contact picker. Returns the picked email, or null. Needs no contacts permission.
                "pickEmail" -> {
                    pendingEmail?.success(null)
                    try {
                        startActivityForResult(Intent(Intent.ACTION_PICK, Email.CONTENT_URI), PICK_EMAIL)
                        pendingEmail = result
                    } catch (e: ActivityNotFoundException) {
                        pendingEmail = null
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("FlutterActivity still routes results here")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_EMAIL) {
            val result = pendingEmail ?: return
            pendingEmail = null
            // The picker grants read access to the one picked row only.
            return result.success(data?.data?.let { uri ->
                runCatching {
                    contentResolver.query(uri, arrayOf(Email.ADDRESS), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
                }.getOrNull()
            })
        }
        if (requestCode == SAVE_FILE) {
            val (result, text) = pendingSave ?: return
            pendingSave = null
            val uri = data?.data ?: return result.success(false)
            return try {
                contentResolver.openOutputStream(uri, "wt")!!.use { it.write(text.encodeToByteArray()) }
                result.success(true)
            } catch (e: Exception) {
                result.error("write_failed", e.message, null)
            }
        }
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
