package io.github.ethancharles02.finance_viewer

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
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification

class CardListener : NotificationListenerService() {
    // Also saves the alerts that were posted while the listener was off. The UNIQUE key skips duplicates.
    override fun onListenerConnected() = activeNotifications.orEmpty().forEach(::onNotificationPosted)

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val debug = applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        // Debug builds also accept `adb shell cmd notification post`, for testing without a purchase.
        if (sbn.packageName !in PACKAGES && !(debug && sbn.packageName == "com.android.shell")) return
        // Android adds an empty summary when an app shows several notifications.
        if (sbn.notification.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val extras = sbn.notification.extras
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
        val id = openDb(this).use {
            it.insertWithOnConflict("raw_notifications", null, ContentValues().apply {
                put("package", sbn.packageName)
                put("notif_key", sbn.key)
                put("title", title)
                put("text", text)
                put("big_text", bigText)
                put("posted_at", sbn.postTime)
            }, SQLiteDatabase.CONFLICT_IGNORE)
        }
        // Like the parser, only an alert with a dollar amount can be a purchase.
        if (id != -1L && listOf(title, text, bigText).any { it?.contains('$') == true }) updateNotice(this, alert = true)
    }

    companion object {
        val PACKAGES = setOf("com.discoverfinancial.mobile")

        private const val NOTICE_ID = 1

        // Shows how many purchases are not opened yet. Without [alert], it only updates a notice that is shown.
        fun updateNotice(context: Context, alert: Boolean) {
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
            }.getOrDefault(0L)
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
