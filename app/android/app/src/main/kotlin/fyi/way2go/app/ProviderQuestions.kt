package fyi.way2go.app

import android.os.CancellationSignal
import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

/**
 * Asks the content providers of other apps about their files, for one share or one pick.
 *
 * A provider is another app's code, so it may fail, or never answer. Each question therefore runs on
 * a thread of its own, and is given up after a while. Once a few of them went unanswered no more are
 * asked, so that a transfer of many files does not wait for each.
 */
class ProviderQuestions {
    private var unanswered = 0

    /**
     * What `question` finds out, or null if it fails, if there is no answer within `limitMs`, or if
     * asking is given up. Waits, so not on the main thread.
     *
     * `question` should hand on its signal: that is what ends it when it takes too long. One that
     * does not listen keeps its thread, which is why there are only [MAX_THREADS].
     */
    fun <T> ask(limitMs: Long, question: (CancellationSignal) -> T?): T? {
        if (limitMs <= 0 || unanswered >= MAX_UNANSWERED) return null
        val signal = CancellationSignal()
        val answer = try {
            threads.submit(Callable { question(signal) })
        } catch (_: RejectedExecutionException) {
            return null
        }
        return try {
            answer.get(limitMs, TimeUnit.MILLISECONDS)
        } catch (_: ExecutionException) {
            // Whatever the other app's provider throws.
            null
        } catch (_: TimeoutException) {
            unanswered++
            signal.cancel()
            null
        }
    }

    private companion object {
        private const val MAX_UNANSWERED = 3
        private const val MAX_THREADS = 12

        private val threads = ThreadPoolExecutor(
            0,
            MAX_THREADS,
            30,
            TimeUnit.SECONDS,
            SynchronousQueue(),
        ) { task -> Thread(task, "provider-question").apply { isDaemon = true } }
    }
}
