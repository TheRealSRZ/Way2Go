package fyi.way2go.app

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Size
import android.view.View
import androidx.camera.core.CameraInfoUnavailableException
import androidx.camera.core.CameraSelector
import androidx.camera.core.CameraState
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LiveData
import androidx.lifecycle.Observer
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.LuminanceSource
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.util.concurrent.Executor
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * The camera view behind `lib/src/widgets/qr_scanner.dart`: CameraX shows the camera and ZXing
 * reads the QR codes, all on the phone.
 *
 * Dart calls `start` (also to try again) and `openSettings`. This side reports `state` (running,
 * denied, blocked, missing or unavailable) and `code`. The camera is open only while the view
 * exists and the app is in the foreground.
 */
private class QrScannerView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    private val binding: ActivityPluginBinding,
) : PlatformView,
    DefaultLifecycleObserver,
    Observer<CameraState>,
    PluginRegistry.RequestPermissionsResultListener {
    private val activity = binding.activity as FlutterActivity
    private val channel = MethodChannel(messenger, "${QrScannerPlugin.VIEW_TYPE}/$viewId")
    private val mainThread = Handler(Looper.getMainLooper())

    // A TextureView inside, because Flutter cannot compose a SurfaceView into its own texture.
    private val previewView = PreviewView(context).apply {
        implementationMode = PreviewView.ImplementationMode.COMPATIBLE
    }

    /** Dart is listening and wants the camera. */
    private var wanted = false

    /** The permission prompt was shown since the last `start`. */
    private var asked = false

    // What is bound to the camera now; null while it is closed.
    private var provider: ProcessCameraProvider? = null
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var cameraState: LiveData<CameraState>? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    wanted = true
                    asked = false
                    close()
                    open()
                    result.success(null)
                }
                "openSettings" -> {
                    openSettings()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        binding.addRequestPermissionsResultListener(this)
        activity.lifecycle.addObserver(this)
    }

    override fun getView(): View = previewView

    override fun dispose() {
        wanted = false
        activity.lifecycle.removeObserver(this)
        binding.removeRequestPermissionsResultListener(this)
        channel.setMethodCallHandler(null)
        close()
    }

    /** Also runs when the permission prompt closes and on the way back from Settings. */
    override fun onResume(owner: LifecycleOwner) = open()

    override fun onPause(owner: LifecycleOwner) = close()

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != CAMERA_PERMISSION_REQUEST) return false
        // Empty means the prompt was cut short, for example by another one: ask again on resume.
        if (grantResults.isEmpty()) asked = false else open()
        return true
    }

    private fun mayOpen() = wanted && provider == null &&
        activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)

    private fun open() {
        if (!mayOpen()) return
        if (!activity.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) {
            report("missing")
            return
        }
        val permission = Manifest.permission.CAMERA
        if (activity.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
            if (!asked) {
                asked = true
                activity.requestPermissions(arrayOf(permission), CAMERA_PERMISSION_REQUEST)
            } else {
                // Without a rationale to show, Android no longer asks: only Settings can help.
                val canAsk = activity.shouldShowRequestPermissionRationale(permission)
                report(if (canAsk) "denied" else "blocked")
            }
            return
        }
        val future = ProcessCameraProvider.getInstance(activity)
        future.addListener(
            {
                if (mayOpen()) {
                    try {
                        bind(future.get())
                    } catch (_: Exception) {
                        // No usable camera service, or a camera that rejects this setup.
                        close()
                        report("unavailable")
                    }
                }
            },
            Executor { mainThread.post(it) },
        )
    }

    @Throws(CameraInfoUnavailableException::class)
    private fun bind(cameras: ProcessCameraProvider) {
        val selector = listOf(
            CameraSelector.DEFAULT_BACK_CAMERA,
            CameraSelector.DEFAULT_FRONT_CAMERA,
        ).firstOrNull { cameras.hasCamera(it) }
        if (selector == null) {
            report("missing")
            return
        }
        val newPreview = Preview.Builder().build()
        newPreview.setSurfaceProvider(previewView.surfaceProvider)
        val newAnalysis = ImageAnalysis.Builder()
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .setResolutionSelector(
                ResolutionSelector.Builder()
                    .setResolutionStrategy(
                        ResolutionStrategy(
                            Size(1280, 960),
                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                        ),
                    )
                    .build(),
            )
            .build()
        newAnalysis.setAnalyzer(decodeThread, QrAnalyzer { text ->
            mainThread.post { if (wanted) channel.invokeMethod("code", text) }
        })
        provider = cameras
        preview = newPreview
        analysis = newAnalysis
        val camera = cameras.bindToLifecycle(activity, selector, newPreview, newAnalysis)
        cameraState = camera.cameraInfo.cameraState.also { it.observe(activity, this) }
    }

    /** CameraX's view of the camera: opened, in use by another app, turned off by a policy... */
    override fun onChanged(value: CameraState) {
        if (value.error != null) {
            report("unavailable")
        } else if (value.type == CameraState.Type.OPEN) {
            report("running")
        }
    }

    private fun close() {
        cameraState?.removeObserver(this)
        analysis?.clearAnalyzer()
        // Only this view's use cases: another scanner may already be opening.
        provider?.unbind(preview, analysis)
        cameraState = null
        analysis = null
        preview = null
        provider = null
    }

    private fun report(state: String) = channel.invokeMethod("state", state)

    private fun openSettings() {
        val app = Uri.fromParts("package", activity.packageName, null)
        try {
            activity.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, app))
        } catch (_: ActivityNotFoundException) {
            // Nothing to open; the pairing link can still be pasted.
        }
    }

    private companion object {
        const val CAMERA_PERMISSION_REQUEST = 0x5143

        /** One thread that ends by itself when idle, so closing never races with a last frame. */
        val decodeThread =
            ThreadPoolExecutor(0, 1, 10L, TimeUnit.SECONDS, LinkedBlockingQueue<Runnable>())
    }
}

/** Lets Dart show a [QrScannerView] inside a [FlutterActivity]. */
class QrScannerPlugin : FlutterPlugin, ActivityAware {
    private var binding: ActivityPluginBinding? = null

    override fun onAttachedToEngine(engine: FlutterPlugin.FlutterPluginBinding) {
        val factory = object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
            override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
                QrScannerView(context, engine.binaryMessenger, viewId, checkNotNull(binding))
        }
        engine.platformViewRegistry.registerViewFactory(VIEW_TYPE, factory)
    }

    override fun onDetachedFromEngine(engine: FlutterPlugin.FlutterPluginBinding) = Unit

    override fun onAttachedToActivity(activity: ActivityPluginBinding) {
        binding = activity
    }

    override fun onReattachedToActivityForConfigChanges(activity: ActivityPluginBinding) =
        onAttachedToActivity(activity)

    override fun onDetachedFromActivity() {
        binding = null
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    companion object {
        const val VIEW_TYPE = "fyi.way2go.app/qr_scanner"
    }
}

/** Looks for one QR code in the middle square of each frame, which is what the screen shows. */
private class QrAnalyzer(private val onCode: (String) -> Unit) : ImageAnalysis.Analyzer {
    private val reader = QRCodeReader()
    private var pixels = ByteArray(0)
    private var inverted = false

    override fun analyze(image: ImageProxy) {
        val text = try {
            image.use { read(it) }
        } catch (_: ReaderException) {
            null // No code in this frame.
        } catch (_: RuntimeException) {
            null // A damaged code can trip the decoder, and a closing camera takes frames back.
        }
        // Untrusted text: pass on only what can be a pairing link. Dart and Rust check it again.
        if (text != null && text.length <= MAX_CHARS && text.startsWith(LINK_PREFIX)) onCode(text)
    }

    @Throws(ReaderException::class)
    private fun read(image: ImageProxy): String? {
        // The Y plane is the picture in grey, one byte per pixel; its last row may be short.
        val plane = image.planes[0]
        val stride = plane.rowStride
        if (pixels.size != stride * image.height) pixels = ByteArray(stride * image.height)
        plane.buffer.run { get(pixels, 0, minOf(remaining(), pixels.size)) }

        val side = minOf(image.width, image.height)
        val left = (image.width - side) / 2
        val top = (image.height - side) / 2
        val picture: LuminanceSource =
            PlanarYUVLuminanceSource(pixels, stride, image.height, left, top, side, side, false)
        // Every other frame looks for a light code on a dark background.
        inverted = !inverted
        val source = if (inverted) picture.invert() else picture
        return reader.decode(BinaryBitmap(HybridBinarizer(source)), HINTS).text
    }

    private companion object {
        const val LINK_PREFIX = "way2go://"
        const val MAX_CHARS = 512
        val HINTS = mapOf(DecodeHintType.TRY_HARDER to true)
    }
}
