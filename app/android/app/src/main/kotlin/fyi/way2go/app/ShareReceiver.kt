package fyi.way2go.app

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * Takes the files, or else the text, other apps share to Way2Go and hands them to
 * `lib/src/handoff.dart`.
 *
 * A share gives this app short-lived read access to `content://` items, not file paths. The
 * transfer core reads files by path and may read them again when a transfer resumes, so each
 * item is first copied into a private staging folder in the app's cache. A copy is deleted when
 * Dart says its transfer is over, and anything left behind is deleted at the next start.
 *
 * Any app can send a share, so nothing in it is trusted:
 * - only `content://` items are read, never `file://`, and never one of Way2Go's own providers,
 *   which would let another app have Way2Go's private files sent out;
 * - names are cleaned and can never point outside the staging folder;
 * - copying stops before it fills the phone's storage;
 * - text stays in memory, is never logged, and is refused when it is too long.
 *
 * Nothing is sent until the user picks a device in Way2Go.
 */
class ShareReceiver(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val main = Handler(Looper.getMainLooper())

    /** Deletes copies. Never waits for another app, so that nothing keeps them from going away. */
    private val worker = Executors.newSingleThreadExecutor()
    private val root = File(context.cacheDir, "shared")

    /** Whatever is in [root] belongs to an earlier run. New copies wait until it is gone. */
    private val cleaned = worker.submit { root.deleteRecursively() }

    /** What Dart was last told, so that it can ask again once it is ready to listen. */
    private var current: Map<String, Any>? = null

    /** The share being copied or offered. Older copies stop as soon as this changes. */
    @Volatile
    private var currentId = 0

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "current" -> result.success(current)
                "discard" -> {
                    call.argument<Int>("id")?.let(::discard)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Starts on the files in `intent`, if it is a share. Returns whether it was one. */
    fun handle(intent: Intent?): Boolean {
        if (intent == null) return false
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return false
        // Reopening Way2Go from the recent apps list repeats the old intent.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return true

        val id = ++lastId
        currentId = id
        val items = streams(intent)
        if (items.isEmpty()) {
            val text = sharedText(intent)
            when {
                text.isNullOrBlank() -> report(id, "failed", mapOf("reason" to "noFiles"))
                isTooLong(text) -> report(id, "failed", mapOf("reason" to "textTooLong"))
                else -> report(id, "ready", mapOf("text" to text))
            }
            return true
        }
        report(id, "preparing", mapOf("count" to items.size))
        try {
            copiers.execute { stage(id, items) }
        } catch (_: RejectedExecutionException) {
            report(id, "failed", mapOf("reason" to "unreadable"))
        }
        return true
    }

    /** Stops listening and copying. The files are deleted at the next start. */
    fun close() {
        currentId = 0
        channel.setMethodCallHandler(null)
        worker.shutdown()
    }

    private fun discard(id: Int) {
        if (currentId == id) currentId = 0
        if (current?.get("id") == id) current = null
        onWorker { folder(id).deleteRecursively() }
    }

    /** Runs `task` off the main thread. Does nothing once [close] was called. */
    private fun onWorker(task: () -> Unit) {
        if (!worker.isShutdown) worker.execute(task)
    }

    private fun folder(id: Int) = File(root, id.toString())

    @Suppress("DEPRECATION")
    private fun streams(intent: Intent): List<Uri> = try {
        val many = intent.action == Intent.ACTION_SEND_MULTIPLE
        val found = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && many ->
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ->
                listOf(intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java))
            many -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            else -> listOf(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
        }
        found.orEmpty().filterIsInstance<Uri>().distinct().take(MAX_ITEMS)
    } catch (_: RuntimeException) {
        // Extras another app packed wrongly.
        emptyList()
    }

    /**
     * The text or link of a share without files, or null. Apps that share a page often put its
     * title in the subject; it goes above the text, but not above a lone link: that one stays as it
     * is, so that the other device can offer to open it.
     */
    private fun sharedText(intent: Intent): String? = try {
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.trim()
        val subject = intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT)?.toString()?.trim()
        when {
            text.isNullOrEmpty() -> subject
            subject.isNullOrEmpty() || text.contains(subject) || isLoneLink(text) -> text
            else -> "$subject\n\n$text"
        }
    } catch (_: RuntimeException) {
        // Extras another app packed wrongly.
        null
    }

    /** Copies `items` into the share's own folder. Runs on one of [copiers]. */
    private fun stage(id: Int, items: List<Uri>) {
        val dir = folder(id)
        val paths = ArrayList<String>()
        var skipped = 0
        try {
            cleaned.get()
            if (!dir.isDirectory && !dir.mkdirs()) throw IOException("no staging folder")
            val taken = HashSet<String>()
            val questions = ProviderQuestions()
            for (item in items) {
                if (currentId != id) throw Superseded()
                val file = try {
                    copy(id, item, dir, taken, questions)
                } catch (_: IOException) {
                    null
                } catch (_: RuntimeException) {
                    // SecurityException, or whatever else the other app's provider throws.
                    null
                }
                if (file == null) skipped++ else paths.add(file.absolutePath)
            }
            if (paths.isEmpty()) {
                dir.deleteRecursively()
                finish(id, "failed", mapOf("reason" to "unreadable"))
            } else {
                finish(id, "ready", mapOf("paths" to paths, "skipped" to skipped))
            }
        } catch (_: Superseded) {
            dir.deleteRecursively()
        } catch (_: NoSpace) {
            dir.deleteRecursively()
            finish(id, "failed", mapOf("reason" to "noSpace"))
        } catch (_: IOException) {
            dir.deleteRecursively()
            finish(id, "failed", mapOf("reason" to "unreadable"))
        }
    }

    /** Copies one item, or returns null if it may not be read. */
    private fun copy(
        id: Int,
        item: Uri,
        dir: File,
        taken: MutableSet<String>,
        questions: ProviderQuestions,
    ): File? {
        if (!isForeignContent(item)) return null
        val resolver = context.contentResolver
        val (name, size) = describe(resolver, item, questions)
        if (size > dir.usableSpace - SPACE_MARGIN) throw NoSpace()
        val target = File(dir, unique(name, taken))
        if (target.canonicalFile.parentFile != dir.canonicalFile) return null
        try {
            val input = resolver.openInputStream(item) ?: return null
            input.use { from ->
                target.outputStream().use { to ->
                    val buffer = ByteArray(BUFFER_BYTES)
                    while (true) {
                        val count = from.read(buffer)
                        if (count < 0) break
                        if (currentId != id) throw Superseded()
                        // The size an app claims may be missing or wrong.
                        if (dir.usableSpace < SPACE_MARGIN) throw NoSpace()
                        to.write(buffer, 0, count)
                    }
                }
            }
        } catch (e: IOException) {
            target.delete()
            throw e
        } catch (e: RuntimeException) {
            target.delete()
            throw e
        }
        FileDates.keep(resolver, item, target, questions)
        return target
    }

    /** Whether `item` is content of another app, the only thing a share may ask us to read. */
    private fun isForeignContent(item: Uri): Boolean {
        if (item.scheme != ContentResolver.SCHEME_CONTENT) return false
        // The authority may carry a user id: "0@authority".
        val authority = item.authority?.substringAfterLast('@')
        if (authority.isNullOrEmpty()) return false
        val owner = context.packageManager.resolveContentProvider(authority, 0)?.packageName
        return owner != context.packageName
    }

    /** The item's file name, made safe, and its size in bytes (0 when unknown). */
    private fun describe(
        resolver: ContentResolver,
        item: Uri,
        questions: ProviderQuestions,
    ): Pair<String, Long> {
        // Not every provider answers queries; the content itself may still be readable.
        val (name, size) = questions.ask(MAX_ANSWER_MS) { signal ->
            val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
            resolver.query(item, columns, null, null, null, signal)?.use { row ->
                if (!row.moveToFirst()) return@use null
                val nameAt = row.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeAt = row.getColumnIndex(OpenableColumns.SIZE)
                Pair(
                    if (nameAt >= 0) row.getString(nameAt) else null,
                    if (sizeAt >= 0 && !row.isNull(sizeAt)) row.getLong(sizeAt) else 0L,
                )
            }
        } ?: Pair(null, 0L)
        val clean = cleanName(name ?: item.lastPathSegment)
        if (clean.contains('.')) return clean to size
        val type = questions.ask(MAX_ANSWER_MS) { resolver.getType(item) }
        val extension = type?.let(MimeTypeMap.getSingleton()::getExtensionFromMimeType)
        return (if (extension == null) clean else "$clean.$extension") to size
    }

    private fun report(id: Int, status: String, details: Map<String, Any>) {
        val message = mapOf("id" to id, "status" to status) + details
        current = message
        channel.invokeMethod("share", message)
    }

    /** Reports the end of copying from another thread, unless the share was replaced or discarded. */
    private fun finish(id: Int, status: String, details: Map<String, Any>) {
        main.post {
            if (currentId == id) report(id, status, details) else discard(id)
        }
    }

    // Not IOExceptions, so that a single unreadable item does not swallow them.
    private class Superseded : Exception()

    private class NoSpace : Exception()

    internal companion object {
        private const val CHANNEL = "fyi.way2go.app/share"

        /** Never reused while the process lives, so an old share cannot touch a new one's files. */
        private var lastId = 0

        /** As many files as one transfer may hold. */
        private const val MAX_ITEMS = 10_000

        /** The longest to wait for a file's name and size: the file may be in a cloud. */
        private const val MAX_ANSWER_MS = 10_000L
        private const val BUFFER_BYTES = 256 * 1024

        /** Android's limit is 255 bytes; this leaves room for a number. */
        private const val MAX_NAME_BYTES = 240

        /** Longest text one transfer may hold, as `MAX_TEXT_BYTES` in the core. */
        private const val MAX_TEXT_BYTES = 64 * 1024

        /**
         * A thread for each share. The app that shares can keep one waiting for its file forever, and
         * that must not hold up the shares of others.
         */
        private val copiers = ThreadPoolExecutor(
            0,
            8,
            30,
            TimeUnit.SECONDS,
            SynchronousQueue(),
        ) { task -> Thread(task, "share-copier").apply { isDaemon = true } }

        /** Storage to leave free for the rest of the phone. */
        private const val SPACE_MARGIN = 200L * 1024 * 1024

        /**
         * Characters Windows or Android refuse in names, control characters, and the invisible
         * ones that reverse text and so can hide a file's real type.
         */
        private val UNSAFE =
            Regex("[\\u0000-\\u001f\\u007f-\\u009f\\u061c\\u200e\\u200f\\u202a-\\u202e\\u2066-\\u2069\"*:<>?|\\\\/]")

        /** Every character takes at least one byte, which spares encoding a huge text. */
        fun isTooLong(text: String): Boolean =
            text.length > MAX_TEXT_BYTES || text.toByteArray().size > MAX_TEXT_BYTES

        /** Only decides what to do with the subject; the receiving device checks links itself. */
        fun isLoneLink(text: String): Boolean =
            (text.startsWith("http://", true) || text.startsWith("https://", true)) &&
                text.none(Char::isWhitespace)

        /** `raw` as a plain file name: no folders, nothing unsafe, not too long, never empty. */
        fun cleanName(raw: String?): String {
            val name = raw.orEmpty()
                .substringAfterLast('/')
                .replace(UNSAFE, "_")
                .trim()
                .trimEnd('.', ' ')
            if (name.isEmpty() || name.all { it == '.' || it == '_' }) return "file"
            val dot = name.lastIndexOf('.')
            val extension = if (dot > 0 && name.length - dot <= 16) name.substring(dot) else ""
            // Every character takes at least one byte. Cut first, because the loop is slow for the very
            // long names that another app could make up.
            var stem = name.dropLast(extension.length).take(MAX_NAME_BYTES)
            if (stem.lastOrNull()?.isHighSurrogate() == true) stem = stem.dropLast(1)
            while ((stem + extension).toByteArray().size > MAX_NAME_BYTES) {
                stem = stem.dropLast(1)
                // Never leave half an emoji.
                if (stem.lastOrNull()?.isHighSurrogate() == true) stem = stem.dropLast(1)
            }
            return stem + extension
        }

        /** `name`, numbered if an earlier file took it. Windows ignores case, so this does too. */
        fun unique(name: String, taken: MutableSet<String>): String {
            val dot = name.lastIndexOf('.').takeIf { it > 0 } ?: name.length
            var candidate = name
            var number = 1
            while (!taken.add(candidate.lowercase())) {
                candidate = "${name.substring(0, dot)} ($number)${name.substring(dot)}"
                number++
            }
            return candidate
        }
    }
}
