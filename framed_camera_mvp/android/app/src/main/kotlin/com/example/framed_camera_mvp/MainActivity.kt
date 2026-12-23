package com.example.framed_camera_mvp

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.RggbChannelVector
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.ImageReader
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.PowerManager
import android.os.StatFs
import android.view.Surface
import android.view.TextureView
import android.view.View
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.BufferedReader
import java.io.File
import java.io.FileOutputStream
import java.io.InputStreamReader
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    private val capChannelName = "framed_pro/device_capabilities"
    private val nativeCamChannelName = "framed_pro/native_camera"
    private val audioEventChannelName = "framed_pro/audio_meter"
    private val nativeViewType = "framed_pro/native_camera_view"

    private val pickCubeRequestCode = 9042
    private var pendingCubeResult: MethodChannel.Result? = null
    private var audioMonitor: AudioLevelMonitor? = null
    private var activeNativeController: NativeCamera2Controller? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, capChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceCapabilities" -> {
                    try {
                        result.success(queryDeviceCapabilities())
                    } catch (e: Exception) {
                        result.error("CAPABILITY_ERROR", e.localizedMessage, null)
                    }
                }
                "getThermalStatus" -> result.success(readThermalStatus())
                "launchGoogleLens" -> result.success(openGoogleLens())
                "pickCubeLut" -> {
                    if (pendingCubeResult != null) {
                        result.error("BUSY", "File picker already open", null)
                    } else {
                        pendingCubeResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, pickCubeRequestCode)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val monitor = AudioLevelMonitor(this)
        audioMonitor = monitor
        EventChannel(messenger, audioEventChannelName).setStreamHandler(monitor)

        val nativeController = NativeCamera2Controller(this, messenger)
        activeNativeController = nativeController

        flutterEngine.platformViewsController.registry.registerViewFactory(
            nativeViewType,
            NativeCamera2ViewFactory(nativeController)
        )

        MethodChannel(messenger, nativeCamChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "applyParams" -> {
                    val args = call.arguments as? Map<*, *>
                    if (args != null) {
                        nativeController.applyParams(args)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "capturePhoto" -> nativeController.captureStill(result)
                "startVideo" -> {
                    val bitrate = (call.argument<Number>("bitrate") ?: 20000000).toInt()
                    val fps = (call.argument<Number>("fps") ?: 30).toInt()
                    nativeController.startVideoRecording(bitrate, fps, result)
                }
                "stopVideo" -> nativeController.stopVideoRecording(result)
                "switchLens" -> {
                    val lensFront = call.argument<Boolean>("front") ?: false
                    nativeController.switchCamera(lensFront)
                    result.success(true)
                }
                "close" -> {
                    nativeController.closeCamera()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == pickCubeRequestCode) {
            val res = pendingCubeResult
            pendingCubeResult = null
            if (res == null) return
            if (resultCode == Activity.RESULT_OK && data?.data != null) {
                val uri = data.data!!
                try {
                    val parsed = parseCubeSummaryFromUri(uri)
                    res.success(parsed)
                } catch (e: Exception) {
                    res.error("LUT_ERROR", e.localizedMessage, null)
                }
            } else {
                res.success(null)
            }
        }
    }

    override fun onDestroy() {
        audioMonitor?.stop()
        activeNativeController?.closeCamera()
        super.onDestroy()
    }

    private fun parseCubeSummaryFromUri(uri: Uri): Map<String, Any> {
        val sb = StringBuilder()
        var title = "Custom LUT"
        var lutSize = 0
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var count = 0

        contentResolver.openInputStream(uri)?.use { stream ->
            BufferedReader(InputStreamReader(stream)).use { reader ->
                var line = reader.readLine()
                while (line != null && count < 4096) {
                    val trimmed = line.trim()
                    if (trimmed.startsWith("TITLE", ignoreCase = true)) {
                        title = trimmed.substringAfter(" ").replace("\"", "").trim()
                            .ifEmpty { "Custom LUT" }
                    } else if (trimmed.startsWith("LUT_3D_SIZE", ignoreCase = true)) {
                        lutSize = trimmed.substringAfter(" ").trim().toIntOrNull() ?: 0
                    } else if (trimmed.isNotEmpty() && !trimmed.startsWith("#")) {
                        val parts = trimmed.split(Regex("\\s+"))
                        if (parts.size == 3) {
                            val r = parts[0].toDoubleOrNull()
                            val g = parts[1].toDoubleOrNull()
                            val b = parts[2].toDoubleOrNull()
                            if (r != null && g != null && b != null) {
                                sumR += r
                                sumG += g
                                sumB += b
                                count++
                                sb.append(trimmed).append("\n")
                            }
                        }
                    }
                    line = reader.readLine()
                }
            }
        }

        // Convert average tint shift into a compact 4x5 color matrix hint for live preview
        val avgR = if (count > 0) sumR / count else 0.5
        val avgG = if (count > 0) sumG / count else 0.5
        val avgB = if (count > 0) sumB / count else 0.5
        val rGain = (0.85 + (avgR - 0.5) * 0.5).coerceIn(0.75, 1.25)
        val gGain = (0.85 + (avgG - 0.5) * 0.5).coerceIn(0.75, 1.25)
        val bGain = (0.85 + (avgB - 0.5) * 0.5).coerceIn(0.75, 1.25)
        val rBias = ((avgR - 0.5) * 30.0).coerceIn(-24.0, 24.0)
        val gBias = ((avgG - 0.5) * 30.0).coerceIn(-24.0, 24.0)
        val bBias = ((avgB - 0.5) * 30.0).coerceIn(-24.0, 24.0)

        val matrix = listOf(
            rGain, 0.0, 0.0, 0.0, rBias,
            0.0, gGain, 0.0, 0.0, gBias,
            0.0, 0.0, bGain, 0.0, bBias,
            0.0, 0.0, 0.0, 1.0, 0.0
        )

        return mapOf(
            "title" to title,
            "lutSize" to lutSize,
            "sampleCount" to count,
            "matrix" to matrix
        )
    }

    private fun openGoogleLens(): Boolean {
        return try {
            val pm = packageManager
            val lensIntent = pm.getLaunchIntentForPackage("com.google.ar.lens")
            if (lensIntent != null) {
                lensIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(lensIntent)
                true
            } else {
                val fallback = Intent(Intent.ACTION_VIEW, Uri.parse("googleapp://lens"))
                fallback.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(fallback)
                true
            }
        } catch (e: Exception) {
            false
        }
    }

    private fun queryDeviceCapabilities(): Map<String, Any?> {
        val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val cameraIds = manager.cameraIdList

        var selectedId: String? = null
        var selectedChars: CameraCharacteristics? = null
        for (id in cameraIds) {
            val chars = manager.getCameraCharacteristics(id)
            val facing = chars.get(CameraCharacteristics.LENS_FACING)
            if (facing == CameraCharacteristics.LENS_FACING_BACK) {
                selectedId = id
                selectedChars = chars
                break
            }
        }
        if (selectedChars == null && cameraIds.isNotEmpty()) {
            selectedId = cameraIds.first()
            selectedChars = manager.getCameraCharacteristics(selectedId)
        }

        val hardwareLevelInt = selectedChars?.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL) ?: -1
        val hardwareLevel = when (hardwareLevelInt) {
            CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_LEGACY -> "LEGACY"
            CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_LIMITED -> "LIMITED"
            CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_FULL -> "FULL"
            CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_3 -> "LEVEL_3"
            CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL_EXTERNAL -> "EXTERNAL"
            else -> "UNKNOWN"
        }

        val caps = selectedChars?.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: IntArray(0)
        val supportsManualSensor = caps.contains(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR)
        val supportsRaw = caps.contains(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_RAW)
        val supportsReadSettings = caps.contains(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_READ_SENSOR_SETTINGS)

        val isoRange = selectedChars?.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)
        val expRangeNs = selectedChars?.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)
        val evRange = selectedChars?.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
        val evStep = selectedChars?.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)
        val minFocusDist = selectedChars?.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f

        val oisModes = selectedChars?.get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION) ?: IntArray(0)
        val supportsOis = oisModes.contains(CameraCharacteristics.LENS_OPTICAL_STABILIZATION_MODE_ON)

        val eisModes = selectedChars?.get(CameraCharacteristics.CONTROL_AVAILABLE_VIDEO_STABILIZATION_MODES) ?: IntArray(0)
        val supportsEis = eisModes.contains(CameraCharacteristics.CONTROL_VIDEO_STABILIZATION_MODE_ON)

        val faceModes = selectedChars?.get(CameraCharacteristics.STATISTICS_INFO_AVAILABLE_FACE_DETECT_MODES) ?: IntArray(0)
        val supportsFaceDetect = faceModes.any { it != CameraCharacteristics.STATISTICS_FACE_DETECT_MODE_OFF }

        val supportsConcurrent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            manager.concurrentCameraIds.isNotEmpty()
        } else {
            false
        }

        val supportsHlg10 = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val profiles = selectedChars?.get(CameraCharacteristics.REQUEST_AVAILABLE_DYNAMIC_RANGE_PROFILES)
            profiles != null && profiles.supportedProfiles.size > 1
        } else {
            false
        }

        val map = selectedChars?.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
        val jpegSizes = map?.getOutputSizes(ImageFormat.JPEG) ?: emptyArray()
        var maxW = 0
        var maxH = 0
        for (s in jpegSizes) {
            if (s.width * s.height > maxW * maxH) {
                maxW = s.width
                maxH = s.height
            }
        }
        val maxMp = ((maxW.toLong() * maxH.toLong()) / 1_000_000.0)

        var maxFps = 30
        val fpsRanges = selectedChars?.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES) ?: emptyArray()
        for (r in fpsRanges) {
            if (r.upper > maxFps) maxFps = r.upper
        }

        var minZoom = 1.0
        var maxZoom = (selectedChars?.get(CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM) ?: 1f).toDouble()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val zRange = selectedChars?.get(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE)
            if (zRange != null) {
                minZoom = zRange.lower.toDouble()
                maxZoom = zRange.upper.toDouble()
            }
        }

        val focalLengths = selectedChars?.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.map { it.toDouble() } ?: emptyList()

        val physicalCount = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            selectedChars?.physicalCameraIds?.size ?: 0
        } else {
            0
        }

        val memoryAndStorage = readStorageAndMemory()

        return mapOf(
            "cameraId" to (selectedId ?: "0"),
            "hardwareLevel" to hardwareLevel,
            "physicalCameraCount" to physicalCount,
            "totalCameraIds" to cameraIds.size,
            "supportsManualSensor" to supportsManualSensor,
            "supportsRaw" to supportsRaw,
            "supportsReadSensorSettings" to supportsReadSettings,
            "supportsOis" to supportsOis,
            "supportsEis" to supportsEis,
            "supportsFaceDetect" to supportsFaceDetect,
            "supportsConcurrent" to supportsConcurrent,
            "supportsHlg10" to supportsHlg10,
            "maxJpegMp" to ((maxMp * 10.0).toInt() / 10.0),
            "maxJpegSize" to if (maxW > 0) "${maxW}x${maxH}" else "Unknown",
            "maxFps" to maxFps,
            "minIso" to (isoRange?.lower ?: 100),
            "maxIso" to (isoRange?.upper ?: 3200),
            "minExposureNs" to (expRangeNs?.lower ?: 100000L),
            "maxExposureNs" to (expRangeNs?.upper ?: 100000000L),
            "evMin" to (evRange?.lower ?: -4),
            "evMax" to (evRange?.upper ?: 4),
            "evStep" to (evStep?.toDouble() ?: 0.33),
            "supportsManualFocus" to (minFocusDist > 0f),
            "minFocusDistance" to minFocusDist.toDouble(),
            "minZoom" to minZoom,
            "maxZoom" to maxZoom,
            "focalLengthsMm" to focalLengths,
            "thermalStatus" to readThermalStatus(),
            "totalRamMb" to memoryAndStorage["totalRamMb"],
            "availRamMb" to memoryAndStorage["availRamMb"],
            "availStorageGb" to memoryAndStorage["availStorageGb"],
            "sdkInt" to Build.VERSION.SDK_INT,
            "deviceModel" to "${Build.MANUFACTURER} ${Build.MODEL}"
        )
    }

    private fun readThermalStatus(): String {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            when (pm.currentThermalStatus) {
                PowerManager.THERMAL_STATUS_NONE -> "NORMAL"
                PowerManager.THERMAL_STATUS_LIGHT -> "LIGHT"
                PowerManager.THERMAL_STATUS_MODERATE -> "MODERATE"
                PowerManager.THERMAL_STATUS_SEVERE -> "SEVERE"
                PowerManager.THERMAL_STATUS_CRITICAL -> "CRITICAL"
                PowerManager.THERMAL_STATUS_EMERGENCY -> "EMERGENCY"
                PowerManager.THERMAL_STATUS_SHUTDOWN -> "SHUTDOWN"
                else -> "UNKNOWN"
            }
        } else {
            "UNSUPPORTED"
        }
    }

    private fun readStorageAndMemory(): Map<String, Any> {
        val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val mi = ActivityManager.MemoryInfo()
        am.getMemoryInfo(mi)

        val stat = StatFs(Environment.getDataDirectory().path)
        val availBytes = stat.availableBlocksLong * stat.blockSizeLong
        val availGb = availBytes.toDouble() / (1024.0 * 1024.0 * 1024.0)

        return mapOf(
            "totalRamMb" to (mi.totalMem / (1024L * 1024L)),
            "availRamMb" to (mi.availMem / (1024L * 1024L)),
            "availStorageGb" to ((availGb * 10.0).toInt() / 10.0)
        )
    }
}

class AudioLevelMonitor(private val context: Context) : EventChannel.StreamHandler {
    private var recorder: AudioRecord? = null
    private var worker: Thread? = null
    @Volatile
    private var running = false
    private var eventSink: EventChannel.EventSink? = null
    private val mainHandler = Handler(context.mainLooper)

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        start()
    }

    override fun onCancel(arguments: Any?) {
        stop()
        eventSink = null
    }

    @SuppressLint("MissingPermission")
    fun start() {
        if (running) return
        val granted = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.RECORD_AUDIO
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) return

        val sampleRate = 44100
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuf <= 0) return

        try {
            val ar = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                max(minBuf, 2048)
            )
            if (ar.state != AudioRecord.STATE_INITIALIZED) {
                ar.release()
                return
            }
            recorder = ar
            running = true
            ar.startRecording()

            worker = Thread {
                val buf = ShortArray(1024)
                while (running) {
                    val read = ar.read(buf, 0, buf.size)
                    if (read > 0) {
                        var sum = 0.0
                        for (i in 0 until read) {
                            val v = buf[i].toDouble() / 32768.0
                            sum += v * v
                        }
                        val rms = sqrt(sum / read)
                        val db = if (rms > 1e-6) (20.0 * log10(rms)).coerceIn(-60.0, 0.0) else -60.0
                        mainHandler.post {
                            eventSink?.success(db)
                        }
                    }
                    try {
                        Thread.sleep(65)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
            }.also { it.start() }
        } catch (_: Exception) {
            stop()
        }
    }

    fun stop() {
        running = false
        try {
            worker?.interrupt()
            worker = null
            recorder?.stop()
        } catch (_: Exception) {
        }
        try {
            recorder?.release()
        } catch (_: Exception) {
        }
        recorder = null
    }
}

class NativeCamera2ViewFactory(
    private val controller: NativeCamera2Controller
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        return NativeCamera2PlatformView(context, controller)
    }
}

class NativeCamera2PlatformView(
    context: Context,
    private val controller: NativeCamera2Controller
) : PlatformView, TextureView.SurfaceTextureListener {
    private val textureView = TextureView(context)

    init {
        textureView.surfaceTextureListener = this
    }

    override fun getView(): View = textureView

    override fun dispose() {
        controller.closeCamera()
    }

    override fun onSurfaceTextureAvailable(surface: SurfaceTexture, width: Int, height: Int) {
        controller.attachTextureView(textureView)
        controller.openCamera()
    }

    override fun onSurfaceTextureSizeChanged(surface: SurfaceTexture, width: Int, height: Int) {}

    override fun onSurfaceTextureDestroyed(surface: SurfaceTexture): Boolean {
        controller.closeCamera()
        return true
    }

    override fun onSurfaceTextureUpdated(surface: SurfaceTexture) {}
}

class NativeCamera2Controller(
    private val context: Context,
    private val messenger: BinaryMessenger
) {
    private val cameraManager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    private var textureView: TextureView? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var mediaRecorder: MediaRecorder? = null
    private var recordingFile: File? = null
    private var isRecording = false

    private var bgThread: HandlerThread? = null
    private var bgHandler: Handler? = null
    private var previewBuilder: CaptureRequest.Builder? = null
    private var useFrontCamera = false
    private var activeCameraId = "0"

    // Manual Pro params pushed from Flutter
    private var manualExposure = false
    private var isoValue = 400
    private var exposureNs = 8000000L
    private var manualFocus = false
    private var focusDistance = 0f
    private var evOffsetSteps = 0
    private var awbMode = CaptureRequest.CONTROL_AWB_MODE_AUTO
    private var kelvin = 5500f
    private var useCustomKelvin = false
    private var oisEnabled = true
    private var eisEnabled = false
    private var faceDetectEnabled = true
    private var zoomRatio = 1.0f

    private var pendingPhotoResult: MethodChannel.Result? = null
    private val mainHandler = Handler(context.mainLooper)

    private fun startBgThread() {
        if (bgThread == null) {
            bgThread = HandlerThread("FramedNativeCam2").also {
                it.start()
                bgHandler = Handler(it.looper)
            }
        }
    }

    private fun stopBgThread() {
        bgThread?.quitSafely()
        try {
            bgThread?.join(500)
        } catch (_: Exception) {
        }
        bgThread = null
        bgHandler = null
    }

    fun attachTextureView(tv: TextureView) {
        textureView = tv
    }

    fun switchCamera(front: Boolean) {
        useFrontCamera = front
        closeCamera()
        openCamera()
    }

    private fun pickCameraId(): String {
        val targetFacing = if (useFrontCamera) {
            CameraCharacteristics.LENS_FACING_FRONT
        } else {
            CameraCharacteristics.LENS_FACING_BACK
        }
        for (id in cameraManager.cameraIdList) {
            val chars = cameraManager.getCameraCharacteristics(id)
            if (chars.get(CameraCharacteristics.LENS_FACING) == targetFacing) {
                return id
            }
        }
        return cameraManager.cameraIdList.firstOrNull() ?: "0"
    }

    @SuppressLint("MissingPermission")
    fun openCamera() {
        val granted = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.CAMERA
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) return
        val tv = textureView ?: return
        if (!tv.isAvailable) return

        startBgThread()
        activeCameraId = pickCameraId()

        try {
            cameraManager.openCamera(activeCameraId, object : CameraDevice.StateCallback() {
                override fun onOpened(device: CameraDevice) {
                    cameraDevice = device
                    startPreviewSession()
                }

                override fun onDisconnected(device: CameraDevice) {
                    device.close()
                    cameraDevice = null
                }

                override fun onError(device: CameraDevice, error: Int) {
                    device.close()
                    cameraDevice = null
                }
            }, bgHandler)
        } catch (_: Exception) {
        }
    }

    @Suppress("DEPRECATION")
    private fun startPreviewSession() {
        val device = cameraDevice ?: return
        val tv = textureView ?: return
        val st = tv.surfaceTexture ?: return

        try {
            val chars = cameraManager.getCameraCharacteristics(activeCameraId)
            val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            val jpegSizes = map?.getOutputSizes(ImageFormat.JPEG) ?: emptyArray()
            val bestJpeg = jpegSizes.maxByOrNull { it.width * it.height }
            val jw = bestJpeg?.width ?: 1920
            val jh = bestJpeg?.height ?: 1080

            st.setDefaultBufferSize(min(tv.width.coerceAtLeast(1280), 1920), min(tv.height.coerceAtLeast(720), 1080))
            val previewSurface = Surface(st)

            imageReader?.close()
            imageReader = ImageReader.newInstance(jw, jh, ImageFormat.JPEG, 2).apply {
                setOnImageAvailableListener({ reader ->
                    val img = reader.acquireLatestImage() ?: return@setOnImageAvailableListener
                    try {
                        val buffer = img.planes[0].buffer
                        val bytes = ByteArray(buffer.remaining())
                        buffer.get(bytes)
                        val outFile = File(context.cacheDir, "native_cap_${System.currentTimeMillis()}.jpg")
                        FileOutputStream(outFile).use { it.write(bytes) }
                        val res = pendingPhotoResult
                        pendingPhotoResult = null
                        mainHandler.post { res?.success(outFile.absolutePath) }
                    } catch (e: Exception) {
                        val res = pendingPhotoResult
                        pendingPhotoResult = null
                        mainHandler.post { res?.error("CAPTURE_SAVE", e.localizedMessage, null) }
                    } finally {
                        img.close()
                    }
                }, bgHandler)
            }

            val builder = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
            builder.addTarget(previewSurface)
            previewBuilder = builder
            applyBuilderParams(builder)

            val surfaces = mutableListOf(previewSurface, imageReader!!.surface)
            device.createCaptureSession(surfaces, object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(session: CameraCaptureSession) {
                    if (cameraDevice == null) return
                    captureSession = session
                    try {
                        session.setRepeatingRequest(builder.build(), null, bgHandler)
                    } catch (_: Exception) {
                    }
                }

                override fun onConfigureFailed(session: CameraCaptureSession) {}
            }, bgHandler)
        } catch (_: Exception) {
        }
    }

    private fun applyBuilderParams(builder: CaptureRequest.Builder) {
        val chars = try {
            cameraManager.getCameraCharacteristics(activeCameraId)
        } catch (_: Exception) {
            null
        }

        if (manualExposure) {
            builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_OFF)
            val isoRange = chars?.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)
            val expRange = chars?.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)
            val clampedIso = if (isoRange != null) isoValue.coerceIn(isoRange.lower, isoRange.upper) else isoValue
            val clampedExp = if (expRange != null) exposureNs.coerceIn(expRange.lower, expRange.upper) else exposureNs
            builder.set(CaptureRequest.SENSOR_SENSITIVITY, clampedIso)
            builder.set(CaptureRequest.SENSOR_EXPOSURE_TIME, clampedExp)
        } else {
            builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
            val evRange = chars?.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
            if (evRange != null) {
                builder.set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, evOffsetSteps.coerceIn(evRange.lower, evRange.upper))
            }
        }

        if (manualFocus) {
            builder.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_OFF)
            val maxDist = chars?.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f
            builder.set(CaptureRequest.LENS_FOCUS_DISTANCE, focusDistance.coerceIn(0f, maxDist))
        } else {
            builder.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
        }

        if (useCustomKelvin) {
            builder.set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_OFF)
            builder.set(CaptureRequest.COLOR_CORRECTION_MODE, CaptureRequest.COLOR_CORRECTION_MODE_TRANSFORM_MATRIX)
            val gains = kelvinToRggb(kelvin)
            builder.set(CaptureRequest.COLOR_CORRECTION_GAINS, gains)
        } else {
            builder.set(CaptureRequest.CONTROL_AWB_MODE, awbMode)
        }

        builder.set(
            CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE,
            if (oisEnabled) CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_ON
            else CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_OFF
        )
        builder.set(
            CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE,
            if (eisEnabled) CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_ON
            else CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_OFF
        )
        builder.set(
            CaptureRequest.STATISTICS_FACE_DETECT_MODE,
            if (faceDetectEnabled) CaptureRequest.STATISTICS_FACE_DETECT_MODE_SIMPLE
            else CaptureRequest.STATISTICS_FACE_DETECT_MODE_OFF
        )

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val zRange = chars?.get(CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE)
            if (zRange != null) {
                builder.set(CaptureRequest.CONTROL_ZOOM_RATIO, zoomRatio.coerceIn(zRange.lower, zRange.upper))
            }
        }
    }

    private fun kelvinToRggb(k: Float): RggbChannelVector {
        val temp = (k.coerceIn(2000f, 10000f) - 5500f) / 4500f
        val red = (1.9f + temp * 0.65f).coerceIn(1.1f, 3.0f)
        val green = 1.0f
        val blue = (1.9f - temp * 0.70f).coerceIn(1.1f, 3.0f)
        return RggbChannelVector(red, green, green, blue)
    }

    fun applyParams(args: Map<*, *>) {
        manualExposure = args["manualExposure"] == true
        (args["iso"] as? Number)?.let { isoValue = it.toInt() }
        (args["exposureNs"] as? Number)?.let { exposureNs = it.toLong() }
        manualFocus = args["manualFocus"] == true
        (args["focusDistance"] as? Number)?.let { focusDistance = it.toFloat() }
        (args["evSteps"] as? Number)?.let { evOffsetSteps = it.toInt() }
        useCustomKelvin = args["useCustomKelvin"] == true
        (args["kelvin"] as? Number)?.let { kelvin = it.toFloat() }
        (args["awbMode"] as? String)?.let {
            awbMode = when (it) {
                "daylight" -> CaptureRequest.CONTROL_AWB_MODE_DAYLIGHT
                "cloudy" -> CaptureRequest.CONTROL_AWB_MODE_CLOUDY_DAYLIGHT
                "tungsten" -> CaptureRequest.CONTROL_AWB_MODE_INCANDESCENT
                "fluorescent" -> CaptureRequest.CONTROL_AWB_MODE_FLUORESCENT
                else -> CaptureRequest.CONTROL_AWB_MODE_AUTO
            }
        }
        args["ois"]?.let { oisEnabled = it == true }
        args["eis"]?.let { eisEnabled = it == true }
        args["faceDetect"]?.let { faceDetectEnabled = it == true }
        (args["zoom"] as? Number)?.let { zoomRatio = it.toFloat() }

        val b = previewBuilder ?: return
        val s = captureSession ?: return
        try {
            applyBuilderParams(b)
            s.setRepeatingRequest(b.build(), null, bgHandler)
        } catch (_: Exception) {
        }
    }

    fun captureStill(result: MethodChannel.Result) {
        val device = cameraDevice
        val session = captureSession
        val reader = imageReader
        if (device == null || session == null || reader == null) {
            result.error("NOT_READY", "Native Camera2 session not ready", null)
            return
        }
        pendingPhotoResult = result
        try {
            val captureBuilder = device.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE)
            captureBuilder.addTarget(reader.surface)
            applyBuilderParams(captureBuilder)
            captureBuilder.set(CaptureRequest.JPEG_QUALITY, 96.toByte())
            session.capture(
                captureBuilder.build(),
                object : CameraCaptureSession.CaptureCallback() {
                    override fun onCaptureCompleted(
                        session: CameraCaptureSession,
                        request: CaptureRequest,
                        result: TotalCaptureResult
                    ) {
                        super.onCaptureCompleted(session, request, result)
                    }
                },
                bgHandler
            )
        } catch (e: Exception) {
            pendingPhotoResult = null
            result.error("CAPTURE_FAIL", e.localizedMessage, null)
        }
    }

    @Suppress("DEPRECATION")
    fun startVideoRecording(bitrate: Int, fps: Int, result: MethodChannel.Result) {
        val device = cameraDevice
        val tv = textureView
        val st = tv?.surfaceTexture
        if (device == null || tv == null || st == null || isRecording) {
            result.error("NOT_READY", "Cannot start recording", null)
            return
        }
        try {
            captureSession?.close()
            captureSession = null

            val outFile = File(context.cacheDir, "native_vid_${System.currentTimeMillis()}.mp4")
            recordingFile = outFile

            val recorder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(context)
            } else {
                MediaRecorder()
            }
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setVideoSource(MediaRecorder.VideoSource.SURFACE)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setOutputFile(outFile.absolutePath)
            recorder.setVideoEncodingBitRate(bitrate.coerceIn(4_000_000, 100_000_000))
            val camChars = try { cameraManager.getCameraCharacteristics(activeCameraId) } catch (_: Exception) { null }
            val fpsRanges = camChars?.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES) ?: emptyArray()
            val bestFpsRange = fpsRanges.minByOrNull { kotlin.math.abs(it.upper - fps) + kotlin.math.abs(it.lower - fps) }
            val actualFps = (bestFpsRange?.upper ?: fps).coerceIn(24, 60)
            recorder.setVideoFrameRate(actualFps)
            recorder.setVideoSize(1920, 1080)
            recorder.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioEncodingBitRate(192_000)
            recorder.setAudioSamplingRate(48_000)
            recorder.setOrientationHint(if (useFrontCamera) 270 else 90)
            recorder.prepare()
            mediaRecorder = recorder

            val previewSurface = Surface(st)
            val recSurface = recorder.surface
            val builder = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
            builder.addTarget(previewSurface)
            builder.addTarget(recSurface)
            previewBuilder = builder
            applyBuilderParams(builder)

            device.createCaptureSession(
                listOf(previewSurface, recSurface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        captureSession = session
                        try {
                            session.setRepeatingRequest(builder.build(), null, bgHandler)
                            recorder.start()
                            isRecording = true
                            mainHandler.post { result.success(true) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("REC_START", e.localizedMessage, null) }
                        }
                    }

                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        mainHandler.post { result.error("REC_CFG", "Configure failed", null) }
                    }
                },
                bgHandler
            )
        } catch (e: Exception) {
            result.error("REC_ERR", e.localizedMessage, null)
        }
    }

    fun stopVideoRecording(result: MethodChannel.Result) {
        if (!isRecording) {
            result.success(null)
            return
        }
        isRecording = false
        val outPath = recordingFile?.absolutePath
        try {
            mediaRecorder?.stop()
        } catch (_: Exception) {
        }
        try {
            mediaRecorder?.release()
        } catch (_: Exception) {
        }
        mediaRecorder = null
        startPreviewSession()
        result.success(outPath)
    }

    fun closeCamera() {
        try {
            if (isRecording) {
                mediaRecorder?.stop()
                isRecording = false
            }
            mediaRecorder?.release()
            mediaRecorder = null
            captureSession?.close()
            captureSession = null
            cameraDevice?.close()
            cameraDevice = null
            imageReader?.close()
            imageReader = null
        } catch (_: Exception) {
        }
        stopBgThread()
    }
}
