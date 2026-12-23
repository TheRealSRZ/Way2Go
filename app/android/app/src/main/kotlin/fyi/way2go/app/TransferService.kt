package fyi.way2go.app

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Keeps Way2Go's process running while a transfer is in progress, so files keep moving with
 * the app in the background or the screen off. The transfer itself runs in the Rust core in
 * this process; this service only marks the process as doing user-visible work, shows the
 * progress notification and holds a CPU wake lock and a Wi-Fi lock.
 *
 * It runs only while the Dart side reports an active send or receive (see
 * `lib/src/android/background_transfers.dart`), never at other times, and is not exported.
 *
 * Type `connectedDevice`: the transfer is an exchange with another device over the local
 * network, which is what that type is for, and unlike `dataSync` it has no 6-hour daily cap on
 * Android 15+. Its runtime requirement (one of CHANGE_NETWORK_STATE, CHANGE_WIFI_STATE,
 * CHANGE_WIFI_MULTICAST_STATE, ...) is met by the multicast permission discovery already needs.
 */
class TransferService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action != ACTION_START) {
            // ACTION_STOP, or a restart without an intent: there is nothing to keep alive.
            shutDown()
            return START_NOT_STICKY
        }
        val notification = TransferNotifications.progress(
            this,
            intent.getStringExtra(EXTRA_TITLE).orEmpty(),
            intent.getStringExtra(EXTRA_TEXT).orEmpty(),
            intent.getIntExtra(EXTRA_PERCENT, -1).takeIf { it >= 0 },
        )
        if (!goForeground(notification)) {
            shutDown()
            return START_NOT_STICKY
        }
        isForeground = true
        acquireLocks()
        // If Android kills the process, the transfer is gone with it: don't restart.
        return START_NOT_STICKY
    }

    /** Android 15+ calls this if a time limit for the service type runs out. Stop at once. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        shutDown()
    }

    override fun onDestroy() {
        isForeground = false
        TransferNotifications.resetProgress()
        releaseLocks()
        super.onDestroy()
    }

    private fun goForeground(notification: android.app.Notification): Boolean =
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    TransferNotifications.TRANSFER_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
                )
            } else {
                startForeground(TransferNotifications.TRANSFER_ID, notification)
            }
            true
        } catch (_: IllegalStateException) {
            // ForegroundServiceStartNotAllowedException: the app is no longer allowed to.
            false
        } catch (_: SecurityException) {
            // A missing type permission. The manifest declares it, so this should not happen.
            false
        }

    private fun shutDown() {
        isForeground = false
        TransferNotifications.resetProgress()
        releaseLocks()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    /**
     * A partial wake lock keeps the CPU running with the screen off. Its timeout is a safety
     * net in case the service is never stopped; each new transfer starts it again.
     *
     * The Wi-Fi lock keeps the radio out of power saving, which otherwise slows transfers a lot.
     * Up to Android 13 the high-performance lock does this with the screen off. Android 14
     * made that mode do nothing; the low-latency mode that replaces it works only while the app
     * is on screen, which is still the most common case.
     */
    private fun acquireLocks() {
        val power = getSystemService(Context.POWER_SERVICE) as? PowerManager
        val wake = wakeLock ?: power?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG)
            ?.apply { setReferenceCounted(false) }
        wake?.acquire(MAX_LOCK_MS)
        wakeLock = wake

        if (wifiLock?.isHeld != true) {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            wifiLock = wifi?.createWifiLock(wifiLockMode(), WAKE_LOCK_TAG)?.apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    private fun releaseLocks() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        wifiLock?.let { if (it.isHeld) it.release() }
        wifiLock = null
    }

    @Suppress("DEPRECATION")
    private fun wifiLockMode(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            WifiManager.WIFI_MODE_FULL_LOW_LATENCY
        } else {
            WifiManager.WIFI_MODE_FULL_HIGH_PERF
        }

    companion object {
        private const val ACTION_START = "fyi.way2go.app.action.START_TRANSFER"
        private const val ACTION_STOP = "fyi.way2go.app.action.STOP_TRANSFER"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_TEXT = "text"
        private const val EXTRA_PERCENT = "percent"
        private const val WAKE_LOCK_TAG = "Way2Go:transfer"
        private const val MAX_LOCK_MS = 6 * 60 * 60 * 1000L

        /** Whether the service is running in the foreground, so its notification may be updated. */
        @Volatile
        var isForeground = false
            private set

        /**
         * Starts the service, or updates its notification if it is running. Returns false if
         * Android refused, for example because the app was already in the background.
         */
        fun start(context: Context, title: String, text: String, percent: Int?): Boolean {
            val intent = Intent(context, TransferService::class.java)
                .setAction(ACTION_START)
                .putExtra(EXTRA_TITLE, title)
                .putExtra(EXTRA_TEXT, text)
                .putExtra(EXTRA_PERCENT, percent ?: -1)
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                true
            } catch (_: IllegalStateException) {
                false
            } catch (_: SecurityException) {
                false
            }
        }

        /**
         * Stops the service. Sent as a command rather than with stopService, so it is handled
         * after any start still on its way: stopping a service before it has called
         * startForeground makes Android end the app.
         */
        fun stop(context: Context) {
            try {
                context.startService(
                    Intent(context, TransferService::class.java).setAction(ACTION_STOP),
                )
            } catch (_: IllegalStateException) {
                // The app is in the background and the service is not running: nothing to stop.
            }
        }
    }
}
