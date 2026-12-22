package com.example.framed_camera_mvp

import android.app.ActivityManager
import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "framed_pro/device_capabilities"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceCapabilities" -> {
                        try {
                            result.success(queryDeviceCapabilities())
                        } catch (e: Exception) {
                            result.error("CAPABILITY_ERROR", e.localizedMessage, null)
                        }
                    }
                    "getThermalStatus" -> {
                        result.success(readThermalStatus())
                    }
                    "getStorageAndMemory" -> {
                        result.success(readStorageAndMemory())
                    }
                    else -> result.notImplemented()
                }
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
            "availStorageGb" to String.format("%.1f", availGb).toDoubleOrNull() ?: 0.0
        )
    }
}
