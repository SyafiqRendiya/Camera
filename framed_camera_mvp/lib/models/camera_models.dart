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

enum FramingState {
  idle,
  scanning,
  locked,
  aligned,
  capturing,
}

/// Portrait aspect ratio (width / height) for live WYSIWYG viewfinder crop
enum AspectRatioOption {
  r1x1('1:1', 1.0),
  r3x4('3:4', 3 / 4),
  r4x5('4:5', 4 / 5),
  r9x16('9:16', 9 / 16),
  full('Penuh', 0.0); // 0.0 means match screen

  final String label;
  final double value;
  const AspectRatioOption(this.label, this.value);
}

enum ZoomSpeed {
  slow('Slow', 540),
  cinematic('Cinematic', 360),
  standard('Standard', 220),
  fast('Fast', 95);

  final String label;
  final int durationMs;
  const ZoomSpeed(this.label, this.durationMs);
}

enum TimerOption {
  off('Nonaktif', 0),
  s3('3d', 3),
  s10('10d', 10);

  final String label;
  final int seconds;
  const TimerOption(this.label, this.seconds);
}

enum StabilizationPref {
  off('Off', 'FOV Penuh • Tanpa crop'),
  wide('Wide', 'Minimal crop • Stabilisasi halus'),
  balanced('Balanced', 'Seimbang FOV & stabilisasi'),
  stable('Stable', 'Prioritas stabilitas tinggi');

  final String label;
  final String subtitle;
  const StabilizationPref(this.label, this.subtitle);
}

enum FilmLook {
  clean('Asli', ''),
  gold('Gold', 'Film•C200'),
  portra('Portra', 'Film•P400'),
  cinestill('Cine', 'Film•800T'),
  trix('Tri-X', 'B&W•400');

  final String label;
  final String badge;
  const FilmLook(this.label, this.badge);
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

  const OverlayConfig({
    this.ruleOfThirds = true,
    this.goldenRatio = false,
    this.horizonLevel = true,
    this.centerMarker = true,
  });

  OverlayConfig copyWith({
    bool? ruleOfThirds,
    bool? goldenRatio,
    bool? horizonLevel,
    bool? centerMarker,
  }) {
    return OverlayConfig(
      ruleOfThirds: ruleOfThirds ?? this.ruleOfThirds,
      goldenRatio: goldenRatio ?? this.goldenRatio,
      horizonLevel: horizonLevel ?? this.horizonLevel,
      centerMarker: centerMarker ?? this.centerMarker,
    );
  }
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

  List<String> get availableStabilizationSummary {
    final items = <String>[];
    if (supportsOis) items.add('OIS');
    if (supportsEis) items.add('EIS');
    if (items.isEmpty) return ['No HW Stab'];
    return items;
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
