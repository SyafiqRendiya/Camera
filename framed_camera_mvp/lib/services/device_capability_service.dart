import 'dart:io';
import 'package:flutter/services.dart';
import '../models/camera_models.dart';

class CustomCubeLut {
  final String title;
  final int lutSize;
  final int sampleCount;
  final List<double> matrix;

  const CustomCubeLut({
    required this.title,
    required this.lutSize,
    required this.sampleCount,
    required this.matrix,
  });
}

class DeviceCapabilityService {
  static const MethodChannel _channel =
      MethodChannel('framed_pro/device_capabilities');
  static const MethodChannel _nativeCamChannel =
      MethodChannel('framed_pro/native_camera');
  static const EventChannel _audioEventChannel =
      EventChannel('framed_pro/audio_meter');

  static Future<DeviceCapabilities> fetchCapabilities() async {
    if (!Platform.isAndroid) {
      return const DeviceCapabilities();
    }
    try {
      final result = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'getDeviceCapabilities',
      );
      if (result != null) {
        return DeviceCapabilities.fromMap(result);
      }
    } on PlatformException {
      // Safe fallback
    }
    return const DeviceCapabilities();
  }

  static Future<String> fetchThermalStatus() async {
    if (!Platform.isAndroid) return 'NORMAL';
    try {
      final res = await _channel.invokeMethod<String>('getThermalStatus');
      return res ?? 'NORMAL';
    } on PlatformException {
      return 'UNKNOWN';
    }
  }

  static Future<void> startGyroLog() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('startGyroLog');
    } on PlatformException {}
  }

  static Future<Map<dynamic, dynamic>?> stopGyroLog() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<Map<dynamic, dynamic>>('stopGyroLog');
    } on PlatformException {
      return null;
    }
  }

  static Future<String> stabilizeVideo(String inputPath, String mode) async {
    if (!Platform.isAndroid) return inputPath;
    try {
      final out = await _channel.invokeMethod<String>('stabilizeVideo', {
        'inputPath': inputPath,
        'mode': mode,
      });
      return out ?? inputPath;
    } on PlatformException {
      return inputPath;
    }
  }

  static Future<bool> launchGoogleLens() async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('launchGoogleLens');
      return ok == true;
    } on PlatformException {
      return false;
    }
  }

  static Future<CustomCubeLut?> pickCubeLut() async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('pickCubeLut');
      if (res == null) return null;
      final rawMat = res['matrix'];
      final mat = <double>[];
      if (rawMat is List) {
        for (final v in rawMat) {
          if (v is num) mat.add(v.toDouble());
        }
      }
      if (mat.length != 20) return null;
      return CustomCubeLut(
        title: (res['title'] ?? 'Custom LUT').toString(),
        lutSize: (res['lutSize'] as num?)?.toInt() ?? 0,
        sampleCount: (res['sampleCount'] as num?)?.toInt() ?? 0,
        matrix: mat,
      );
    } on PlatformException {
      return null;
    }
  }

  static Stream<double> audioDbStream() {
    if (!Platform.isAndroid) {
      return const Stream<double>.empty();
    }
    return _audioEventChannel
        .receiveBroadcastStream()
        .map((event) => (event is num) ? event.toDouble() : -60.0);
  }

  static Future<bool> applyNativeParams(Map<String, dynamic> params) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _nativeCamChannel.invokeMethod<bool>('applyParams', params);
      return ok == true;
    } on PlatformException {
      return false;
    }
  }

  static Future<String?> captureNativePhoto() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _nativeCamChannel.invokeMethod<String>('capturePhoto');
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> startNativeVideo({int bitrate = 24000000, int fps = 30}) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _nativeCamChannel.invokeMethod<bool>('startVideo', {
        'bitrate': bitrate,
        'fps': fps,
      });
      return ok == true;
    } on PlatformException {
      return false;
    }
  }

  static Future<String?> stopNativeVideo() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _nativeCamChannel.invokeMethod<String>('stopVideo');
    } on PlatformException {
      return null;
    }
  }

  static Future<void> switchNativeLens(bool front) async {
    if (!Platform.isAndroid) return;
    try {
      await _nativeCamChannel.invokeMethod<bool>('switchLens', {'front': front});
    } on PlatformException {
      // ignore
    }
  }

  static Future<void> closeNativeCamera() async {
    if (!Platform.isAndroid) return;
    try {
      await _nativeCamChannel.invokeMethod<bool>('close');
    } on PlatformException {
      // ignore
    }
  }
}
