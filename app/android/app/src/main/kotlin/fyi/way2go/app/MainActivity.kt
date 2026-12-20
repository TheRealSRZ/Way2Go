package fyi.way2go.app

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Hosts the Flutter app and answers the small platform channel in `lib/src/platform.dart`:
 * the Wi-Fi multicast lock discovery needs, the phone's name and the Downloads folder.
 */
class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "acquireMulticastLock" -> {
                        acquireMulticastLock()
                        result.success(null)
                    }
                    "releaseMulticastLock" -> {
                        releaseMulticastLock()
                        result.success(null)
                    }
                    "deviceName" -> result.success(deviceName())
                    "publicDownloadsDir" -> result.success(publicDownloadsDir())
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        releaseMulticastLock()
        super.onDestroy()
    }

    /** Android drops incoming multicast packets unless an app holds this lock. */
    private fun acquireMulticastLock() {
        if (multicastLock?.isHeld == true) return
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            ?: return
        multicastLock = wifi.createMulticastLock("way2go-discovery").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun releaseMulticastLock() {
        multicastLock?.let { if (it.isHeld) it.release() }
        multicastLock = null
    }

    /** The name the user gave the phone in Settings, else its model. */
    private fun deviceName(): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N_MR1) {
            val named = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
            if (!named.isNullOrBlank()) return named
        }
        val model = Build.MODEL ?: ""
        val maker = Build.MANUFACTURER ?: ""
        return if (model.startsWith(maker, ignoreCase = true) || maker.isBlank()) {
            model
        } else {
            "${maker.replaceFirstChar { it.uppercase() }} $model"
        }
    }

    /**
     * The shared Downloads folder. From Android 11 apps may create files there by path
     * without a storage permission; older versions get null and use the app's own folder.
     */
    @Suppress("DEPRECATION")
    private fun publicDownloadsDir(): String? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                ?.absolutePath
        } else {
            null
        }

    private companion object {
        const val CHANNEL = "fyi.way2go.app/platform"
    }
}
