import 'package:flutter/material.dart';

enum CameraMode {
  street('JALANAN', false),
  video('VIDEO', true),
  photo('FOTO', false),
  pro('PRO', false),
  more('SELENGKAPNYA', false);

  final String label;
  final bool isVideo;
  const CameraMode(this.label, this.isVideo);
}

enum SubModeTag {
  none,
  film,
  macro,
  timelapse,
  longExposure,
  night,
  portrait,
  cinematic,
  tiltShift,
  highRes,
  docScan,
  whiteboard,
  pano,
  sloMo,
  dualView,
  groupPortrait,
}

enum VideoStabMode {
  off('OFF', 'No crop'),
  ois('OIS', 'Optical'),
  eisStandard('EIS Std', 'Balanced'),
  eisUltra('EIS Ultra', 'Max stable'),
  horizonLock('H-Lock', 'Gyro level');

  final String label;
  final String hint;
  const VideoStabMode(this.label, this.hint);
}

enum FramingState {
  idle,
  scanning,
  locked,
  aligned,
  capturing,
}

enum AspectRatioOption {
  r1x1('1:1', 1.0),
  r3x4('3:4', 3 / 4),
  r4x5('4:5', 4 / 5),
  r9x16('9:16', 9 / 16),
  full('Penuh', 0.0);

  final String label;
  final double value;
  const AspectRatioOption(this.label, this.value);
}

enum ZoomSpeed {
  slow('Slow', 0.065),
  cinematic('Cinematic', 0.11),
  standard('Standard', 0.18),
  fast('Fast', 0.30);

  final String label;
  final double springFactor;
  const ZoomSpeed(this.label, this.springFactor);
}

enum TimerOption {
  off('Nonaktif', 0),
  s3('3d', 3),
  s10('10d', 10);

  final String label;
  final int seconds;
  const TimerOption(this.label, this.seconds);
}

enum WbPreset {
  auto('AWB', 5500),
  daylight('Sun', 5600),
  cloudy('Cloud', 6500),
  tungsten('Tung', 3200),
  fluorescent('Fluo', 4300);

  final String label;
  final double kelvin;
  const WbPreset(this.label, this.kelvin);
}

enum VideoBitrateOption {
  b12('12 Mbps', 12000000),
  b24('24 Mbps', 24000000),
  b45('45 Mbps', 45000000),
  b60('60 Mbps', 60000000);

  final String label;
  final int bps;
  const VideoBitrateOption(this.label, this.bps);
}

enum FilmLook {
  clean('Asli', '', Color(0xFF3A3A40)),
  logFlat('LOG-8', 'FLAT', Color(0xFF6B7280)),
  gold('Lapangan', 'C200', Color(0xFFD99A3B)),
  portra('Portra', 'P400', Color(0xFFC9A690)),
  cinestill('Tepi laut', '800T', Color(0xFF3D6F91)),
  moody('Moody', 'K100', Color(0xFF3E4C4A)),
  fade('Fade', 'F200', Color(0xFF8C867B)),
  trix('Noir', 'TX400', Color(0xFF222224));

  final String label;
  final String badge;
  final Color swatch;
  const FilmLook(this.label, this.badge, this.swatch);

  List<double> get colorMatrix {
    switch (this) {
      case FilmLook.clean:
        return const [
          1, 0, 0, 0, 0,
          0, 1, 0, 0, 0,
          0, 0, 1, 0, 0,
          0, 0, 0, 1, 0,
        ];
      case FilmLook.logFlat:
        // Soft flat 8-bit grading curve preserving shadows/highlights
        return const [
          0.74, 0.04, 0.02, 0, 26,
          0.02, 0.76, 0.02, 0, 26,
          0.02, 0.04, 0.74, 0, 28,
          0, 0, 0, 1, 0,
        ];
      case FilmLook.gold:
        return const [
          1.12, 0.04, 0, 0, 6,
          0.02, 1.04, 0, 0, 2,
          0, 0, 0.86, 0, -4,
          0, 0, 0, 1, 0,
        ];
      case FilmLook.portra:
        return const [
          1.06, 0.02, 0, 0, 5,
          0, 1.02, 0, 0, 3,
          0, 0.02, 0.94, 0, 2,
          0, 0, 0, 1, 0,
        ];
      case FilmLook.cinestill:
        return const [
          0.92, 0, 0.04, 0, -4,
          0, 1.02, 0.04, 0, 2,
          0, 0.06, 1.16, 0, 10,
          0, 0, 0, 1, 0,
        ];
      case FilmLook.moody:
        return const [
          0.90, 0.08, 0.02, 0, -10,
          0.04, 0.96, 0.04, 0, -6,
          0.02, 0.06, 0.92, 0, -2,
          0, 0, 0, 1, 0,
        ];
      case FilmLook.fade:
        return const [
          0.90, 0.08, 0.04, 0, 14,
          0.05, 0.92, 0.04, 0, 12,
          0.04, 0.06, 0.86, 0, 10,
          0, 0, 0, 1, 0,
        ];
      case FilmLook.trix:
        return const [
          0.38, 0.65, 0.14, 0, -18,
          0.38, 0.65, 0.14, 0, -18,
          0.38, 0.65, 0.14, 0, -18,
          0, 0, 0, 1, 0,
        ];
    }
  }
}

enum FrameStyle {
  none('None'),
  thinWhite('Border'),
  polaroid('Instant'),
  filmStrip('Film');

  final String label;
  const FrameStyle(this.label);
}

class OverlayConfig {
  final bool ruleOfThirds;
  final bool goldenRatio;
  final bool horizonLevel;
  final bool centerMarker;
  final bool focusPeaking;
  final bool zebraStripes;
  final bool histogram;
  final bool audioMeter;

  const OverlayConfig({
    this.ruleOfThirds = true,
    this.goldenRatio = false,
    this.horizonLevel = true,
    this.centerMarker = true,
    this.focusPeaking = false,
    this.zebraStripes = false,
    this.histogram = false,
    this.audioMeter = false,
  });

  OverlayConfig copyWith({
    bool? ruleOfThirds,
    bool? goldenRatio,
    bool? horizonLevel,
    bool? centerMarker,
    bool? focusPeaking,
    bool? zebraStripes,
    bool? histogram,
    bool? audioMeter,
  }) {
    return OverlayConfig(
      ruleOfThirds: ruleOfThirds ?? this.ruleOfThirds,
      goldenRatio: goldenRatio ?? this.goldenRatio,
      horizonLevel: horizonLevel ?? this.horizonLevel,
      centerMarker: centerMarker ?? this.centerMarker,
      focusPeaking: focusPeaking ?? this.focusPeaking,
      zebraStripes: zebraStripes ?? this.zebraStripes,
      histogram: histogram ?? this.histogram,
      audioMeter: audioMeter ?? this.audioMeter,
    );
  }
}

class ProPreset {
  final String name;
  final int iso;
  final int shutterDenom;
  final double focusDistance;
  final double kelvin;
  final double ev;
  final bool shutterAngle180;
  final String lookName;

  const ProPreset({
    required this.name,
    required this.iso,
    required this.shutterDenom,
    required this.focusDistance,
    required this.kelvin,
    required this.ev,
    required this.shutterAngle180,
    required this.lookName,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'iso': iso,
        'shutterDenom': shutterDenom,
        'focusDistance': focusDistance,
        'kelvin': kelvin,
        'ev': ev,
        'shutterAngle180': shutterAngle180,
        'lookName': lookName,
      };

  factory ProPreset.fromJson(Map<String, dynamic> j) => ProPreset(
        name: (j['name'] ?? 'Preset').toString(),
        iso: (j['iso'] as num?)?.toInt() ?? 400,
        shutterDenom: (j['shutterDenom'] as num?)?.toInt() ?? 125,
        focusDistance: (j['focusDistance'] as num?)?.toDouble() ?? 0.0,
        kelvin: (j['kelvin'] as num?)?.toDouble() ?? 5500.0,
        ev: (j['ev'] as num?)?.toDouble() ?? 0.0,
        shutterAngle180: j['shutterAngle180'] == true,
        lookName: (j['lookName'] ?? 'clean').toString(),
      );
}

class DeviceCapabilities {
  final String cameraId;
  final String hardwareLevel;
  final int physicalCameraCount;
  final int totalCameraIds;
  final bool supportsManualSensor;
  final bool supportsRaw;
  final bool supportsReadSensorSettings;
  final bool supportsOis;
  final bool supportsEis;
  final bool supportsFaceDetect;
  final bool supportsConcurrent;
  final bool supportsHlg10;
  final double maxJpegMp;
  final String maxJpegSize;
  final int maxFps;
  final int minIso;
  final int maxIso;
  final int minExposureNs;
  final int maxExposureNs;
  final int evMin;
  final int evMax;
  final double evStep;
  final bool supportsManualFocus;
  final double minFocusDistance;
  final double minZoom;
  final double maxZoom;
  final List<double> focalLengthsMm;
  final String thermalStatus;
  final int totalRamMb;
  final int availRamMb;
  final double availStorageGb;
  final int sdkInt;
  final String deviceModel;

  const DeviceCapabilities({
    this.cameraId = '0',
    this.hardwareLevel = 'UNKNOWN',
    this.physicalCameraCount = 0,
    this.totalCameraIds = 1,
    this.supportsManualSensor = false,
    this.supportsRaw = false,
    this.supportsReadSensorSettings = false,
    this.supportsOis = false,
    this.supportsEis = false,
    this.supportsFaceDetect = false,
    this.supportsConcurrent = false,
    this.supportsHlg10 = false,
    this.maxJpegMp = 0.0,
    this.maxJpegSize = 'Unknown',
    this.maxFps = 30,
    this.minIso = 100,
    this.maxIso = 3200,
    this.minExposureNs = 100000,
    this.maxExposureNs = 100000000,
    this.evMin = -4,
    this.evMax = 4,
    this.evStep = 0.33,
    this.supportsManualFocus = false,
    this.minFocusDistance = 0.0,
    this.minZoom = 1.0,
    this.maxZoom = 4.0,
    this.focalLengthsMm = const [],
    this.thermalStatus = 'NORMAL',
    this.totalRamMb = 0,
    this.availRamMb = 0,
    this.availStorageGb = 0.0,
    this.sdkInt = 0,
    this.deviceModel = 'Android Device',
  });

  String get performanceProfile {
    if (hardwareLevel == 'LEVEL_3' && totalRamMb >= 8000) return 'Flagship Adaptive';
    if ((hardwareLevel == 'FULL' || hardwareLevel == 'LEVEL_3') && totalRamMb >= 5000) {
      return 'Balanced Pro';
    }
    return 'Lite Responsive';
  }

  List<VideoStabMode> get supportedVideoStabModes {
    final modes = <VideoStabMode>[VideoStabMode.off];
    if (supportsOis) modes.add(VideoStabMode.ois);
    if (supportsEis) {
      modes.add(VideoStabMode.eisStandard);
      modes.add(VideoStabMode.eisUltra);
    }
    modes.add(VideoStabMode.horizonLock);
    return modes;
  }

  factory DeviceCapabilities.fromMap(Map<dynamic, dynamic> map) {
    final rawFocals = map['focalLengthsMm'];
    final focals = <double>[];
    if (rawFocals is List) {
      for (final f in rawFocals) {
        if (f is num) focals.add(f.toDouble());
      }
    }
    return DeviceCapabilities(
      cameraId: (map['cameraId'] ?? '0').toString(),
      hardwareLevel: (map['hardwareLevel'] ?? 'UNKNOWN').toString(),
      physicalCameraCount: (map['physicalCameraCount'] as num?)?.toInt() ?? 0,
      totalCameraIds: (map['totalCameraIds'] as num?)?.toInt() ?? 1,
      supportsManualSensor: map['supportsManualSensor'] == true,
      supportsRaw: map['supportsRaw'] == true,
      supportsReadSensorSettings: map['supportsReadSensorSettings'] == true,
      supportsOis: map['supportsOis'] == true,
      supportsEis: map['supportsEis'] == true,
      supportsFaceDetect: map['supportsFaceDetect'] == true,
      supportsConcurrent: map['supportsConcurrent'] == true,
      supportsHlg10: map['supportsHlg10'] == true,
      maxJpegMp: (map['maxJpegMp'] as num?)?.toDouble() ?? 0.0,
      maxJpegSize: (map['maxJpegSize'] ?? 'Unknown').toString(),
      maxFps: (map['maxFps'] as num?)?.toInt() ?? 30,
      minIso: (map['minIso'] as num?)?.toInt() ?? 100,
      maxIso: (map['maxIso'] as num?)?.toInt() ?? 3200,
      minExposureNs: (map['minExposureNs'] as num?)?.toInt() ?? 100000,
      maxExposureNs: (map['maxExposureNs'] as num?)?.toInt() ?? 100000000,
      evMin: (map['evMin'] as num?)?.toInt() ?? -4,
      evMax: (map['evMax'] as num?)?.toInt() ?? 4,
      evStep: (map['evStep'] as num?)?.toDouble() ?? 0.33,
      supportsManualFocus: map['supportsManualFocus'] == true,
      minFocusDistance: (map['minFocusDistance'] as num?)?.toDouble() ?? 0.0,
      minZoom: (map['minZoom'] as num?)?.toDouble() ?? 1.0,
      maxZoom: (map['maxZoom'] as num?)?.toDouble() ?? 4.0,
      focalLengthsMm: focals,
      thermalStatus: (map['thermalStatus'] ?? 'UNKNOWN').toString(),
      totalRamMb: (map['totalRamMb'] as num?)?.toInt() ?? 0,
      availRamMb: (map['availRamMb'] as num?)?.toInt() ?? 0,
      availStorageGb: (map['availStorageGb'] as num?)?.toDouble() ?? 0.0,
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      deviceModel: (map['deviceModel'] ?? 'Android Device').toString(),
    );
  }
}
