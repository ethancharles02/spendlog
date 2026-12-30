package io.github.ethancharles02.spendlog

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.provider.ContactsContract.CommonDataKinds.Email
import android.provider.Settings
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions
import com.google.mlkit.vision.documentscanner.GmsDocumentScanning
import com.google.mlkit.vision.documentscanner.GmsDocumentScanningResult
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.appupdate.AppUpdateOptions
import com.google.android.play.core.install.InstallStateUpdatedListener
import com.google.android.play.core.install.model.AppUpdateType
import com.google.android.play.core.install.model.InstallStatus
import com.google.android.play.core.install.model.UpdateAvailability
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

private const val PICK_FILE = 1
private const val PICK_EMAIL = 2
private const val SAVE_FILE = 3
private const val ASK_NOTIFY = 4
private const val SCAN = 5

class MainActivity : FlutterActivity() {
    private var pendingPick: MethodChannel.Result? = null
    private var pendingEmail: MethodChannel.Result? = null
    private var pendingNotify: MethodChannel.Result? = null
    private var pendingSave: Pair<MethodChannel.Result, String>? = null
    private var pendingScan: MethodChannel.Result? = null
    private val updates by lazy { AppUpdateManagerFactory.create(applicationContext) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        CardListener.openDb(this).close() // creates the table before Flutter reads it
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "platform").setMethodCallHandler { call, result ->
            when (call.method) {
                "version" -> result.success(packageManager.getPackageInfo(packageName, 0).versionName)
                "hasAccess" -> result.success(
                    Settings.Secure.getString(contentResolver, "enabled_notification_listeners")
                        ?.contains(packageName) == true
                )
                "checkUpdate" -> checkUpdate(result)
                "installUpdate" -> {
                    updates.completeUpdate() // restarts the app
                    result.success(null)
                }
                "updateNotice" -> CardListener.refreshNotice(this, result)
                // Whether the phone has a working internet connection.
                "online" -> result.success(
                    getSystemService(ConnectivityManager::class.java).run {
                        getNetworkCapabilities(activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
                    }
                )
                // Returns [package, label] pairs of the apps in the launcher.
                "apps" -> inBackground(result, "apps_failed") {
                    CardListener.smsApps(this).let { sms ->
                        packageManager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
                            .filter { it.activityInfo.packageName !in sms }
                            .map { listOf(it.activityInfo.packageName, it.loadLabel(packageManager).toString()) }
                            .distinctBy { it[0] }
                    }
                }
                // Returns the app's icon as a PNG, or null if the app is not installed.
                "icon" -> result.success(runCatching {
                    val d = packageManager.getApplicationIcon(call.arguments as String)
                    val b = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888)
                    d.setBounds(0, 0, 96, 96)
                    d.draw(Canvas(b))
                    java.io.ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
                }.getOrNull())
                "smsApps" -> result.success(CardListener.smsApps(this).toList())
                // Asks to show notifications (Android 13 and later). Returns when the user answers.
                "askPostNotifications" -> if (Build.VERSION.SDK_INT < 33 ||
                    checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
                ) {
                    result.success(null)
                } else {
                    pendingNotify?.success(null)
                    pendingNotify = result
                    requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), ASK_NOTIFY)
                }
                // Returns false if no app can open the link.
                "openUrl" -> result.success(
                    try {
                        startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String)))
                        true
                    } catch (e: ActivityNotFoundException) {
                        false
                    }
                )
                // Opens the access switch of this app only (Android 11 and later), else the list of all apps.
                "openSettings" -> {
                    val list = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                    if (Build.VERSION.SDK_INT >= 30) {
                        try {
                            startActivity(
                                Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS).putExtra(
                                    Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                                    ComponentName(this, CardListener::class.java).flattenToString(),
                                ),
                            )
                        } catch (e: ActivityNotFoundException) {
                            startActivity(list)
                        }
                    } else {
                        startActivity(list)
                    }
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
                // Opens the Google document scanner, which finds and crops the receipt, then reads its text.
                // Returns the lines with their boxes and angles, or null when the user cancels.
                "scanReceipt" -> {
                    pendingScan?.success(null)
                    pendingScan = result
                    val options = GmsDocumentScannerOptions.Builder()
                        .setGalleryImportAllowed(true)
                        .setPageLimit(1)
                        .setResultFormats(GmsDocumentScannerOptions.RESULT_FORMAT_JPEG)
                        .build()
                    GmsDocumentScanning.getClient(options).getStartScanIntent(this)
                        .addOnSuccessListener {
                            try {
                                startIntentSenderForResult(it, SCAN, null, 0, 0, 0)
                            } catch (e: Exception) {
                                pendingScan = null
                                result.error("scan_failed", e.message, null)
                            }
                        }
                        .addOnFailureListener {
                            pendingScan = null
                            result.error("scan_failed", it.message, null)
                        }
                }
                else -> result.notImplemented()
            }
        }
    }

    // Lets Google Play offer a newer version, at most once a day, and download it while the app is in use.
    // Answers true when an update is ready to install. A copy that is not from Google Play gets false.
    private fun checkUpdate(result: MethodChannel.Result) {
        updates.appUpdateInfo.addOnFailureListener { result.success(false) }.addOnSuccessListener { info ->
            if (info.installStatus() == InstallStatus.DOWNLOADED) return@addOnSuccessListener result.success(true)
            val prefs = getPreferences(MODE_PRIVATE)
            val now = System.currentTimeMillis()
            if (info.updateAvailability() != UpdateAvailability.UPDATE_AVAILABLE ||
                !info.isUpdateTypeAllowed(AppUpdateType.FLEXIBLE) ||
                now - prefs.getLong("update_asked", 0) < 24 * 60 * 60 * 1000
            ) return@addOnSuccessListener result.success(false)
            prefs.edit().putLong("update_asked", now).apply()
            var listener: InstallStateUpdatedListener? = null
            fun answer(ready: Boolean) {
                updates.unregisterListener(listener ?: return) // only the first answer counts
                listener = null
                result.success(ready)
            }
            listener = InstallStateUpdatedListener {
                when (it.installStatus()) {
                    InstallStatus.DOWNLOADED -> answer(true)
                    InstallStatus.FAILED, InstallStatus.CANCELED -> answer(false)
                }
            }.also(updates::registerListener)
            updates.startUpdateFlow(info, this, AppUpdateOptions.defaultOptions(AppUpdateType.FLEXIBLE))
                .addOnSuccessListener { if (it != RESULT_OK) answer(false) }
                .addOnFailureListener { answer(false) }
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != ASK_NOTIFY) return
        pendingNotify?.success(null)
        pendingNotify = null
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
        if (requestCode == SCAN) {
            val result = pendingScan ?: return
            pendingScan = null
            val uri = GmsDocumentScanningResult.fromActivityResultIntent(data)?.pages?.firstOrNull()?.imageUri
                ?: return result.success(null)
            // The scanner's photo must not stay on the phone after its text is read.
            fun deletePhoto() = if (uri.scheme == "file") uri.path?.let { File(it).delete() } else null
            val image = try {
                InputImage.fromFilePath(this, uri)
            } catch (e: Exception) {
                deletePhoto()
                return result.error("read_failed", e.message, null)
            }
            TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS).process(image)
                .addOnCompleteListener { deletePhoto() }
                .addOnSuccessListener { text ->
                    result.success(text.textBlocks.flatMap { it.lines }.map { l ->
                        val b = l.boundingBox
                        mapOf(
                            "text" to l.text,
                            "box" to listOf(b?.left ?: 0, b?.top ?: 0, b?.right ?: 0, b?.bottom ?: 0),
                            "angle" to l.angle.toDouble(),
                        )
                    })
                }
                .addOnFailureListener { result.error("read_failed", it.message, null) }
            return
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
        // A file in cloud storage downloads while it is read.
        inBackground(result, "read_failed") {
            data?.data?.let { uri -> contentResolver.openInputStream(uri)?.use { it.readBytes().decodeToString() } }
        }
    }

    /// Runs slow [work] off the main thread, which draws the app, then answers with its value or its error.
    private fun inBackground(result: MethodChannel.Result, code: String, work: () -> Any?) {
        thread {
            val value = runCatching(work)
            runOnUiThread { value.fold({ result.success(it) }, { result.error(code, it.message, null) }) }
        }
    }
}
