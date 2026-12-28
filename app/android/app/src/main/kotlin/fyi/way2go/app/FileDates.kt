package fyi.way2go.app

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.DocumentsContract
import android.provider.MediaStore
import java.io.File
import java.io.IOException
import java.util.concurrent.Executors

/**
 * Gives copies in the app's cache the date of the file they were made from, so that the date goes
 * along to the other device. Android hands over the content of a file another app shares or the user
 * picks, and only its provider can tell when it was last changed.
 *
 * All of this is best effort: a copy whose original has no known date keeps its own.
 */
object FileDates {
    private const val DAY_MS = 24 * 60 * 60 * 1000L

    /** 1 January 1980. Anything before it is a date that was never set. */
    private const val EARLIEST_MS = 315_532_800_000L

    /**
     * The longest to spend on the dates of picked files: the user is waiting to send them. Less than
     * `AndroidPlatform.keepFileDates` waits, so that no date changes once a file is being sent.
     */
    private const val MAX_PICKED_MS = 8_000L

    /** The longest to wait for the date of one file. */
    private const val MAX_ITEM_MS = 3_000L

    /**
     * Where providers keep the date, and what turns it into milliseconds: when a document was
     * changed, when a photo, video or song was changed, and when a photo was taken, which is all the
     * photo picker tells.
     */
    @Suppress("InlinedApi")
    private val COLUMNS = listOf(
        DocumentsContract.Document.COLUMN_LAST_MODIFIED to 1L,
        MediaStore.MediaColumns.DATE_MODIFIED to 1000L,
        MediaStore.MediaColumns.DATE_TAKEN to 1L,
    )

    private val worker = Executors.newSingleThreadExecutor()

    /**
     * Gives `copy` the date of `original`, if its provider knows one and says so within `limitMs`.
     * Not on the main thread.
     */
    fun keep(
        resolver: ContentResolver,
        original: Uri,
        copy: File,
        questions: ProviderQuestions,
        limitMs: Long = MAX_ITEM_MS,
    ) {
        val date = questions.ask(limitMs) { dateOf(resolver, original, it) } ?: return
        try {
            copy.setLastModified(date)
        } catch (_: RuntimeException) {
            // SecurityException. The copy keeps its own date.
        }
    }

    /**
     * Does so for the copies the file picker made: `originals` has the address of each by the path
     * of its copy. Calls `done` on the main thread.
     *
     * Only touches files in the picker's own part of the cache.
     */
    fun keepPicked(context: Context, originals: Map<String, String>, done: () -> Unit) {
        val app = context.applicationContext
        worker.execute {
            val questions = ProviderQuestions()
            val end = SystemClock.elapsedRealtime() + MAX_PICKED_MS
            for ((path, original) in originals) {
                val left = end - SystemClock.elapsedRealtime()
                if (left <= 0) break
                val copy = pickedCopy(app, path) ?: continue
                val uri = Uri.parse(original)
                if (uri.scheme == ContentResolver.SCHEME_CONTENT) {
                    keep(app.contentResolver, uri, copy, questions, minOf(left, MAX_ITEM_MS))
                }
            }
            Handler(Looper.getMainLooper()).post(done)
        }
    }

    private fun pickedCopy(context: Context, path: String): File? = try {
        val file = File(path).canonicalFile
        val root = File(context.cacheDir, "file_picker").canonicalFile
        file.takeIf { it.startsWith(root) && it.isFile }
    } catch (_: IOException) {
        null
    }

    /** When `item` was last changed, in milliseconds since 1970, or null if that is not known. */
    private fun dateOf(resolver: ContentResolver, item: Uri, signal: CancellationSignal): Long? =
        COLUMNS.firstNotNullOfOrNull { (column, unit) ->
            query(resolver, item, column, unit, signal)
        }

    /**
     * One column at a time: many providers refuse the whole question if it names a column they do not
     * have, and others leave that column out.
     */
    private fun query(
        resolver: ContentResolver,
        item: Uri,
        column: String,
        unit: Long,
        signal: CancellationSignal,
    ): Long? {
        signal.throwIfCanceled()
        val value = try {
            resolver.query(item, arrayOf(column), null, null, null, signal)?.use { row ->
                val at = row.getColumnIndex(column)
                if (at < 0 || !row.moveToFirst() || row.isNull(at)) null else row.getLong(at)
            }
        } catch (_: RuntimeException) {
            // Whatever the other app's provider throws at a column it does not know.
            null
        } ?: return null
        val latest = System.currentTimeMillis() + DAY_MS
        // Compared before multiplying, which could overflow.
        if (value < EARLIEST_MS / unit || value > latest / unit) return null
        return value * unit
    }
}
