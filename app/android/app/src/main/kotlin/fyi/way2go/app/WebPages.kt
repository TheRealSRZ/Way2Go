package fyi.way2go.app

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Opens Way2Go's changelog in the user's browser, for `openChangelog` in
 * `lib/src/update_check.dart`. The address is fixed here and none is accepted from Dart, so
 * nothing that came from the network can choose what opens.
 */
object WebPages {
    private const val CHANNEL = "fyi.way2go.app/web"
    private const val CHANGELOG = "https://way2go.fyi/changelog"

    fun register(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "openChangelog" -> result.success(openChangelog(context))
                else -> result.notImplemented()
            }
        }
    }

    /** Returns false when the phone has no browser, or does not allow Way2Go to open it. */
    private fun openChangelog(context: Context): Boolean {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(CHANGELOG))
            .addCategory(Intent.CATEGORY_BROWSABLE)
            // In the browser's own task, not on top of Way2Go's.
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }
}
