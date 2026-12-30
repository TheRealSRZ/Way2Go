package fyi.way2go.app

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Hosts the Flutter app and answers the small platform channel in `lib/src/platform.dart`:
 * the Wi-Fi multicast lock discovery needs, the phone's name, the Downloads folder, the
 * background transfer service and its notifications, media scanning of received files, the dates
 * of picked files ([FileDates]), and the app's language.
 * Files and text shared from other apps go to [ShareReceiver], [WebPages] opens the changelog, and
 * [TextTools] copies received text and opens links in it.
 */
class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null

    /** Files other apps share to Way2Go. */
    private var shares: ShareReceiver? = null

    /** Whether the app is on screen, where the accept prompt is already showing. */
    private var resumed = false

    /** Whether Dart asked for the transfer service and has not stopped it yet. */
    private var transferServiceWanted = false

    /** Ask for the notification permission at most once per run. */
    private var askedForNotifications = false

    /** Whether Android's question about notifications has no answer yet. */
    private var notificationAnswerPending = false

    /** What the user has not seen because that question had no answer yet. */
    private var latestProgress: MethodCall? = null
    private val missedFinished = mutableListOf<MethodCall>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        TransferNotifications.createChannels(applicationContext)
        shares = ShareReceiver(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        WebPages.register(this, flutterEngine.dartExecutor.binaryMessenger)
        TextTools.register(this, flutterEngine.dartExecutor.binaryMessenger)
        flutterEngine.plugins.add(QrScannerPlugin())
        flutterEngine.plugins.add(LocalNetworkAccess())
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
                    "startTransferService" -> result.success(startTransferService(call))
                    "updateTransferService" -> {
                        updateTransferService(call)
                        result.success(null)
                    }
                    "stopTransferService" -> {
                        stopTransferService()
                        result.success(null)
                    }
                    "showIncomingOffer" -> result.success(showIncomingOffer(call))
                    "cancelIncomingOffer" -> {
                        TransferNotifications.cancel(this, TransferNotifications.OFFER_ID)
                        result.success(null)
                    }
                    "showFinishedTransfer" -> {
                        showFinishedTransfer(call)
                        result.success(null)
                    }
                    "notificationsAllowed" ->
                        result.success(TransferNotifications.allowed(this))
                    "openNotificationSettings" -> {
                        openNotificationSettings()
                        result.success(null)
                    }
                    "requestNotificationPermission" ->
                        result.success(requestNotificationPermission())
                    "language" -> result.success(AppLanguage.chosen(this))
                    "setLanguage" -> {
                        AppLanguage.set(
                            this,
                            call.argument<String>("choice"),
                            call.argument<String>("shown"),
                        )
                        // Android shows their names in the notification settings.
                        TransferNotifications.createChannels(applicationContext)
                        result.success(null)
                    }
                    "scanMediaFile" -> result.success(scanMediaFile(call.argument<String>("path")))
                    "keepFileDates" -> FileDates.keepPicked(
                        applicationContext,
                        call.argument<Map<String, String>>("originals").orEmpty(),
                    ) { result.success(null) }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Creates the Flutter engine, and with it [shares].
        super.onCreate(savedInstanceState)
        // Keeps other apps from drawing over Way2Go, for example to change what a button seems to
        // accept or trust. Android itself blocks only taps that go through such a window.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) window.setHideOverlayWindows(true)
        useFastestRefreshRate()
        // Android repeats the original intent when it rebuilds the activity; that share is over.
        if (savedInstanceState == null) takeShare(intent)
    }

    /**
     * Asks for the highest refresh rate the screen has at its current resolution. Some phones with a
     * 90 or 120 Hz screen otherwise show apps at 60 Hz, which makes scrolling look less smooth. It is
     * a wish: Android still slows the screen down to save power.
     */
    @Suppress("DEPRECATION")
    private fun useFastestRefreshRate() {
        val screen = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            windowManager.defaultDisplay
        } ?: return
        val current = screen.mode
        val fastest = screen.supportedModes
            .filter {
                it.physicalWidth == current.physicalWidth &&
                    it.physicalHeight == current.physicalHeight
            }
            .maxByOrNull { it.refreshRate } ?: return
        if (fastest.refreshRate <= current.refreshRate + 1) return
        window.attributes = window.attributes.apply { preferredDisplayModeId = fastest.modeId }
    }

    // Flutter reads these from the intent, which any app can send. Way2Go only ever uses the defaults.
    override fun getBackgroundMode() = BackgroundMode.opaque

    override fun shouldDestroyEngineWithHost() = true

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        takeShare(intent)
    }

    /** Starts on a share, and forgets the intent so that it is never handled twice. */
    private fun takeShare(received: Intent?) {
        if (shares?.handle(received) == true) intent = Intent(this, MainActivity::class.java)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        // The accept prompt is on screen now; the notification has done its job.
        TransferNotifications.cancel(this, TransferNotifications.OFFER_ID)
        TransferNotifications.cancelFinished(this)
        // After that, or it would take these away too.
        showMissedNotifications()
    }

    override fun onPause() {
        resumed = false
        super.onPause()
    }

    override fun onDestroy() {
        releaseMulticastLock()
        shares?.close()
        shares = null
        // Leaving for good (swiped away, or back from the home screen) ends the Flutter side
        // that drives the service, so stop it rather than leave a notification nobody updates.
        if (!isChangingConfigurations) stopTransferService()
        super.onDestroy()
    }

    private fun startTransferService(call: MethodCall): Boolean {
        val started = TransferService.start(
            applicationContext,
            call.argument<String>("title").orEmpty(),
            call.argument<String>("text").orEmpty(),
            call.argument<Int>("percent"),
        )
        transferServiceWanted = transferServiceWanted || started
        latestProgress = call
        return started
    }

    /** Updates the running service's notification. Ignored once the service has stopped. */
    private fun updateTransferService(call: MethodCall) {
        latestProgress = call
        if (!transferServiceWanted || !TransferService.isForeground) return
        TransferNotifications.notify(
            applicationContext,
            TransferNotifications.TRANSFER_ID,
            TransferNotifications.progress(
                applicationContext,
                call.argument<String>("title").orEmpty(),
                call.argument<String>("text").orEmpty(),
                call.argument<Int>("percent"),
            ),
        )
    }

    private fun stopTransferService() {
        latestProgress = null
        if (!transferServiceWanted) return
        transferServiceWanted = false
        TransferService.stop(applicationContext)
    }

    /** Shows the incoming-offer notification, only while the app is not on screen. */
    private fun showIncomingOffer(call: MethodCall): Boolean {
        if (resumed) return false
        TransferNotifications.notify(
            applicationContext,
            TransferNotifications.OFFER_ID,
            TransferNotifications.offer(
                applicationContext,
                call.argument<String>("title").orEmpty(),
                call.argument<String>("text").orEmpty(),
            ),
        )
        return true
    }

    /** Tells the user how a transfer ended, also while the app is on screen. */
    private fun showFinishedTransfer(call: MethodCall) {
        if (notificationAnswerPending) {
            missedFinished += call
            return
        }
        TransferNotifications.showFinished(
            applicationContext,
            call.argument<String>("title").orEmpty(),
            call.argument<String>("text").orEmpty(),
        )
    }

    /**
     * Shows what Android dropped while its question about notifications was on screen. The
     * question comes with the first transfer, and a short one is over before the answer.
     */
    private fun showMissedNotifications() {
        if (notificationAnswerPending || !resumed) return
        val finished = missedFinished.toList()
        missedFinished.clear()
        finished.forEach(::showFinishedTransfer)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != NOTIFICATION_PERMISSION_REQUEST) return
        notificationAnswerPending = false
        latestProgress?.let {
            TransferNotifications.resetProgress()
            updateTransferService(it)
        }
        showMissedNotifications()
    }

    /** Opens Android's page about Way2Go's notifications. */
    private fun openNotificationSettings() {
        val page = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
        } else {
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.fromParts("package", packageName, null),
            )
        }
        try {
            startActivity(page)
        } catch (_: ActivityNotFoundException) {
            // This phone has no such page.
        }
    }

    /**
     * Android 13+ asks the user before an app may post notifications. Called when the first
     * transfer starts, or when the user lets a device send files without being asked, where the
     * reason is obvious. Returns whether notifications are allowed now; the answer to the prompt
     * arrives in [onRequestPermissionsResult].
     *
     * Not while the app is off screen, which a transfer accepted without asking can start in: Android
     * would not show the question, and nothing would be shown while waiting for the answer.
     */
    private fun requestNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) return true
        if (!askedForNotifications && resumed) {
            askedForNotifications = true
            notificationAnswerPending = true
            requestPermissions(arrayOf(permission), NOTIFICATION_PERMISSION_REQUEST)
        }
        return false
    }

    /**
     * Asks Android to index a finished file so galleries and file managers list it straight
     * away. Only absolute paths to existing regular files, with no `..`, are accepted.
     */
    private fun scanMediaFile(path: String?): Boolean {
        if (path.isNullOrEmpty() || path.length > MAX_PATH_CHARS) return false
        val file = File(path)
        if (!file.isAbsolute || path.split('/').any { it == ".." } || !file.isFile) return false
        MediaScannerConnection.scanFile(applicationContext, arrayOf(file.absolutePath), null, null)
        return true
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
        const val NOTIFICATION_PERMISSION_REQUEST = 0x5732
        const val MAX_PATH_CHARS = 4096
    }
}
