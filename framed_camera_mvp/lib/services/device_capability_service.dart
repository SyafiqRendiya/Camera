import 'dart:io';
import 'package:flutter/services.dart';
import '../models/camera_models.dart';

class DeviceCapabilityService {
  static const MethodChannel _channel =
      MethodChannel('framed_pro/device_capabilities');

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
      // Fallback safely without fake claims
    }
    return const DeviceCapabilities();
  }

  static Future<String> fetchThermalStatus() async {
    if (!Platform.isAndroid) return 'UNKNOWN';
    try {
      final status = await _channel.invokeMethod<String>('getThermalStatus');
      return status ?? 'UNKNOWN';
    } on PlatformException {
      return 'UNKNOWN';
    }
  }
}
