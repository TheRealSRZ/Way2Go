package fyi.way2go.app

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.PersistableBundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Copies text from another device and opens links in it, for `lib/src/text_tools.dart`. Both only
 * ever happen because the user pressed a button for it.
 */
object TextTools {
    private const val CHANNEL = "fyi.way2go.app/text"

    /** `ClipDescription.EXTRA_IS_SENSITIVE`, by name because Android 13 brought the constant. */
    private const val IS_SENSITIVE = "android.content.extra.IS_SENSITIVE"

    /** As `MAX_LINK_BYTES` in the core. */
    private const val MAX_LINK_CHARS = 2048

    /** Everything the core leaves in an address it checked: plain ASCII without spaces or quotes. */
    private val CHECKED_LINK =
        Regex("""https?://[A-Za-z0-9.\[\]:-]+/[A-Za-z0-9._~:/?#\[\]@!$&()*+,;=%-]*""")

    fun register(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "copy" -> result.success(copy(context, call.arguments as? String))
                "open" -> result.success(open(context, call.arguments as? String))
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Puts `text` on the clipboard, marked as sensitive: it may be a password, which Way2Go cannot
     * tell, and Android 13 and newer would otherwise show it on screen.
     */
    private fun copy(context: Context, text: String?): Boolean {
        if (text == null) return false
        val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
            ?: return false
        val clip = ClipData.newPlainText("Way2Go", text)
        clip.description.extras = PersistableBundle().apply { putBoolean(IS_SENSITIVE, true) }
        return try {
            clipboard.setPrimaryClip(clip)
            true
        } catch (_: RuntimeException) {
            // Some phones refuse, for example under a work policy.
            false
        }
    }

    /**
     * Opens a link that the core checked (`core/src/link.rs`) in the user's browser. Checked once
     * more here, in case anything else ever ends up in this call. Returns false when nothing
     * opened it.
     */
    private fun open(context: Context, address: String?): Boolean {
        if (address == null || address.length > MAX_LINK_CHARS) return false
        if (!CHECKED_LINK.matches(address)) return false
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(address))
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
