package fyi.way2go.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build

/**
 * Way2Go's notifications: the ongoing one while a transfer runs (it belongs to
 * [TransferService]), the one about an incoming offer while the app is in the background, and
 * those that tell the user how a transfer ended.
 *
 * Built with the framework's own [Notification.Builder] so the app needs no extra library.
 * Titles and texts come from the Dart side and may contain a device name another device chose,
 * so they are cleaned and shortened here as well as in Dart.
 */
internal object TransferNotifications {
    const val TRANSFER_CHANNEL = "transfers.popup"
    const val OFFER_CHANNEL = "offers"
    const val FINISHED_CHANNEL = "finished.popup"

    /**
     * The channels up to 0.3.1. Their importance was too low for a notification to pop up, and
     * Android never lets an app raise the importance of a channel, so others took their place.
     */
    private val OLD_CHANNELS = listOf("transfers", "finished")

    /** Any group will do to keep a notification from popping up; see [progress]. */
    private const val QUIET_GROUP = "quiet"

    const val TRANSFER_ID = 1
    const val OFFER_ID = 2

    /** Several transfers can finish while the app is away; the oldest notice makes way. */
    private const val FIRST_FINISHED_ID = 10
    private const val MAX_FINISHED = 5
    private var finishedCount = 0

    /** Whether the notification of the running transfer has popped up. */
    private var progressPoppedUp = false

    private const val MAX_TITLE = 80
    private const val MAX_TEXT = 160

    /** Offers time out in the core well before this; a stale notification removes itself. */
    private const val OFFER_TIMEOUT_MS = 2 * 60 * 1000L

    /** Creates the channels, or puts their names in the current language. */
    fun createChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val texts = AppLanguage.localized(context)
        val transfers = NotificationChannel(
            TRANSFER_CHANNEL,
            texts.getString(R.string.channel_transfers_name),
            // Pops up only with a high importance. It makes no sound: the end of a transfer does.
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = texts.getString(R.string.channel_transfers_description)
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        }
        val offers = NotificationChannel(
            OFFER_CHANNEL,
            texts.getString(R.string.channel_offers_name),
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = texts.getString(R.string.channel_offers_description)
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        }
        val finished = NotificationChannel(
            FINISHED_CHANNEL,
            texts.getString(R.string.channel_finished_name),
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = texts.getString(R.string.channel_finished_description)
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        }
        manager.createNotificationChannels(listOf(transfers, offers, finished))
        OLD_CHANNELS.forEach(manager::deleteNotificationChannel)
    }

    /**
     * The ongoing transfer notification. [percent] null shows a moving bar, for example
     * while waiting for the receiver to accept.
     *
     * It pops up once per run of the service, when files start to move, and not before: until
     * then the user is busy in the app, comparing codes. Call [resetProgress] after each run.
     */
    fun progress(context: Context, title: String, text: String, percent: Int?): Notification {
        val builder = builder(context, TRANSFER_CHANNEL)
            .setContentTitle(clean(title, MAX_TITLE))
            .setContentText(clean(text, MAX_TEXT))
            .setOngoing(true)
            .setOnlyAlertOnce(progressPoppedUp)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(
                publicVersion(context, TRANSFER_CHANNEL, R.string.transfer_public_title, null),
            )
            .setContentIntent(openApp(context))
        if (percent == null) {
            builder.setProgress(0, 0, true)
        } else {
            builder.setProgress(100, percent.coerceIn(0, 100), false)
        }
        if (percent != null) {
            progressPoppedUp = true
        } else if (!progressPoppedUp && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            // Leaves popping up to a summary of the group, which there is not. This is how
            // AndroidX's setSilent keeps one notification of a channel quiet.
            builder.setGroup(QUIET_GROUP)
                .setGroupAlertBehavior(Notification.GROUP_ALERT_SUMMARY)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Show it straight away rather than after Android's usual 10 second delay.
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    /** Lets the next [progress] notification pop up again. */
    fun resetProgress() {
        progressPoppedUp = false
    }

    /**
     * Tells the user that a device wants to send files. Tapping it only opens the app, where
     * the accept prompt shows the verification code: there is deliberately no Accept button
     * here, because the user must compare the code before accepting.
     */
    @Suppress("DEPRECATION")
    fun offer(context: Context, title: String, text: String): Notification {
        val builder = builder(context, OFFER_CHANNEL)
            .setContentTitle(clean(title, MAX_TITLE))
            .setContentText(clean(text, MAX_TEXT))
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(
                publicVersion(
                    context,
                    OFFER_CHANNEL,
                    R.string.offer_public_title,
                    R.string.offer_public_text,
                ),
            )
            .setContentIntent(openApp(context))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            builder.setTimeoutAfter(OFFER_TIMEOUT_MS)
        } else {
            // Before channels, priority and defaults decide whether it pops up.
            builder.setPriority(Notification.PRIORITY_HIGH)
                .setDefaults(Notification.DEFAULT_ALL)
        }
        return builder.build()
    }

    /** Tells the user how a transfer ended. Tapping it opens the app. */
    @Suppress("DEPRECATION")
    fun showFinished(context: Context, title: String, text: String) {
        val builder = builder(context, FINISHED_CHANNEL)
            .setContentTitle(clean(title, MAX_TITLE))
            .setContentText(clean(text, MAX_TEXT))
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(
                publicVersion(context, FINISHED_CHANNEL, R.string.finished_public_title, null),
            )
            .setContentIntent(openApp(context))
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            builder.setPriority(Notification.PRIORITY_HIGH)
                .setDefaults(Notification.DEFAULT_ALL)
        }
        notify(context, FIRST_FINISHED_ID + finishedCount % MAX_FINISHED, builder.build())
        finishedCount++
    }

    /** Removes what [showFinished] posted. */
    fun cancelFinished(context: Context) {
        for (i in 0 until MAX_FINISHED) cancel(context, FIRST_FINISHED_ID + i)
    }

    /** Whether the user lets Way2Go show notifications at all. */
    fun allowed(context: Context): Boolean {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        return manager?.areNotificationsEnabled() ?: true
    }

    /** Posts or replaces a notification. Does nothing if the user turned notifications off. */
    fun notify(context: Context, id: Int, notification: Notification) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        try {
            manager?.notify(id, notification)
        } catch (_: SecurityException) {
            // Android 13+ without the notification permission.
        }
    }

    /** Removes a notification, if it is showing. */
    fun cancel(context: Context, id: Int) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        manager?.cancel(id)
    }

    @Suppress("DEPRECATION")
    private fun builder(context: Context, channel: String): Notification.Builder {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, channel)
        } else {
            Notification.Builder(context)
        }
        return builder.setSmallIcon(R.drawable.ic_stat_way2go)
    }

    /** What the lock screen shows instead: no device names or file details. */
    private fun publicVersion(
        context: Context,
        channel: String,
        title: Int,
        text: Int?,
    ): Notification {
        val texts = AppLanguage.localized(context)
        val builder = builder(context, channel).setContentTitle(texts.getString(title))
        if (text != null) builder.setContentText(texts.getString(text))
        return builder.build()
    }

    /**
     * Brings Way2Go's existing task to the front, as the launcher icon does. The intent is
     * explicit and the PendingIntent immutable, so no other app can redirect or change it.
     */
    private fun openApp(context: Context): PendingIntent {
        val intent = Intent(context, MainActivity::class.java)
            .setAction(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(
            context,
            0,
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    /**
     * Drops control and invisible formatting characters (which could reorder the text shown,
     * for example right-to-left overrides in a device name) and caps the length.
     */
    fun clean(value: String, maxChars: Int): String {
        val out = StringBuilder()
        var count = 0
        var i = 0
        while (i < value.length && count < maxChars) {
            val codePoint = value.codePointAt(i)
            i += Character.charCount(codePoint)
            if (Character.isWhitespace(codePoint)) {
                // Line breaks and tabs: one line of text, single spaces.
                if (out.isNotEmpty() && out.last() != ' ') {
                    out.append(' ')
                    count++
                }
                continue
            }
            val type = Character.getType(codePoint)
            if (Character.isISOControl(codePoint) ||
                type == Character.FORMAT.toInt() ||
                type == Character.SURROGATE.toInt() ||
                type == Character.PRIVATE_USE.toInt()
            ) {
                continue
            }
            out.appendCodePoint(codePoint)
            count++
        }
        if (i < value.length) {
            // Cut off: show that something is missing.
            if (out.isNotEmpty()) out.setLength(out.offsetByCodePoints(0, count - 1))
            out.append('\u2026')
        }
        return out.toString().trim()
    }
}
