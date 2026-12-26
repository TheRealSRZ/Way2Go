package fyi.way2go.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * Android 17's permission to reach other devices on the local network, for
 * `lib/src/android/local_network.dart`. Without it Android drops everything Way2Go sends to them
 * and everything they send to Way2Go. Older versions have no such permission, and nothing is ever
 * asked there.
 *
 * Asks only when Dart says so: after the first-start guide, or for the button on the home screen.
 */
internal class LocalNetworkAccess :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler,
    PluginRegistry.RequestPermissionsResultListener {
    private var channel: MethodChannel? = null
    private var binding: ActivityPluginBinding? = null

    /** The call from Dart that waits for the user's answer. */
    private var waiting: MethodChannel.Result? = null
    private var askedAt = 0L

    override fun onAttachedToEngine(engine: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(engine.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(engine: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onAttachedToActivity(activity: ActivityPluginBinding) {
        binding = activity
        activity.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        binding?.removeRequestPermissionsResultListener(this)
        binding = null
        answer("denied")
    }

    override fun onReattachedToActivityForConfigChanges(activity: ActivityPluginBinding) =
        onAttachedToActivity(activity)

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "state" -> result.success(state())
            "request" -> request(result)
            "openSettings" -> result.success(openSettings())
            else -> result.notImplemented()
        }
    }

    /** `notNeeded`, `granted` or `missing`. */
    private fun state(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.CINNAMON_BUN) return "notNeeded"
        val granted = binding?.activity?.checkSelfPermission(PERMISSION) ==
            PackageManager.PERMISSION_GRANTED
        return if (granted) "granted" else "missing"
    }

    /**
     * Shows Android's question. The answer is `granted`, `denied`, or one of these, after which
     * only the settings help:
     * - `refused`: denied, and Android will not show the question again;
     * - `notAsked`: Android did not show the question at all this time.
     *
     * Android never shows two questions at once. If another one is open, for example about
     * notifications, this one is cut short and counts as `denied`.
     */
    private fun request(result: MethodChannel.Result) {
        val activity = binding?.activity
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.CINNAMON_BUN || state() == "granted") {
            result.success("granted")
        } else if (activity == null || waiting != null) {
            result.success("denied")
        } else {
            waiting = result
            askedAt = SystemClock.elapsedRealtime()
            activity.requestPermissions(arrayOf(PERMISSION), REQUEST)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST) return false
        val activity = binding?.activity
        answer(
            when {
                state() == "granted" -> "granted"
                // Empty: cut short by another question.
                activity == null || grantResults.isEmpty() -> "denied"
                // Android offers a chance to explain only while it is still willing to ask.
                activity.shouldShowRequestPermissionRationale(PERMISSION) -> "denied"
                // Faster than anyone can read and tap: there was nothing on screen.
                SystemClock.elapsedRealtime() - askedAt < SHORTEST_ANSWER_MS -> "notAsked"
                else -> "refused"
            },
        )
        return true
    }

    private fun answer(outcome: String) {
        waiting?.success(outcome)
        waiting = null
    }

    /** Opens Android's page about Way2Go, which has the permissions. Returns whether it did. */
    private fun openSettings(): Boolean {
        val activity: Activity = binding?.activity ?: return false
        return try {
            activity.startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", activity.packageName, null),
                ),
            )
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

    private companion object {
        const val CHANNEL = "fyi.way2go.app/local_network"

        // The name is compiled in, and used only on versions that know it.
        @SuppressLint("InlinedApi")
        const val PERMISSION = Manifest.permission.ACCESS_LOCAL_NETWORK
        const val REQUEST = 0x574C
        const val SHORTEST_ANSWER_MS = 400L
    }
}
