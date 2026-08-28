package com.wep56.shelly_android

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity, not FlutterActivity: local_auth shows the
// androidx.biometric prompt as a fragment and requires a FragmentActivity host.
class MainActivity : FlutterFragmentActivity() {
    private companion object {
        const val CHANNEL = "com.wep56.shelly_android/background"
        const val PERMISSION_REQUEST_CODE = 1301
    }

    private var channel: MethodChannel? = null

    /** Pending `requestNotificationPermission` call, completed from the callback. */
    private var permissionResult: MethodChannel.Result? = null
    private var receiver: BroadcastReceiver? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        this.channel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "isServiceRunning" -> result.success(SessionForegroundService.isRunning)

                "hasNotificationPermission" ->
                    result.success(SessionForegroundService.notificationsAllowed(this))

                "requestNotificationPermission" -> requestNotificationPermission(result)

                "startService" -> {
                    startSessionService(null, null)
                    result.success(null)
                }

                "updateSessions" -> {
                    startSessionService(
                        SessionForegroundService.ACTION_UPDATE_SESSIONS,
                        call.arguments as String,
                    )
                    result.success(null)
                }

                "stopService" -> {
                    stopService(Intent(this, SessionForegroundService::class.java))
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
        registerSessionReceiver(channel)
    }

    override fun onDestroy() {
        receiver?.let { unregisterReceiver(it) }
        receiver = null
        channel = null
        super.onDestroy()
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (SessionForegroundService.notificationsAllowed(this)) {
            result.success(true)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            // Below API 33 there is no runtime permission: notifications are off
            // because the user turned the app's channel off in system settings,
            // which only they can undo.
            result.success(false)
            return
        }
        permissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            PERMISSION_REQUEST_CODE,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERMISSION_REQUEST_CODE) return
        val result = permissionResult ?: return
        permissionResult = null
        result.success(
            grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED,
        )
    }

    private fun startSessionService(action: String?, payload: String?) {
        val intent = Intent(this, SessionForegroundService::class.java)
        if (action != null) intent.action = action
        if (payload != null) {
            intent.putExtra(SessionForegroundService.EXTRA_PAYLOAD, payload)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    /**
     * The notification actions go to the service, which broadcasts back here.
     * Routing them through the activity instead of an activity PendingIntent
     * keeps "断开" from yanking the app to the foreground.
     */
    private fun registerSessionReceiver(channel: MethodChannel) {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                when (intent?.action) {
                    SessionForegroundService.BROADCAST_STOP_ALL ->
                        channel.invokeMethod("stopAllConnections", null)

                    SessionForegroundService.BROADCAST_DISCONNECT -> channel.invokeMethod(
                        "disconnectSession",
                        mapOf(
                            "id" to intent.getStringExtra(
                                SessionForegroundService.EXTRA_SESSION_ID,
                            ),
                        ),
                    )
                }
            }
        }
        this.receiver = receiver
        val filter = IntentFilter().apply {
            addAction(SessionForegroundService.BROADCAST_STOP_ALL)
            addAction(SessionForegroundService.BROADCAST_DISCONNECT)
        }
        ContextCompat.registerReceiver(
            this,
            receiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }
}
