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
      // Safe fallback
    }
    return const DeviceCapabilities();
  }
}
