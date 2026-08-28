package com.wep56.shelly_android

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import org.json.JSONObject

/**
 * Keeps the process (and therefore the Dart isolate that owns the SSH sockets)
 * scheduled while the app sits in the background.
 *
 * The service holds no session state of its own: everything it shows comes from
 * the [ACTION_UPDATE_SESSIONS] payload the Dart session registry pushes on every
 * change. That is deliberate — the sessions only exist inside this process, so a
 * service that outlived it would have nothing left to keep alive.
 */
class SessionForegroundService : Service() {
    companion object {
        /** Read from the platform channel to answer `isServiceRunning`. */
        @Volatile
        var isRunning = false

        const val ACTION_UPDATE_SESSIONS = "com.wep56.shelly_android.action.UPDATE_SESSIONS"
        const val ACTION_STOP_ALL = "com.wep56.shelly_android.action.STOP_ALL"
        const val ACTION_DISCONNECT = "com.wep56.shelly_android.action.DISCONNECT"

        /** Same-process broadcasts the activity turns back into channel calls. */
        const val BROADCAST_STOP_ALL = "com.wep56.shelly_android.STOP_ALL_CONNECTIONS"
        const val BROADCAST_DISCONNECT = "com.wep56.shelly_android.DISCONNECT_SESSION"

        const val EXTRA_PAYLOAD = "payload"
        const val EXTRA_SESSION_ID = "session_id"

        private const val CHANNEL_ID = "shelly_sessions"
        private const val NOTIFICATION_ID = 1000

        /** Distinct request codes so the actions get distinct PendingIntents. */
        private const val REQUEST_CONTENT = 1
        private const val REQUEST_STOP_ALL = 2
        private const val REQUEST_DISCONNECT = 3

        /** Beyond this the notification folds into a "还有 N 个会话" line. */
        private const val MAX_INBOX_LINES = 5

        /**
         * Both halves matter: API 33+ gates posting behind a runtime permission,
         * and on every version the user can switch the app's notifications off
         * from system settings.
         */
        fun notificationsAllowed(context: Context): Boolean {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.POST_NOTIFICATIONS,
                ) != PackageManager.PERMISSION_GRANTED
            ) {
                return false
            }
            return NotificationManagerCompat.from(context).areNotificationsEnabled()
        }
    }

    private data class SessionItem(
        val id: String,
        val title: String,
        val subtitle: String,
        val startWhen: Long,
        val status: String,
    )

    private var foreground = false

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        NotificationManagerCompat.from(this).createNotificationChannel(
            NotificationChannelCompat.Builder(
                CHANNEL_ID,
                NotificationManagerCompat.IMPORTANCE_LOW,
            )
                .setName("SSH 会话")
                .setDescription("后台保持连接时的常驻通知")
                .setShowBadge(false)
                .build(),
        )
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // A foreground service cannot exist without its notification, so missing
        // POST_NOTIFICATIONS means stopping outright instead of pretending the
        // sessions are kept alive. Dart notices through `isServiceRunning` /
        // `hasNotificationPermission` and tells the user.
        if (!notificationsAllowed(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        when (intent?.action) {
            ACTION_STOP_ALL -> {
                sendBroadcast(Intent(BROADCAST_STOP_ALL).setPackage(packageName))
                shutdown()
            }

            ACTION_DISCONNECT -> sendBroadcast(
                Intent(BROADCAST_DISCONNECT)
                    .setPackage(packageName)
                    .putExtra(EXTRA_SESSION_ID, intent.getStringExtra(EXTRA_SESSION_ID)),
            )

            ACTION_UPDATE_SESSIONS -> {
                val sessions = parseSessions(intent.getStringExtra(EXTRA_PAYLOAD))
                if (sessions.isEmpty()) shutdown() else post(sessions)
            }

            // Plain start: show a placeholder until the registry pushes its
            // first payload, because startForeground has a 5 s deadline.
            else -> post(emptyList())
        }
        // The sessions live in this process. A service resurrected on its own
        // would post an ongoing notification for connections that no longer
        // exist — exactly the stale notification 2.3 forbids.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        super.onDestroy()
    }

    private fun shutdown() {
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        foreground = false
        stopSelf()
    }

    private fun post(sessions: List<SessionItem>) {
        val notification = buildNotification(sessions)
        if (foreground) {
            getSystemService(NotificationManager::class.java)
                .notify(NOTIFICATION_ID, notification)
            return
        }
        ServiceCompat.startForeground(
            this,
            NOTIFICATION_ID,
            notification,
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
        )
        foreground = true
    }

    private fun buildNotification(sessions: List<SessionItem>): Notification {
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(
                PendingIntent.getActivity(
                    this,
                    REQUEST_CONTENT,
                    Intent(this, MainActivity::class.java),
                    PendingIntent.FLAG_IMMUTABLE,
                ),
            )

        when (sessions.size) {
            0 -> builder
                .setContentTitle("Shelly")
                .setContentText("正在准备会话")

            1 -> {
                val session = sessions.first()
                builder
                    .setContentTitle(session.title)
                    .setContentText("${session.subtitle} · ${session.status}")
                    .setWhen(session.startWhen)
                    .setUsesChronometer(true)
                    .addAction(
                        0,
                        "断开",
                        service(
                            REQUEST_DISCONNECT,
                            Intent(this, SessionForegroundService::class.java)
                                .setAction(ACTION_DISCONNECT)
                                .putExtra(EXTRA_SESSION_ID, session.id),
                        ),
                    )
            }

            else -> {
                val style = NotificationCompat.InboxStyle()
                for (session in sessions.take(MAX_INBOX_LINES)) {
                    style.addLine("${session.title} · ${session.subtitle} · ${session.status}")
                }
                if (sessions.size > MAX_INBOX_LINES) {
                    style.addLine("还有 ${sessions.size - MAX_INBOX_LINES} 个会话")
                }
                builder
                    .setContentTitle("Shelly · ${sessions.size} 个会话")
                    .setContentText("SSH 连接保持中")
                    .setWhen(sessions.minOf { it.startWhen })
                    .setUsesChronometer(true)
                    .setStyle(style)
            }
        }

        if (sessions.isNotEmpty()) {
            builder.addAction(
                0,
                "全部断开",
                service(
                    REQUEST_STOP_ALL,
                    Intent(this, SessionForegroundService::class.java)
                        .setAction(ACTION_STOP_ALL),
                ),
            )
        }
        return builder.build()
    }

    private fun service(requestCode: Int, intent: Intent): PendingIntent = PendingIntent.getService(
        this,
        requestCode,
        intent,
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    /**
     * Reads the `{"sessions":[…]}` payload written by the Dart registry. Only the
     * host name and `user@host:port` reach the notification — no commands, paths
     * or secrets, because this text also shows on the lock screen.
     */
    private fun parseSessions(payload: String?): List<SessionItem> {
        if (payload == null) return emptyList()
        val array = JSONObject(payload).getJSONArray("sessions")
        return (0 until array.length()).map { index ->
            val item = array.getJSONObject(index)
            SessionItem(
                id = item.getString("id"),
                title = item.getString("title"),
                subtitle = item.getString("subtitle"),
                startWhen = item.getLong("startTimeMs"),
                status = item.getString("status"),
            )
        }
    }
}
