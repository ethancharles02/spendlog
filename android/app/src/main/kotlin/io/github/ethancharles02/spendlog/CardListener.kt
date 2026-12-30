package io.github.ethancharles02.spendlog

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.database.DatabaseUtils
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Telephony
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class CardListener : NotificationListenerService() {
    private var engine: FlutterEngine? = null // runs uploadInBackground() in main.dart
    private var again = false // an alert came while the engine ran

    // Also saves the alerts that were posted while the listener was off. Alerts saved before are skipped.
    override fun onListenerConnected() = activeNotifications.orEmpty().forEach(::onNotificationPosted)

    override fun onNotificationPosted(sbn: StatusBarNotification) = dbThread.execute { save(sbn) }

    private fun save(sbn: StatusBarNotification) {
        val debug = applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        // Debug builds also accept `adb shell cmd notification post`, for testing without a purchase.
        if (sbn.packageName !in packages() && !(debug && sbn.packageName == "com.android.shell")) return
        if (sbn.packageName in smsApps(this)) return
        // Android adds an empty summary when an app shows several notifications.
        if (sbn.notification.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val extras = sbn.notification.extras
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
        // Like the parser, only an alert with a dollar amount can be a purchase. Other notifications are not kept.
        if (listOf(title, text, bigText).none { it?.contains('$') == true }) return
        val id = openDb(this).use {
            // The import clears the text, so the UNIQUE key cannot find an imported alert. A second import
            // would write the purchase again and lose its category.
            val where = "notif_key = ? AND posted_at = ?"
            if (DatabaseUtils.queryNumEntries(it, "raw_notifications", where, arrayOf(sbn.key, "${sbn.postTime}")) > 0) return
            it.insertWithOnConflict("raw_notifications", null, ContentValues().apply {
                put("package", sbn.packageName)
                put("notif_key", sbn.key)
                put("title", title)
                put("text", text)
                put("big_text", bigText)
                put("posted_at", sbn.postTime)
            }, SQLiteDatabase.CONFLICT_IGNORE)
        }
        if (id != -1L) {
            updateNotice(this, alert = true)
            Handler(Looper.getMainLooper()).post { upload() }
        }
    }

    // Sends new purchases to the cloud without the app's screen, with the Dart code of the app.
    private fun upload() {
        if (engine != null) {
            again = true
            return
        }
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(applicationContext)
        loader.ensureInitializationComplete(applicationContext, null)
        val e = FlutterEngine(applicationContext)
        engine = e
        MethodChannel(e.dartExecutor.binaryMessenger, "platform").setMethodCallHandler { call, result ->
            when (call.method) {
                "updateNotice" -> refreshNotice(this, result)
                "done" -> {
                    result.success(null)
                    Handler(Looper.getMainLooper()).post { finish(e) }
                }
                else -> result.notImplemented()
            }
        }
        e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "uploadInBackground"))
        // If the Dart code hangs, later alerts must still be able to start an upload.
        Handler(Looper.getMainLooper()).postDelayed({ finish(e) }, 60_000)
    }

    private fun finish(e: FlutterEngine) {
        if (engine !== e) return
        e.destroy()
        engine = null
        if (again) {
            again = false
            upload()
        }
    }

    // The apps turned on in the app, or none when listening is off.
    private fun packages(): Set<String> = runCatching {
        openDb(this).use { db ->
            db.rawQuery(
                "SELECT package FROM listen_apps WHERE enabled = 1 AND " +
                    "NOT EXISTS (SELECT 1 FROM meta WHERE key = 'listening_off' AND value = 1)",
                null,
            ).use { c ->
                buildSet { while (c.moveToNext()) add(c.getString(0)) }
            }
        }
    }.getOrElse {
        // Before the app makes its tables, only Discover. Any other error captures nothing, so a switch that is off stays off.
        if (it.message?.contains("no such") == true) setOf("com.discoverfinancial.mobile") else emptySet()
    }

    companion object {
        // Reads and writes finance.db. Never the main thread: a transaction of the Dart code needs that thread to end,
        // so a wait for its lock there froze the app until the wait timed out.
        private val dbThread = Executors.newSingleThreadExecutor()

        // Updates a notice that is shown, then answers the Dart code.
        fun refreshNotice(context: Context, result: MethodChannel.Result) = dbThread.execute {
            updateNotice(context, alert = false)
            Handler(Looper.getMainLooper()).post { result.success(null) }
        }

        // Text messaging apps. Play does not permit reading text messages through their notifications.
        fun smsApps(context: Context): Set<String> =
            context.packageManager.queryIntentActivities(Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:")), 0)
                .map { it.activityInfo.packageName }
                .toSet() + listOfNotNull(Telephony.Sms.getDefaultSmsPackage(context))

        private const val NOTICE_ID = 1

        // Shows how many purchases are not opened yet. Without [alert], it only updates a notice that is shown.
        private fun updateNotice(context: Context, alert: Boolean) {
            val count = runCatching {
                openDb(context).use {
                    DatabaseUtils.longForQuery(
                        it,
                        """SELECT IFNULL((SELECT value FROM meta WHERE key = 'unseen'), 0) + (SELECT count(*) FROM raw_notifications
                            WHERE id > IFNULL((SELECT value FROM meta WHERE key = 'last_raw_id'), 0)
                            AND (title LIKE '%$%' OR text LIKE '%$%' OR big_text LIKE '%$%'))""",
                        null,
                    )
                }
            }.getOrElse { return } // unknown, so the notice stays as it is
            val manager = context.getSystemService(NotificationManager::class.java)
            if (count == 0L) return manager.cancel(NOTICE_ID)
            if (!alert && manager.activeNotifications.none { it.id == NOTICE_ID }) return
            manager.createNotificationChannel(
                NotificationChannel("new_purchases", "New purchases", NotificationManager.IMPORTANCE_DEFAULT)
            )
            val open = PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE
            )
            manager.notify(
                NOTICE_ID,
                Notification.Builder(context, "new_purchases")
                    .setSmallIcon(R.drawable.ic_notify)
                    .setContentTitle(if (count == 1L) "New purchase logged" else "$count new purchases logged")
                    .setContentText("Tap to review")
                    .setContentIntent(open)
                    .setAutoCancel(true)
                    .setOnlyAlertOnce(!alert)
                    .build(),
            )
        }

        fun openDb(context: Context): SQLiteDatabase =
            context.openOrCreateDatabase("finance.db", Context.MODE_PRIVATE, null).apply {
                execSQL(
                    """CREATE TABLE IF NOT EXISTS raw_notifications (
                        id INTEGER PRIMARY KEY, package TEXT, notif_key TEXT, title TEXT,
                        text TEXT, big_text TEXT, posted_at INTEGER,
                        UNIQUE (notif_key, title, text))"""
                )
            }
    }
}
