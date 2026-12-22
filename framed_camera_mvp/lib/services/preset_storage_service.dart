import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import '../models/camera_models.dart';

class PresetStorageService {
  static Future<File> _presetFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/framed_pro_presets.json');
  }

  static Future<List<ProPreset>> loadPresets() async {
    try {
      final f = await _presetFile();
      if (!await f.exists()) {
        return const [
          ProPreset(
            name: 'Cinema 24',
            iso: 200,
            shutterDenom: 48,
            focusDistance: 0.0,
            kelvin: 5200,
            ev: -0.3,
            shutterAngle180: true,
            lookName: 'logFlat',
          ),
          ProPreset(
            name: 'Street Night',
            iso: 1600,
            shutterDenom: 60,
            focusDistance: 0.0,
            kelvin: 3800,
            ev: 0.0,
            shutterAngle180: false,
            lookName: 'cinestill',
          ),
        ];
      }
      final raw = await f.readAsString();
      final list = jsonDecode(raw);
      if (list is List) {
        return list
            .whereType<Map>()
            .map((e) => ProPreset.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (_) {}
    return [];
  }

  static Future<void> savePresets(List<ProPreset> presets) async {
    try {
      final f = await _presetFile();
      final jsonStr = jsonEncode(presets.map((p) => p.toJson()).toList());
      await f.writeAsString(jsonStr);
    } catch (_) {}
  }
}
