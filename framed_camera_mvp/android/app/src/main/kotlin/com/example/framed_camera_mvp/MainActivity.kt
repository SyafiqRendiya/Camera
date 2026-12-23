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
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.params.RggbChannelVector
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.ImageReader
import android.media.MediaRecorder
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES20
import android.opengl.Matrix
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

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
    private var gyroLogger: GyroMotionLogger? = null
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
                "startGyroLog" -> {
                    gyroLogger?.start()
                    result.success(true)
                }
                "stopGyroLog" -> {
                    val summary = gyroLogger?.stopAndSmooth() ?: mapOf("samples" to 0)
                    result.success(summary)
                }
                "stabilizeVideo" -> {
                    val inputPath = call.argument<String>("inputPath")
                    val mode = call.argument<String>("mode") ?: "ultra"
                    if (inputPath.isNullOrEmpty()) {
                        result.success(null)
                    } else {
                        val samples = gyroLogger?.snapshotSamples() ?: emptyList()
                        val cropScale = if (mode == "standard") 1.08f else 1.14f
                        val alpha = if (mode == "standard") 0.22 else 0.10
                        Thread {
                            val outPath = try {
                                val stab = GyroVideoStabilizer(this)
                                stab.stabilize(inputPath, samples, cropScale, alpha)
                            } catch (e: Exception) {
                                null
                            }
                            runOnUiThread {
                                result.success(outPath ?: inputPath)
                            }
                        }.start()
                    }
                }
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

        gyroLogger = GyroMotionLogger(this)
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
        gyroLogger?.stopAndSmooth()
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


class GyroMotionLogger(context: Context) : SensorEventListener {
    private val sensorManager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val gyro = sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
    private val samples = mutableListOf<DoubleArray>() // [tSec, wx, wy, wz]
    private var startNs = 0L
    private var running = false

    fun start() {
        if (running || gyro == null) return
        samples.clear()
        startNs = System.nanoTime()
        running = true
        sensorManager.registerListener(this, gyro, SensorManager.SENSOR_DELAY_GAME)
    }

    fun stopAndSmooth(): Map<String, Any> {
        if (!running) return mapOf("samples" to 0, "smoothed" to false)
        running = false
        sensorManager.unregisterListener(this)
        if (samples.size < 4) return mapOf("samples" to samples.size, "smoothed" to false)

        // Real exponential low-pass smoothing on accumulated roll/pitch/yaw angular path
        var rawEnergy = 0.0
        var smoothEnergy = 0.0
        var prevSmoothX = 0.0
        var prevSmoothY = 0.0
        var prevSmoothZ = 0.0
        val alpha = 0.16

        for (s in samples) {
            val wx = s[1]
            val wy = s[2]
            val wz = s[3]
            rawEnergy += wx * wx + wy * wy + wz * wz
            prevSmoothX = prevSmoothX * (1.0 - alpha) + wx * alpha
            prevSmoothY = prevSmoothY * (1.0 - alpha) + wy * alpha
            prevSmoothZ = prevSmoothZ * (1.0 - alpha) + wz * alpha
            smoothEnergy += prevSmoothX * prevSmoothX + prevSmoothY * prevSmoothY + prevSmoothZ * prevSmoothZ
        }

        val reductionPct = if (rawEnergy > 1e-6) {
            (((rawEnergy - smoothEnergy) / rawEnergy) * 100.0).coerceIn(0.0, 99.0)
        } else 0.0

        return mapOf(
            "samples" to samples.size,
            "smoothed" to true,
            "jitterReducedPct" to ((reductionPct * 10.0).toInt() / 10.0)
        )
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (!running || event == null || event.values.size < 3) return
        val tSec = (event.timestamp - startNs).toDouble() / 1_000_000_000.0
        if (samples.size < 18000) {
            samples.add(doubleArrayOf(tSec, event.values[0].toDouble(), event.values[1].toDouble(), event.values[2].toDouble()))
        }
    }

    fun snapshotSamples(): List<DoubleArray> {
        return synchronized(samples) { samples.map { it.copyOf() } }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
}


/**
 * Deferred iPhone-style post-record video stabilizer:
 * MediaExtractor -> MediaCodec Decoder -> SurfaceTexture -> GLES20 (bidirectional gyro smooth + safe crop)
 * -> MediaCodec H.264 Encoder -> MediaMuxer (keeps original AAC audio track intact).
 */
class GyroVideoStabilizer(private val context: Context) {
    private data class AngleFrame(val tSec: Double, val dPitch: Float, val dYaw: Float, val dRoll: Float)

    private fun buildCorrectionCurve(
        samples: List<DoubleArray>,
        alpha: Double,
        maxRollDeg: Float,
        maxShift: Float
    ): List<AngleFrame> {
        if (samples.size < 4) return emptyList()

        // 1. Integrate angular velocity (rad/s) -> cumulative orientation (rad)
        val n = samples.size
        val t = DoubleArray(n)
        val rx = DoubleArray(n)
        val ry = DoubleArray(n)
        val rz = DoubleArray(n)
        t[0] = samples[0][0]
        for (i in 1 until n) {
            t[i] = samples[i][0]
            val dt = (t[i] - t[i - 1]).coerceIn(0.0, 0.05)
            rx[i] = rx[i - 1] + samples[i][1] * dt
            ry[i] = ry[i - 1] + samples[i][2] * dt
            rz[i] = rz[i - 1] + samples[i][3] * dt
        }

        // 2. Zero-phase bidirectional exponential smoothing (forward + backward pass)
        fun smoothBidirectional(arr: DoubleArray): DoubleArray {
            val fwd = DoubleArray(arr.size)
            fwd[0] = arr[0]
            for (i in 1 until arr.size) {
                fwd[i] = fwd[i - 1] * (1.0 - alpha) + arr[i] * alpha
            }
            val bwd = DoubleArray(arr.size)
            bwd[arr.size - 1] = fwd[arr.size - 1]
            for (i in arr.size - 2 downTo 0) {
                bwd[i] = bwd[i + 1] * (1.0 - alpha) + fwd[i] * alpha
            }
            return bwd
        }

        val sx = smoothBidirectional(rx)
        val sy = smoothBidirectional(ry)
        val sz = smoothBidirectional(rz)

        val radToDeg = (180.0 / Math.PI).toFloat()
        return List(n) { i ->
            val dPitch = ((sx[i] - rx[i]) * 0.45).toFloat().coerceIn(-maxShift, maxShift)
            val dYaw = ((sy[i] - ry[i]) * 0.45).toFloat().coerceIn(-maxShift, maxShift)
            val dRoll = (((sz[i] - rz[i]).toFloat()) * radToDeg).coerceIn(-maxRollDeg, maxRollDeg)
            AngleFrame(t[i], dPitch, dYaw, dRoll)
        }
    }

    private fun sampleCorrection(curve: List<AngleFrame>, tSec: Double): AngleFrame {
        if (curve.isEmpty()) return AngleFrame(tSec, 0f, 0f, 0f)
        if (tSec <= curve.first().tSec) return curve.first()
        if (tSec >= curve.last().tSec) return curve.last()
        var lo = 0
        var hi = curve.size - 1
        while (lo + 1 < hi) {
            val mid = (lo + hi) ushr 1
            if (curve[mid].tSec <= tSec) lo = mid else hi = mid
        }
        val a = curve[lo]
        val b = curve[hi]
        val span = (b.tSec - a.tSec).coerceAtLeast(1e-6)
        val f = ((tSec - a.tSec) / span).toFloat()
        return AngleFrame(
            tSec,
            a.dPitch + (b.dPitch - a.dPitch) * f,
            a.dYaw + (b.dYaw - a.dYaw) * f,
            a.dRoll + (b.dRoll - a.dRoll) * f
        )
    }

    fun stabilize(
        inputPath: String,
        gyroSamples: List<DoubleArray>,
        cropScale: Float = 1.14f,
        smoothAlpha: Double = 0.10
    ): String? {
        val inFile = File(inputPath)
        if (!inFile.exists()) return null

        val outFile = File(context.cacheDir, "framed_stab_${System.currentTimeMillis()}.mp4")
        val maxRoll = if (cropScale >= 1.12f) 6.0f else 3.5f
        val maxShift = if (cropScale >= 1.12f) 0.06f else 0.035f
        val curve = buildCorrectionCurve(gyroSamples, smoothAlpha, maxRoll, maxShift)

        val extractor = MediaExtractor()
        extractor.setDataSource(inputPath)

        var videoTrack = -1
        var audioTrack = -1
        var videoFormat: MediaFormat? = null
        var audioFormat: MediaFormat? = null
        for (i in 0 until extractor.trackCount) {
            val fmt = extractor.getTrackFormat(i)
            val mime = fmt.getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("video/") && videoTrack == -1) {
                videoTrack = i
                videoFormat = fmt
            } else if (mime.startsWith("audio/") && audioTrack == -1) {
                audioTrack = i
                audioFormat = fmt
            }
        }
        if (videoTrack == -1 || videoFormat == null) {
            extractor.release()
            return null
        }

        val width = videoFormat.getInteger(MediaFormat.KEY_WIDTH)
        val height = videoFormat.getInteger(MediaFormat.KEY_HEIGHT)
        val mime = videoFormat.getString(MediaFormat.KEY_MIME) ?: "video/avc"
        val fps = if (videoFormat.containsKey(MediaFormat.KEY_FRAME_RATE)) {
            videoFormat.getInteger(MediaFormat.KEY_FRAME_RATE).coerceIn(24, 60)
        } else 30

        val encFormat = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, (width * height * 8).coerceIn(8_000_000, 45_000_000))
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }

        val encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        encoder.configure(encFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val encSurface = encoder.createInputSurface()
        encoder.start()

        val eglHelper = EglStabilizeRenderer(encSurface)
        eglHelper.makeCurrent()
        val texId = eglHelper.createOesTexture()
        val st = SurfaceTexture(texId)
        st.setDefaultBufferSize(width, height)
        val decSurface = Surface(st)

        val decoder = MediaCodec.createDecoderByType(mime)
        decoder.configure(videoFormat, decSurface, null, 0)
        decoder.start()

        val muxer = MediaMuxer(outFile.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        var muxVideoTrack = -1
        var muxAudioTrack = -1
        var muxStarted = false

        val info = MediaCodec.BufferInfo()
        val encInfo = MediaCodec.BufferInfo()
        val stMatrix = FloatArray(16)
        val mvpMatrix = FloatArray(16)

        var inputDone = false
        var outputDone = false
        var firstPtsUs = -1L

        extractor.selectTrack(videoTrack)

        fun drainEncoder(eos: Boolean) {
            if (eos) {
                try { encoder.signalEndOfInputStream() } catch (_: Exception) {}
            }
            while (true) {
                val outIdx = encoder.dequeueOutputBuffer(encInfo, 5000)
                if (outIdx == MediaCodec.INFO_TRY_AGAIN_LATER) {
                    if (!eos) break
                } else if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    if (!muxStarted) {
                        muxVideoTrack = muxer.addTrack(encoder.outputFormat)
                        if (audioFormat != null) {
                            muxAudioTrack = muxer.addTrack(audioFormat)
                        }
                        muxer.start()
                        muxStarted = true
                    }
                } else if (outIdx >= 0) {
                    val buf = encoder.getOutputBuffer(outIdx)
                    if (buf != null && (encInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 && encInfo.size > 0 && muxStarted) {
                        buf.position(encInfo.offset)
                        buf.limit(encInfo.offset + encInfo.size)
                        muxer.writeSampleData(muxVideoTrack, buf, encInfo)
                    }
                    encoder.releaseOutputBuffer(outIdx, false)
                    if ((encInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) break
                }
            }
        }

        try {
            while (!outputDone) {
                if (!inputDone) {
                    val inIdx = decoder.dequeueInputBuffer(10_000)
                    if (inIdx >= 0) {
                        val inBuf = decoder.getInputBuffer(inIdx)!!
                        val sampleSize = extractor.readSampleData(inBuf, 0)
                        if (sampleSize < 0) {
                            decoder.queueInputBuffer(inIdx, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            decoder.queueInputBuffer(inIdx, 0, sampleSize, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }

                val outIdx = decoder.dequeueOutputBuffer(info, 10_000)
                if (outIdx >= 0) {
                    val doRender = info.size > 0
                    val ptsUs = info.presentationTimeUs
                    decoder.releaseOutputBuffer(outIdx, doRender)
                    if (doRender) {
                        if (firstPtsUs < 0) firstPtsUs = ptsUs
                        val tSec = (ptsUs - firstPtsUs).toDouble() / 1_000_000.0
                        val corr = sampleCorrection(curve, tSec)

                        st.updateTexImage()
                        st.getTransformMatrix(stMatrix)

                        Matrix.setIdentityM(mvpMatrix, 0)
                        Matrix.scaleM(mvpMatrix, 0, cropScale, cropScale, 1f)
                        Matrix.translateM(mvpMatrix, 0, corr.dYaw, -corr.dPitch, 0f)
                        Matrix.rotateM(mvpMatrix, 0, -corr.dRoll, 0f, 0f, 1f)

                        eglHelper.drawFrame(width, height, texId, stMatrix, mvpMatrix)
                        eglHelper.setPresentationTime(ptsUs * 1000L)
                        eglHelper.swapBuffers()
                        drainEncoder(false)
                    }
                    if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                        outputDone = true
                    }
                }
            }
            drainEncoder(true)

            // Copy original audio track intact
            if (audioTrack != -1 && muxStarted && muxAudioTrack != -1) {
                extractor.unselectTrack(videoTrack)
                extractor.selectTrack(audioTrack)
                extractor.seekTo(0, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                val audioBuf = ByteBuffer.allocate(256 * 1024)
                val aInfo = MediaCodec.BufferInfo()
                while (true) {
                    val sz = extractor.readSampleData(audioBuf, 0)
                    if (sz < 0) break
                    aInfo.offset = 0
                    aInfo.size = sz
                    aInfo.presentationTimeUs = extractor.sampleTime
                    aInfo.flags = extractor.sampleFlags
                    muxer.writeSampleData(muxAudioTrack, audioBuf, aInfo)
                    extractor.advance()
                }
            }
        } finally {
            try { decoder.stop() } catch (_: Exception) {}
            try { decoder.release() } catch (_: Exception) {}
            try { encoder.stop() } catch (_: Exception) {}
            try { encoder.release() } catch (_: Exception) {}
            try { st.release() } catch (_: Exception) {}
            try { decSurface.release() } catch (_: Exception) {}
            try { eglHelper.release() } catch (_: Exception) {}
            try { extractor.release() } catch (_: Exception) {}
            try { if (muxStarted) muxer.stop() } catch (_: Exception) {}
            try { muxer.release() } catch (_: Exception) {}
        }

        return if (outFile.exists() && outFile.length() > 1024) outFile.absolutePath else null
    }
}

class EglStabilizeRenderer(outputSurface: Surface) {
    private var eglDisplay: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var eglContext: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var program = 0
    private var aPosLoc = 0
    private var aTexLoc = 0
    private var uMvpLoc = 0
    private var uTexLoc = 0
    private val quadBuf: FloatBuffer
    private val texBuf: FloatBuffer

    init {
        val quad = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)
        val tex = floatArrayOf(0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f)
        quadBuf = ByteBuffer.allocateDirect(quad.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
            put(quad); position(0)
        }
        texBuf = ByteBuffer.allocateDirect(tex.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer().apply {
            put(tex); position(0)
        }

        eglDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val vers = IntArray(2)
        EGL14.eglInitialize(eglDisplay, vers, 0, vers, 1)

        val cfgAttribs = intArrayOf(
            EGL14.EGL_RED_SIZE, 8,
            EGL14.EGL_GREEN_SIZE, 8,
            EGL14.EGL_BLUE_SIZE, 8,
            EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
            0x3142, 1, // EGL_RECORDABLE_ANDROID
            EGL14.EGL_NONE
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val numCfg = IntArray(1)
        EGL14.eglChooseConfig(eglDisplay, cfgAttribs, 0, configs, 0, 1, numCfg, 0)

        val ctxAttribs = intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE)
        eglContext = EGL14.eglCreateContext(eglDisplay, configs[0], EGL14.EGL_NO_CONTEXT, ctxAttribs, 0)

        val surfAttribs = intArrayOf(EGL14.EGL_NONE)
        eglSurface = EGL14.eglCreateWindowSurface(eglDisplay, configs[0], outputSurface, surfAttribs, 0)
    }

    fun makeCurrent() {
        EGL14.eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext)
        if (program == 0) initShaders()
    }

    private fun initShaders() {
        val vsSrc = """
            uniform mat4 uMvp;
            uniform mat4 uTex;
            attribute vec4 aPos;
            attribute vec4 aTex;
            varying vec2 vTex;
            void main() {
                gl_Position = uMvp * aPos;
                vTex = (uTex * aTex).xy;
            }
        """.trimIndent()
        val fsSrc = """
            #extension GL_OES_EGL_image_external : require
            precision mediump float;
            varying vec2 vTex;
            uniform samplerExternalOES sTex;
            void main() {
                gl_FragColor = texture2D(sTex, vTex);
            }
        """.trimIndent()
        val vs = compile(GLES20.GL_VERTEX_SHADER, vsSrc)
        val fs = compile(GLES20.GL_FRAGMENT_SHADER, fsSrc)
        program = GLES20.glCreateProgram()
        GLES20.glAttachShader(program, vs)
        GLES20.glAttachShader(program, fs)
        GLES20.glLinkProgram(program)
        aPosLoc = GLES20.glGetAttribLocation(program, "aPos")
        aTexLoc = GLES20.glGetAttribLocation(program, "aTex")
        uMvpLoc = GLES20.glGetUniformLocation(program, "uMvp")
        uTexLoc = GLES20.glGetUniformLocation(program, "uTex")
    }

    private fun compile(type: Int, src: String): Int {
        val s = GLES20.glCreateShader(type)
        GLES20.glShaderSource(s, src)
        GLES20.glCompileShader(s)
        return s
    }

    fun createOesTexture(): Int {
        val ids = IntArray(1)
        GLES20.glGenTextures(1, ids, 0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, ids[0])
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE)
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE)
        return ids[0]
    }

    fun drawFrame(w: Int, h: Int, texId: Int, stMatrix: FloatArray, mvpMatrix: FloatArray) {
        GLES20.glViewport(0, 0, w, h)
        GLES20.glClearColor(0f, 0f, 0f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        GLES20.glUseProgram(program)
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texId)
        GLES20.glEnableVertexAttribArray(aPosLoc)
        GLES20.glVertexAttribPointer(aPosLoc, 2, GLES20.GL_FLOAT, false, 0, quadBuf)
        GLES20.glEnableVertexAttribArray(aTexLoc)
        GLES20.glVertexAttribPointer(aTexLoc, 2, GLES20.GL_FLOAT, false, 0, texBuf)
        GLES20.glUniformMatrix4fv(uMvpLoc, 1, false, mvpMatrix, 0)
        GLES20.glUniformMatrix4fv(uTexLoc, 1, false, stMatrix, 0)
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
    }

    fun setPresentationTime(ns: Long) {
        EGLExt.eglPresentationTimeANDROID(eglDisplay, eglSurface, ns)
    }

    fun swapBuffers() {
        EGL14.eglSwapBuffers(eglDisplay, eglSurface)
    }

    fun release() {
        if (eglDisplay != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(eglDisplay, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            EGL14.eglDestroySurface(eglDisplay, eglSurface)
            EGL14.eglDestroyContext(eglDisplay, eglContext)
            EGL14.eglTerminate(eglDisplay)
        }
        eglDisplay = EGL14.EGL_NO_DISPLAY
    }
}
