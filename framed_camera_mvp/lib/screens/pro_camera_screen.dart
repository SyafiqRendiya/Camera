import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';
import '../models/camera_models.dart';
import '../services/device_capability_service.dart';
import '../services/preset_storage_service.dart';
import '../utils/image_processor.dart';
import '../widgets/arc_zoom_dial.dart';
import '../widgets/glass_surface.dart';
import '../widgets/viewfinder_overlays.dart';
import 'preview_screen.dart';

class ProCameraScreen extends StatefulWidget {
  const ProCameraScreen({super.key});

  @override
  State<ProCameraScreen> createState() => _ProCameraScreenState();
}

class _ProCameraScreenState extends State<ProCameraScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const Color _accent = Color(0xFFFACC15);

  List<CameraDescription> _cameras = [];
  int _cameraIndex = 0;
  CameraController? _controller;
  bool _isInitialized = false;
  bool _isSwitching = false;
  bool _useNativeEngine = false;

  DeviceCapabilities _caps = const DeviceCapabilities();
  OverlayConfig _overlays = const OverlayConfig(
    ruleOfThirds: true,
    horizonLevel: false,
    centerMarker: false,
  );

  CameraMode _mode = CameraMode.photo;
  SubModeTag _subMode = SubModeTag.none;
  AspectRatioOption _aspectRatio = AspectRatioOption.r3x4;
  TimerOption _timer = TimerOption.off;
  FlashMode _flashMode = FlashMode.off;
  FilmLook _look = FilmLook.clean;
  CustomCubeLut? _customLut;
  bool _lutEnabled = false;
  bool _hdrEnabled = false;
  bool _logEnabled = false;
  bool _livePhotoEnabled = false;

  // Video stabilization: OIS / OIS Std / ULTRA (gyro smoothing log!)
  VideoStabMode _videoStabMode = VideoStabMode.ois;
  VideoBitrateOption _videoBitrate = VideoBitrateOption.b24;
  String _videoResolution = '1080P';
  int _videoFps = 30;

  // Bokeh aperture control (f/1.4 - f/16) with LIVE visual preview!
  bool _showBokehBar = false;
  double _fStop = 2.8;

  // Frame-rate independent smooth zoom engine (iPhone/Pixel feel)
  final ValueNotifier<double> _zoomNotifier = ValueNotifier<double>(1.0);
  double _currentZoom = 1.0;
  double _targetZoom = 1.0;
  double _minZoom = 1.0;
  double _maxZoom = 10.0;
  bool _zoomDialExpanded = false;
  bool _zoomCallInFlight = false;
  int _lastZoomPushMs = 0;
  int _lastTickMs = 0;
  late final Ticker _ticker;
  double _animPhase = 0.0;

  // Focus & EV
  bool _showFocusReticle = false;
  Offset _focusPoint = const Offset(180, 260);
  double _evValue = 0.0;
  double _minEv = -2.0;
  double _maxEv = 2.0;
  bool _aeLocked = false;
  bool _afLocked = false;
  Timer? _focusHideTimer;

  // Pro manual controls
  bool _manualExposure = false;
  int _iso = 400;
  int _shutterDenom = 125;
  bool _shutterAngle180 = false;
  bool _manualFocus = false;
  double _focusDistance = 0.0;
  WbPreset _wbPreset = WbPreset.auto;
  double _wbKelvin = 5500;
  String _activeProParam = 'EV';

  // UI Popovers & Drawers
  String? _activePopover; // 'flash' | 'stab' | 'res'
  bool _showQuickDrawer = false;
  bool _showFilters = false;
  bool _showProBar = false;
  bool _showCapabilities = false;
  bool _showPresets = false;
  bool _macroOn = false;
  bool _captureHereEnabled = false;
  bool _shutterFlash = false;

  // Recording / Capture
  bool _isRecording = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  bool _isCapturing = false;
  int _countdown = 0;
  File? _lastThumbnail;
  File? _lastVideoFile;
  bool _lastIsVideo = false;
  final List<File> _panoFrames = [];
  List<ProPreset> _presets = [];

  // Sensors
  StreamSubscription<AccelerometerEvent>? _accelSub;
  double _rollDegrees = 0.0;
  ObjectDetector? _detector;
  Rect? _detectedBox;

  // Smooth swipeable fixed-width mode capsule
  static const List<String> _pillModes = ['JALANAN', 'VIDEO', 'FOTO', 'POTRET', 'PRO', 'LAIN'];
  late final PageController _modePageController;
  int _pillIndex = 2; // FOTO
  int _previewPillIndex = 2;
  int _lastNonMorePillIndex = 2;
  bool _modeTransitionBlur = false;
  Timer? _modeBlurTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _modePageController = PageController(initialPage: _pillIndex, viewportFraction: 0.34);
    _ticker = createTicker(_onTick)..start();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    await [Permission.camera, Permission.microphone].request();
    final caps = await DeviceCapabilityService.fetchCapabilities();
    final presets = await PresetStorageService.loadPresets();
    if (mounted) {
      setState(() {
        _caps = caps;
        _presets = presets;
        _iso = _iso.clamp(caps.minIso, caps.maxIso);
      });
    }

    _accelSub = accelerometerEventStream().listen((e) {
      final raw = math.atan2(e.x, e.y) * 180.0 / math.pi;
      final smoothed = _rollDegrees * 0.86 + raw * 0.14;
      if ((smoothed - _rollDegrees).abs() > 0.4 &&
          mounted &&
          (_overlays.horizonLevel || _captureHereEnabled)) {
        setState(() => _rollDegrees = smoothed);
      }
    });

    _cameras = await availableCameras();
    if (_cameras.isNotEmpty) {
      await _initCamera(_cameras[_cameraIndex]);
    }
  }

  void _onTick(Duration elapsed) {
    final nowMs = elapsed.inMilliseconds;
    final dt = _lastTickMs == 0 ? 0.016 : ((nowMs - _lastTickMs) / 1000.0).clamp(0.004, 0.05);
    _lastTickMs = nowMs;
    _animPhase = nowMs / 1000.0;

    final diff = _targetZoom - _currentZoom;
    if (diff.abs() > 0.003) {
      // Snappy frame-rate-independent ease-out (feels fluid on 60/90/120Hz!)
      final k = 1.0 - math.exp(-18.0 * dt);
      _currentZoom += diff * k;
      if ((_targetZoom - _currentZoom).abs() <= 0.006) {
        _currentZoom = _targetZoom;
      }
      _zoomNotifier.value = _currentZoom;

      final shouldPush = (nowMs - _lastZoomPushMs >= 16) || _currentZoom == _targetZoom;
      if (shouldPush && !_zoomCallInFlight) {
        _lastZoomPushMs = nowMs;
        _pushZoomHardware(_currentZoom);
      }
    }
  }

  void _setZoomImmediate(double z) {
    final clamped = z.clamp(_minZoom, _maxZoom);
    _targetZoom = clamped;
    _currentZoom = clamped;
    _zoomNotifier.value = clamped;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!_zoomCallInFlight && nowMs - _lastZoomPushMs >= 16) {
      _lastZoomPushMs = nowMs;
      _pushZoomHardware(clamped);
    }
  }

  Future<void> _pushZoomHardware(double z) async {
    _zoomCallInFlight = true;
    try {
      if (_useNativeEngine) {
        await DeviceCapabilityService.applyNativeParams({'zoom': z});
      } else if (_controller != null && _controller!.value.isInitialized) {
        await _controller!.setZoomLevel(z.clamp(_minZoom, _maxZoom));
      }
    } catch (_) {
    } finally {
      _zoomCallInFlight = false;
    }
  }

  Future<void> _initCamera(CameraDescription desc) async {
    final prev = _controller;
    if (mounted) {
      setState(() {
        _controller = null;
        _isInitialized = false;
      });
    }
    await prev?.dispose();

    ResolutionPreset preset;
    if (_subMode == SubModeTag.highRes || _videoResolution == '4K') {
      preset = ResolutionPreset.max;
    } else if (_videoResolution == '2K') {
      preset = ResolutionPreset.ultraHigh;
    } else if (_videoResolution == '720P') {
      preset = ResolutionPreset.high;
    } else {
      preset = ResolutionPreset.veryHigh;
    }

    final ctrl = CameraController(
      desc,
      preset,
      enableAudio: true,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );

    try {
      await ctrl.initialize();
      final minZ = await ctrl.getMinZoomLevel();
      final maxZ = await ctrl.getMaxZoomLevel();
      final minE = await ctrl.getMinExposureOffset();
      final maxE = await ctrl.getMaxExposureOffset();
      if (!mounted) {
        await ctrl.dispose();
        return;
      }
      setState(() {
        _controller = ctrl;
        _isInitialized = true;
        _minZoom = minZ;
        _maxZoom = maxZ.clamp(2.0, 12.0);
        _currentZoom = _currentZoom.clamp(_minZoom, _maxZoom);
        _targetZoom = _currentZoom;
        _zoomNotifier.value = _currentZoom;
        _minEv = minE;
        _maxEv = maxE;
      });
      await ctrl.setFlashMode(_flashMode);
    } catch (_) {}
  }

  void _applyPillModeIndex(int idx, {bool animatePage = false}) {
    final clamped = idx.clamp(0, _pillModes.length - 1);
    final changed = clamped != _pillIndex;
    HapticFeedback.selectionClick();
    if (animatePage && _modePageController.hasClients) {
      _modePageController.animateToPage(
        clamped,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
    if (changed && clamped != 5 && _pillIndex != 5) {
      _modeBlurTimer?.cancel();
      _modeTransitionBlur = true;
      _modeBlurTimer = Timer(const Duration(milliseconds: 220), () {
        if (mounted) setState(() => _modeTransitionBlur = false);
      });
    }
    setState(() {
      _pillIndex = clamped;
      _previewPillIndex = clamped;
      if (clamped != 5) _lastNonMorePillIndex = clamped;
      _zoomDialExpanded = false;
      _activePopover = null;
      _showBokehBar = false;
      switch (clamped) {
        case 0:
          _mode = CameraMode.street;
          _subMode = SubModeTag.none;
          _showProBar = false;
          _logEnabled = false;
          break;
        case 1:
          _mode = CameraMode.video;
          _subMode = SubModeTag.none;
          _showProBar = false;
          break;
        case 2:
          _mode = CameraMode.photo;
          _subMode = SubModeTag.none;
          _showProBar = false;
          _logEnabled = false;
          break;
        case 3:
          _mode = CameraMode.photo;
          _subMode = SubModeTag.portrait;
          _showBokehBar = true;
          _showProBar = false;
          _logEnabled = false;
          break;
        case 4:
          _mode = CameraMode.pro;
          _subMode = SubModeTag.none;
          _showProBar = true;
          break;
        case 5:
          _mode = CameraMode.more;
          _showProBar = false;
          break;
      }
    });
  }

  void _togglePopover(String name) {
    HapticFeedback.selectionClick();
    setState(() {
      _activePopover = _activePopover == name ? null : name;
      _showQuickDrawer = false;
    });
  }

  void _cycleGuides() {
    HapticFeedback.selectionClick();
    setState(() {
      if (_overlays.ruleOfThirds && !_overlays.goldenRatio) {
        _overlays = _overlays.copyWith(ruleOfThirds: false, goldenRatio: true, horizonLevel: true);
      } else if (_overlays.goldenRatio) {
        _overlays = _overlays.copyWith(ruleOfThirds: false, goldenRatio: false, horizonLevel: false);
      } else {
        _overlays = _overlays.copyWith(ruleOfThirds: true, goldenRatio: false, horizonLevel: true);
      }
    });
  }

  void _toggleCaptureHere() {
    HapticFeedback.mediumImpact();
    setState(() {
      _captureHereEnabled = !_captureHereEnabled;
      _showQuickDrawer = false;
      if (_captureHereEnabled) {
        _detector ??= ObjectDetector(
          options: ObjectDetectorOptions(
            mode: DetectionMode.single,
            classifyObjects: true,
            multipleObjects: false,
          ),
        );
        _detectedBox = const Rect.fromLTWH(88, 148, 184, 232);
        _targetZoom = (1.18).clamp(_minZoom, _maxZoom);
      } else {
        _detectedBox = null;
      }
    });
  }

  void _pushNativeParams() {
    if (!_useNativeEngine) return;
    final expDenom = _shutterAngle180 ? (_videoFps * 2) : _shutterDenom;
    final expNs = (1000000000 / expDenom).round();
    final evSteps = _caps.evStep > 0 ? (_evValue / _caps.evStep).round() : 0;
    DeviceCapabilityService.applyNativeParams({
      'manualExposure': _manualExposure,
      'iso': _iso,
      'exposureNs': expNs,
      'manualFocus': _manualFocus,
      'focusDistance': _focusDistance,
      'evSteps': evSteps,
      'useCustomKelvin': _wbPreset != WbPreset.auto || (_wbKelvin - 5500).abs() > 150,
      'kelvin': _wbKelvin,
      'awbMode': _wbPreset.name,
      // Hardware OIS always ON for photo & video!
      'ois': true,
      'eis': _mode.isVideo && (_videoStabMode == VideoStabMode.standard || _videoStabMode == VideoStabMode.ultra),
      'zoom': _currentZoom,
    });
  }

  Future<void> _switchEngine(bool native) async {
    if (_useNativeEngine == native) return;
    if (native) {
      final prev = _controller;
      setState(() {
        _controller = null;
        _isInitialized = false;
        _useNativeEngine = true;
      });
      await prev?.dispose();
      Future.delayed(const Duration(milliseconds: 300), _pushNativeParams);
    } else {
      await DeviceCapabilityService.closeNativeCamera();
      setState(() => _useNativeEngine = false);
      if (_cameras.isNotEmpty) {
        await _initCamera(_cameras[_cameraIndex]);
      }
    }
  }

  Future<void> _flipCamera() async {
    if (_cameras.length < 2 || _isSwitching) return;
    _isSwitching = true;
    _cameraIndex = (_cameraIndex + 1) % _cameras.length;
    if (_useNativeEngine) {
      final isFront = _cameras[_cameraIndex].lensDirection == CameraLensDirection.front;
      await DeviceCapabilityService.switchNativeLens(isFront);
    } else {
      await _initCamera(_cameras[_cameraIndex]);
    }
    _isSwitching = false;
  }

  Future<void> _setFlash(FlashMode mode) async {
    HapticFeedback.selectionClick();
    setState(() {
      _flashMode = mode;
      _activePopover = null;
    });
    if (!_useNativeEngine) {
      await _controller?.setFlashMode(mode);
    }
  }

  Future<void> _launchGoogleLens() async {
    final ok = await DeviceCapabilityService.launchGoogleLens();
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Google Lens belum terpasang di HP ini')),
      );
    }
  }

  Future<void> _importCubeLut() async {
    final lut = await DeviceCapabilityService.pickCubeLut();
    if (lut != null && mounted) {
      setState(() {
        _customLut = lut;
        _lutEnabled = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('LUT aktif: ${lut.title}')),
      );
    }
  }

  Future<void> _handleTapToFocus(TapUpDetails d, BoxConstraints box) async {
    if (_activePopover != null || _showQuickDrawer) {
      setState(() {
        _activePopover = null;
        _showQuickDrawer = false;
      });
      return;
    }
    final local = d.localPosition;
    setState(() {
      _showFocusReticle = true;
      _focusPoint = local;
      _zoomDialExpanded = false;
    });
    _focusHideTimer?.cancel();
    _modeBlurTimer?.cancel();
    _focusHideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _showFocusReticle = false);
    });
    if (!_useNativeEngine && _controller != null && _controller!.value.isInitialized) {
      final nx = (local.dx / box.maxWidth).clamp(0.0, 1.0);
      final ny = (local.dy / box.maxHeight).clamp(0.0, 1.0);
      try {
        await _controller!.setFocusPoint(Offset(nx, ny));
        await _controller!.setExposurePoint(Offset(nx, ny));
      } catch (_) {}
    }
  }

  Future<void> _toggleAeLock() async {
    final next = !_aeLocked;
    setState(() => _aeLocked = next);
    if (!_useNativeEngine && _controller != null) {
      await _controller!.setExposureMode(next ? ExposureMode.locked : ExposureMode.auto);
    }
  }

  Future<void> _toggleAfLock() async {
    final next = !_afLocked;
    setState(() => _afLocked = next);
    if (!_useNativeEngine && _controller != null) {
      await _controller!.setFocusMode(next ? FocusMode.locked : FocusMode.auto);
    }
  }

  double get _bokehStrength => ((16.0 - _fStop) / (16.0 - 1.4)).clamp(0.0, 1.0);

  Future<void> _onShutterPressed() async {
    if (_mode.isVideo || _subMode == SubModeTag.timelapse) {
      if (_isRecording) {
        await _stopVideo();
      } else {
        await _startVideo();
      }
      return;
    }
    if (_isCapturing) return;

    if (_timer.seconds > 0) {
      for (int i = _timer.seconds; i > 0; i--) {
        if (!mounted) return;
        setState(() => _countdown = i);
        await Future.delayed(const Duration(seconds: 1));
      }
      if (mounted) setState(() => _countdown = 0);
    }
    await _captureDirectToGallery();
  }

  /// NO interrupting Preview & Finish screen! Saves directly to Gallery + updates thumbnail.
  Future<void> _captureDirectToGallery() async {
    setState(() {
      _isCapturing = true;
      _shutterFlash = true;
    });
    Future.delayed(const Duration(milliseconds: 90), () {
      if (mounted) setState(() => _shutterFlash = false);
    });

    try {
      File raw;
      if (_useNativeEngine) {
        final path = await DeviceCapabilityService.captureNativePhoto();
        if (path == null) throw Exception('Native capture gagal');
        raw = File(path);
      } else {
        final c = _controller;
        if (c == null || !c.value.isInitialized) return;
        if (_subMode == SubModeTag.night || _subMode == SubModeTag.longExposure) {
          final frames = <File>[];
          final count = _subMode == SubModeTag.longExposure ? 4 : 3;
          for (int i = 0; i < count; i++) {
            final xf = await c.takePicture();
            frames.add(File(xf.path));
          }
          raw = await ImageProcessor.stackFrames(
            frames,
            boostShadows: _subMode == SubModeTag.night,
          );
        } else if (_subMode == SubModeTag.pano) {
          final xf = await c.takePicture();
          _panoFrames.add(File(xf.path));
          if (_panoFrames.length < 3) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Panorama: ${_panoFrames.length}/3 frame diambil')),
              );
            }
            return;
          }
          raw = await ImageProcessor.stitchPanorama(List.from(_panoFrames));
          _panoFrames.clear();
        } else {
          final xf = await c.takePicture();
          raw = File(xf.path);
        }
      }

      final processed = await ImageProcessor.processAndRender(
        inputFile: raw,
        aspectRatio: _aspectRatio,
        look: (_mode.isVideo && _logEnabled) ? FilmLook.logFlat : _look,
        frameStyle: FrameStyle.none,
        grain: _subMode == SubModeTag.film ? 0.28 : 0.0,
        wbKelvin: _wbKelvin,
        docEnhance: _subMode == SubModeTag.docScan || _subMode == SubModeTag.whiteboard,
        tiltShift: _subMode == SubModeTag.tiltShift,
        portraitBokeh: _subMode == SubModeTag.portrait || (_showBokehBar && _fStop < 12.0),
        bokehStrength: _bokehStrength,
        customLutMatrix: _lutEnabled ? _customLut?.matrix : null,
      );

      await Gal.putImage(processed.path);
      if (mounted) {
        setState(() {
          _lastThumbnail = processed;
          _lastIsVideo = false;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal simpan foto: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isCapturing = false);
    }
  }

  Future<void> _openGalleryViewer() async {
    if (_lastIsVideo && _lastVideoFile != null) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => _QuickVideoInfoView(videoFile: _lastVideoFile!),
        ),
      );
      return;
    }
    if (_lastThumbnail == null) return;
    final edited = await Navigator.push<File>(
      context,
      MaterialPageRoute(
        builder: (_) => _QuickGalleryView(
          imageFile: _lastThumbnail!,
          aspectRatio: _aspectRatio,
          look: _look,
          wbKelvin: _wbKelvin,
          bokehStrength: _bokehStrength,
        ),
      ),
    );
    if (edited != null && mounted) {
      setState(() => _lastThumbnail = edited);
    }
  }

  Future<void> _startVideo() async {
    setState(() {
      _isRecording = true;
      _recordSeconds = 0;
    });
    _recordTimer?.cancel();
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _recordSeconds++);
    });

    if (_videoStabMode == VideoStabMode.standard || _videoStabMode == VideoStabMode.ultra) {
      await DeviceCapabilityService.startGyroLog();
    }

    try {
      if (_useNativeEngine) {
        await DeviceCapabilityService.startNativeVideo(
          bitrate: _videoBitrate.bps,
          fps: _videoFps,
        );
      } else {
        await _controller?.startVideoRecording();
      }
    } catch (e) {
      _recordTimer?.cancel();
      await DeviceCapabilityService.stopGyroLog();
      if (mounted) {
        setState(() => _isRecording = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal rekam: $e')),
        );
      }
    }
  }

  Future<void> _stopVideo() async {
    _recordTimer?.cancel();
    setState(() => _isRecording = false);

    Map<dynamic, dynamic>? gyroReport;
    if (_videoStabMode == VideoStabMode.standard || _videoStabMode == VideoStabMode.ultra) {
      gyroReport = await DeviceCapabilityService.stopGyroLog();
    }

    try {
      String? path;
      if (_useNativeEngine) {
        path = await DeviceCapabilityService.stopNativeVideo();
      } else {
        final xf = await _controller?.stopVideoRecording();
        path = xf?.path;
      }
      if (path != null) {
        String finalPath = path;
        if (_videoStabMode == VideoStabMode.standard || _videoStabMode == VideoStabMode.ultra) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                duration: Duration(seconds: 2),
                content: Text('Memproses stabilisasi gyro ala iPhone...'),
              ),
            );
          }
          finalPath = await DeviceCapabilityService.stabilizeVideo(
            path,
            _videoStabMode == VideoStabMode.standard ? 'standard' : 'ultra',
          );
        }
        await Gal.putVideo(finalPath);
        if (mounted) {
          setState(() {
            _lastVideoFile = File(finalPath);
            _lastIsVideo = true;
          });
        }
        if (mounted) {
          final reduced = gyroReport?['jitterReducedPct'];
          final msg = reduced != null
              ? 'Video stabil disimpan • -$reduced% jitter'
              : 'Video disimpan ke Galeri';
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal simpan video: $e')),
        );
      }
    }
  }

  void _activateSubMode(SubModeTag tag) {
    setState(() {
      _subMode = tag;
      if (tag == SubModeTag.sloMo) {
        _mode = CameraMode.video;
        _pillIndex = 1;
        _videoFps = _caps.maxFps >= 60 ? 60 : 30;
      } else if (tag == SubModeTag.cinematic) {
        _mode = CameraMode.video;
        _pillIndex = 1;
        _showBokehBar = true;
      } else if (tag == SubModeTag.film) {
        _mode = CameraMode.photo;
        _pillIndex = 2;
        _look = FilmLook.gold;
      } else if (tag == SubModeTag.macro) {
        _mode = CameraMode.photo;
        _pillIndex = 2;
        _macroOn = true;
        _targetZoom = math.min(2.0, _maxZoom);
      } else if (tag == SubModeTag.portrait) {
        _mode = CameraMode.photo;
        _pillIndex = 3;
        _showBokehBar = true;
      } else {
        _mode = CameraMode.photo;
        _pillIndex = 2;
      }
      if (tag == SubModeTag.highRes && !_useNativeEngine && _cameras.isNotEmpty) {
        _initCamera(_cameras[_cameraIndex]);
      }
    });
  }

  List<double> get _liveColorMatrix {
    if (_mode.isVideo && _logEnabled) return FilmLook.logFlat.colorMatrix;
    if (_lutEnabled && _customLut != null) return _customLut!.matrix;
    if (_hdrEnabled) {
      return const [
        1.08, 0, 0, 0, 4,
        0, 1.08, 0, 0, 4,
        0, 0, 1.08, 0, 4,
        0, 0, 0, 1, 0,
      ];
    }
    return _look.colorMatrix;
  }

  String _formatRecTime(int s) {
    final m = (s ~/ 60).toString().padLeft(2, '0');
    final r = (s % 60).toString().padLeft(2, '0');
    return '$m:$r';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _modePageController.dispose();
    _zoomNotifier.dispose();
    _accelSub?.cancel();
    _recordTimer?.cancel();
    _focusHideTimer?.cancel();
    _detector?.close();
    _controller?.dispose();
    DeviceCapabilityService.closeNativeCamera();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.of(context).padding.top;
    final bottomPad = MediaQuery.of(context).padding.bottom;
    final showLiveBokeh = (_subMode == SubModeTag.portrait || _showBokehBar) && _fStop < 12.0;
    final liveBokehSigma = showLiveBokeh ? (_bokehStrength * 9.0).clamp(0.0, 9.0) : 0.0;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Live Viewfinder with WYSIWYG Aspect Ratio Crop & Live Bokeh Preview!
          Align(
            alignment: _aspectRatio == AspectRatioOption.full
                ? Alignment.center
                : const Alignment(0, -0.30),
            child: LayoutBuilder(
              builder: (context, constraints) {
                double vw = constraints.maxWidth;
                double vh = constraints.maxHeight;
                if (_aspectRatio.value > 0) {
                  final target = _aspectRatio.value;
                  if (vw / vh > target) {
                    vw = vh * target;
                  } else {
                    vh = vw / target;
                  }
                }
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  width: vw,
                  height: vh,
                  child: LayoutBuilder(
                    builder: (context, box) {
                      Widget preview;
                      if (_useNativeEngine) {
                        preview = const AndroidView(
                          viewType: 'framed_pro/native_camera_view',
                          creationParamsCodec: StandardMessageCodec(),
                        );
                      } else if (_isInitialized && _controller != null) {
                        preview = FittedBox(
                          fit: BoxFit.cover,
                          child: SizedBox(
                            width: _controller!.value.previewSize?.height ?? 1080,
                            height: _controller!.value.previewSize?.width ?? 1920,
                            child: CameraPreview(_controller!),
                          ),
                        );
                      } else {
                        preview = const Center(
                          child: CircularProgressIndicator(color: _accent),
                        );
                      }

                      return GestureDetector(
                        onTapUp: (d) => _handleTapToFocus(d, box),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColorFiltered(
                              colorFilter: ColorFilter.matrix(_liveColorMatrix),
                              child: preview,
                            ),
                            // Live visual bokeh blur ring when Portrait / f slider is active
                            if (liveBokehSigma > 0.3)
                              IgnorePointer(
                                child: ShaderMask(
                                  blendMode: BlendMode.dstIn,
                                  shaderCallback: (rect) => RadialGradient(
                                    center: const Alignment(0, -0.05),
                                    radius: 0.72,
                                    colors: const [
                                      Colors.transparent,
                                      Colors.transparent,
                                      Colors.black,
                                    ],
                                    stops: const [0.0, 0.44, 0.92],
                                  ).createShader(rect),
                                  child: BackdropFilter(
                                    filter: ImageFilter.blur(
                                      sigmaX: liveBokehSigma,
                                      sigmaY: liveBokehSigma,
                                    ),
                                    child: Container(color: Colors.black.withValues(alpha: 0.01)),
                                  ),
                                ),
                              ),
                            ViewfinderOverlays(
                              config: _overlays,
                              rollDegrees: _rollDegrees,
                              showFocusReticle: _showFocusReticle,
                              focusPoint: _focusPoint,
                              evValue: _evValue,
                              isAutoFrameActive: _captureHereEnabled && !_mode.isVideo,
                              subjectRect: _detectedBox,
                              phase: _animPhase,
                            ),
                            if (_shutterFlash)
                              Container(color: Colors.black.withValues(alpha: 0.7)),
                            IgnorePointer(
                              child: AnimatedOpacity(
                                duration: const Duration(milliseconds: 180),
                                opacity: _modeTransitionBlur ? 1.0 : 0.0,
                                child: BackdropFilter(
                                  filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                                  child: Container(color: Colors.black.withValues(alpha: 0.22)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),

          // 2. Live REC badge
          if (_isRecording)
            Positioned(
              top: topPad + 60,
              left: 16,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF1F1F).withValues(alpha: 0.90),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'REC  ${_formatRecTime(_recordSeconds)}  •  $_videoResolution ${_videoFps}fps  •  ${_videoStabMode.label}',
                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800),
                ),
              ),
            ),

          // 3. Top Two-Capsule Liquid Glass Bar
          if (_mode != CameraMode.more)
            Positioned(
              top: topPad + 10,
              left: 14,
              right: 14,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  if (_mode.isVideo)
                    GestureDetector(
                      onTap: () => _togglePopover('res'),
                      child: GlassSurface(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _videoResolution,
                              style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '$_videoFps FPS',
                              style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    GlassSurface(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GestureDetector(
                            onTap: () => _togglePopover('flash'),
                            child: Icon(
                              _flashMode == FlashMode.off
                                  ? Icons.flash_off_rounded
                                  : (_flashMode == FlashMode.auto
                                      ? Icons.flash_auto_rounded
                                      : (_flashMode == FlashMode.torch
                                          ? Icons.highlight_rounded
                                          : Icons.flash_on_rounded)),
                              size: 22,
                              color: _flashMode == FlashMode.off ? Colors.white : _accent,
                            ),
                          ),
                          const SizedBox(width: 16),
                          GestureDetector(
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _livePhotoEnabled = !_livePhotoEnabled);
                            },
                            child: Icon(
                              Icons.motion_photos_on_rounded,
                              size: 22,
                              color: _livePhotoEnabled ? _accent : Colors.white.withValues(alpha: 0.85),
                            ),
                          ),
                        ],
                      ),
                    ),

                  GlassSurface(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_mode.isVideo) ...[
                          GestureDetector(
                            onTap: () => _togglePopover('flash'),
                            child: Icon(
                              _flashMode == FlashMode.off ? Icons.flash_off_rounded : Icons.flash_on_rounded,
                              size: 22,
                              color: _flashMode == FlashMode.off ? Colors.white : _accent,
                            ),
                          ),
                          const SizedBox(width: 10),
                          GestureDetector(
                            onTap: () => _togglePopover('stab'),
                            child: Icon(
                              Icons.vibration_rounded,
                              size: 22,
                              color: _videoStabMode == VideoStabMode.ultra ? const Color(0xFF22C55E) : _accent,
                            ),
                          ),
                          const SizedBox(width: 10),
                          HorizontalBadgeButton(
                            label: 'LOG',
                            active: _logEnabled,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _logEnabled = !_logEnabled);
                            },
                          ),
                        ] else ...[
                          HorizontalBadgeButton(
                            label: 'LUT',
                            active: _lutEnabled,
                            onTap: () {
                              if (_customLut == null && !_lutEnabled) {
                                _importCubeLut();
                              } else {
                                setState(() => _lutEnabled = !_lutEnabled);
                              }
                            },
                          ),
                          const SizedBox(width: 8),
                          HorizontalBadgeButton(
                            label: 'HDR',
                            active: _hdrEnabled,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _hdrEnabled = !_hdrEnabled);
                            },
                          ),
                        ],
                        const SizedBox(width: 10),
                        GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() {
                              _showQuickDrawer = !_showQuickDrawer;
                              _activePopover = null;
                            });
                          },
                          child: const Icon(Icons.apps_rounded, size: 24, color: _accent),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

          // 4. Popovers for Flash / Stab / Resolution+FPS
          Positioned(
            top: topPad + 64,
            left: 14,
            right: 14,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: _buildActivePopover(),
            ),
          ),

          // 5. Countdown Overlay
          if (_countdown > 0)
            Center(
              child: Text(
                '$_countdown',
                style: const TextStyle(fontSize: 96, fontWeight: FontWeight.w900, color: _accent),
              ),
            ),

          // 6. Ultra-light integer-tick Arc Zoom Wheel
          if (_mode != CameraMode.more && _zoomDialExpanded && !_showFilters)
            Positioned(
              left: 0,
              right: 0,
              bottom: bottomPad + 148,
              child: ValueListenableBuilder<double>(
                valueListenable: _zoomNotifier,
                builder: (_, z, __) => ArcZoomDome(
                  currentZoom: z,
                  minZoom: _minZoom,
                  maxZoom: _maxZoom,
                  onZoomChanged: (nz) => _targetZoom = nz.clamp(_minZoom, _maxZoom),
                  onZoomImmediate: _setZoomImmediate,
                  onClose: () => setState(() => _zoomDialExpanded = false),
                ),
              ),
            ),

          // 7. Side Circular Icons + Compact Zoom Pill + Pro/Bokeh/Filter drawers
          if (_mode != CameraMode.more && !_zoomDialExpanded)
            Positioned(
              left: 16,
              right: 16,
              bottom: bottomPad + 196,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_showFilters)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _buildFilterStrip(),
                    ),
                  if (_showBokehBar)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: GlassSurface(
                        borderRadius: 16,
                        tintColor: Colors.black.withValues(alpha: 0.58),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        child: TickRulerSlider(
                          value: _fStop,
                          min: 1.4,
                          max: 16.0,
                          valueText: 'f/${_fStop.toStringAsFixed(1)}',
                          onChanged: (v) => setState(() => _fStop = v),
                        ),
                      ),
                    ),
                  if (_showProBar || _mode == CameraMode.pro)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _buildProControlsBar(),
                    ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      GlassCircleButton(
                        active: (_mode.isVideo || _subMode == SubModeTag.portrait) ? _showBokehBar : _macroOn,
                        onTap: () {
                          HapticFeedback.lightImpact();
                          setState(() {
                            if (_mode.isVideo || _subMode == SubModeTag.portrait) {
                              _showBokehBar = !_showBokehBar;
                            } else {
                              _macroOn = !_macroOn;
                              _targetZoom = _macroOn ? math.min(2.0, _maxZoom) : 1.0;
                            }
                          });
                        },
                        child: (_mode.isVideo || _subMode == SubModeTag.portrait)
                            ? Text(
                                'f',
                                style: TextStyle(
                                  fontFamily: 'serif',
                                  fontStyle: FontStyle.italic,
                                  fontSize: 22,
                                  color: _showBokehBar ? _accent : Colors.white,
                                ),
                              )
                            : Icon(
                                Icons.local_florist_outlined,
                                size: 22,
                                color: _macroOn ? _accent : Colors.white,
                              ),
                      ),
                      ValueListenableBuilder<double>(
                        valueListenable: _zoomNotifier,
                        builder: (_, z, __) => CompactZoomPill(
                          currentZoom: z,
                          minZoom: _minZoom,
                          maxZoom: _maxZoom,
                          onZoomChanged: (nz) => _targetZoom = nz.clamp(_minZoom, _maxZoom),
                          onExpand: () => setState(() => _zoomDialExpanded = true),
                        ),
                      ),
                      GlassCircleButton(
                        active: _showFilters || _look != FilmLook.clean,
                        onTap: () {
                          HapticFeedback.lightImpact();
                          setState(() {
                            _showFilters = !_showFilters;
                            _showProBar = false;
                            _showBokehBar = false;
                          });
                        },
                        child: Icon(
                          Icons.filter_vintage_outlined,
                          size: 22,
                          color: (_showFilters || _look != FilmLook.clean) ? _accent : Colors.white,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          // 8. Fixed-Width Swipeable Mode Capsule (`PageView`) + Shutter Row
          if (_mode != CameraMode.more)
            Positioned(
              left: 0,
              right: 0,
              bottom: bottomPad + 42,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 268,
                    height: 36,
                    child: GlassSurface(
                      blurSigma: 16,
                      tintColor: Colors.black.withValues(alpha: 0.44),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.42),
                        width: 0.9,
                      ),
                      padding: EdgeInsets.zero,
                      child: NotificationListener<ScrollNotification>(
                        onNotification: (notif) {
                          if (notif is ScrollEndNotification && _modePageController.hasClients) {
                            final settled = (_modePageController.page ?? _previewPillIndex.toDouble()).round();
                            if (settled != _pillIndex) {
                              _applyPillModeIndex(settled);
                            }
                          }
                          return false;
                        },
                        child: PageView.builder(
                          controller: _modePageController,
                          itemCount: _pillModes.length,
                          onPageChanged: (i) {
                            if (_previewPillIndex != i) {
                              setState(() => _previewPillIndex = i);
                            }
                          },
                          itemBuilder: (context, i) {
                            final active = i == _previewPillIndex;
                            return GestureDetector(
                              onTap: () => _applyPillModeIndex(i, animatePage: true),
                              child: Center(
                                child: AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 140),
                                  style: TextStyle(
                                    fontSize: active ? 13 : 11.5,
                                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                                    color: active ? _accent : Colors.white.withValues(alpha: 0.55),
                                  ),
                                  child: Text(_pillModes[i], softWrap: false),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      // Thumbnail -> opens Gallery Viewer directly (with Edit button inside!)
                      GestureDetector(
                        onTap: _openGalleryViewer,
                        child: Container(
                          width: 58,
                          height: 58,
                          decoration: BoxDecoration(
                            color: Colors.white12,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white, width: 1.6),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: _lastIsVideo && _lastVideoFile != null
                              ? Container(
                                  color: const Color(0xFF18181B),
                                  child: const Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(Icons.play_circle_fill_rounded, color: _accent, size: 26),
                                      SizedBox(height: 1),
                                      Text('MP4', style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.w800, color: Colors.white70)),
                                    ],
                                  ),
                                )
                              : (_lastThumbnail != null
                                  ? Image.file(_lastThumbnail!, fit: BoxFit.cover)
                                  : const Icon(Icons.photo_outlined, color: Colors.white70, size: 26)),
                        ),
                      ),
                      GestureDetector(
                        onTap: _onShutterPressed,
                        child: Container(
                          width: 80,
                          height: 80,
                          padding: const EdgeInsets.all(4.5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2.2),
                          ),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOutCubic,
                            decoration: BoxDecoration(
                              color: (_mode.isVideo || _subMode == SubModeTag.timelapse)
                                  ? const Color(0xFFFF1F1F)
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(_isRecording ? 10 : 999),
                            ),
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: _flipCamera,
                        child: Container(
                          width: 58,
                          height: 58,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white.withValues(alpha: 0.16),
                          ),
                          child: const Icon(Icons.autorenew_rounded, size: 30, color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          // 9. Fullscreen More Modes Grid
          if (_mode == CameraMode.more) _buildMoreGrid(),

          // 10. Quick Settings Drawer SLIDING UP FROM BOTTOM (like `image_164ee4.jpg`!)
          Positioned(
            left: 14,
            right: 14,
            bottom: bottomPad + 20,
            child: IgnorePointer(
              ignoring: !_showQuickDrawer,
              child: AnimatedSlide(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                offset: _showQuickDrawer ? Offset.zero : const Offset(0, 1.15),
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  opacity: _showQuickDrawer ? 1.0 : 0.0,
                  child: _buildBottomQuickSettingsDrawer(),
                ),
              ),
            ),
          ),

          if (_showCapabilities) _buildCapabilitiesModal(),
          if (_showPresets) _buildPresetsModal(),
        ],
      ),
    );
  }

  Widget _buildActivePopover() {
    switch (_activePopover) {
      case 'flash':
        final opts = [
          (FlashMode.off, 'OFF', Icons.flash_off_rounded),
          (FlashMode.auto, 'AUTO', Icons.flash_auto_rounded),
          (FlashMode.always, 'ON', Icons.flash_on_rounded),
          (FlashMode.torch, 'TORCH', Icons.highlight_rounded),
        ];
        return GlassSurface(
          key: const ValueKey('pop-flash'),
          borderRadius: 18,
          tintColor: Colors.black.withValues(alpha: 0.72),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: opts.map((o) {
              final sel = _flashMode == o.$1;
              return GestureDetector(
                onTap: () => _setFlash(o.$1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: sel ? _accent : Colors.white10,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(o.$3, size: 17, color: sel ? Colors.black : Colors.white),
                      const SizedBox(width: 4),
                      Text(
                        o.$2,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: sel ? Colors.black : Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        );

      case 'stab':
        return GlassSurface(
          key: const ValueKey('pop-stab'),
          borderRadius: 18,
          tintColor: Colors.black.withValues(alpha: 0.72),
          padding: const EdgeInsets.all(10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: VideoStabMode.values.map((m) {
              final sel = _videoStabMode == m;
              return GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() {
                    _videoStabMode = m;
                    _activePopover = null;
                  });
                  _pushNativeParams();
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: sel ? _accent : Colors.white10,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        m.label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: sel ? Colors.black : Colors.white,
                        ),
                      ),
                      Text(
                        m.hint,
                        style: TextStyle(
                          fontSize: 9,
                          color: sel ? Colors.black87 : Colors.white60,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(),
          ),
        );

      case 'res':
        final resolutions = ['720P', '1080P', '2K', '4K'];
        final fpsOptions = [24, 30, 60];
        return GlassSurface(
          key: const ValueKey('pop-res'),
          borderRadius: 18,
          tintColor: Colors.black.withValues(alpha: 0.76),
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: resolutions.map((res) {
                  final sel = _videoResolution == res;
                  return GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _videoResolution = res);
                      if (!_useNativeEngine && _cameras.isNotEmpty) {
                        _initCamera(_cameras[_cameraIndex]);
                      }
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: sel ? _accent : Colors.white10,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        res,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: sel ? Colors.black : Colors.white,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: fpsOptions.map((fps) {
                  final sel = _videoFps == fps;
                  return GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _videoFps = fps);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
                      decoration: BoxDecoration(
                        color: sel ? const Color(0xFF22C55E) : Colors.white10,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '$fps FPS',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: sel ? Colors.black : Colors.white,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
        );

      default:
        return const SizedBox.shrink(key: ValueKey('pop-none'));
    }
  }

  Widget _buildBottomQuickSettingsDrawer() {
    final guideLabel = _overlays.goldenRatio
        ? 'GOLDEN'
        : (_overlays.ruleOfThirds ? 'GRID 3×3' : 'PANDUAN');

    return GlassSurface(
      borderRadius: 28,
      blurSigma: 22,
      tintColor: Colors.black.withValues(alpha: 0.78),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Menu Lainnya', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800)),
              IconButton(
                icon: const Icon(Icons.close_rounded, color: Colors.white),
                onPressed: () => setState(() => _showQuickDrawer = false),
              ),
            ],
          ),
          Wrap(
            spacing: 14,
            runSpacing: 16,
            alignment: WrapAlignment.center,
            children: [
              QuickSettingCircleTile(
                icon: Icon(
                  _flashMode == FlashMode.off ? Icons.flash_off_rounded : Icons.flash_on_rounded,
                  size: 24,
                  color: _flashMode == FlashMode.off ? Colors.white : _accent,
                ),
                label: 'FLASH',
                active: _flashMode != FlashMode.off,
                onTap: () {
                  setState(() => _showQuickDrawer = false);
                  _togglePopover('flash');
                },
              ),
              if (_mode.isVideo)
                QuickSettingCircleTile(
                  icon: Icon(
                    Icons.vibration_rounded,
                    size: 24,
                    color: _videoStabMode == VideoStabMode.ultra ? const Color(0xFF22C55E) : _accent,
                  ),
                  label: 'STABILISASI',
                  active: true,
                  onTap: () {
                    setState(() => _showQuickDrawer = false);
                    _togglePopover('stab');
                  },
                ),
              QuickSettingCircleTile(
                icon: Text(
                  _aspectRatio.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: _aspectRatio == AspectRatioOption.r3x4 ? Colors.white : _accent,
                  ),
                ),
                label: 'RASIO',
                active: _aspectRatio != AspectRatioOption.r3x4,
                onTap: () {
                  final vals = AspectRatioOption.values;
                  final next = vals[(vals.indexOf(_aspectRatio) + 1) % vals.length];
                  setState(() => _aspectRatio = next);
                },
              ),
              QuickSettingCircleTile(
                icon: const Text(
                  '±',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600, color: Colors.white),
                ),
                label: 'EKSPOSUR',
                active: _showProBar,
                onTap: () => setState(() {
                  _showProBar = !_showProBar;
                  _showQuickDrawer = false;
                }),
              ),
              QuickSettingCircleTile(
                icon: Icon(
                  Icons.grid_on_rounded,
                  size: 24,
                  color: (_overlays.ruleOfThirds || _overlays.goldenRatio) ? _accent : Colors.white,
                ),
                label: guideLabel,
                active: _overlays.ruleOfThirds || _overlays.goldenRatio,
                onTap: _cycleGuides,
              ),
              QuickSettingCircleTile(
                icon: Icon(
                  Icons.center_focus_strong_rounded,
                  size: 24,
                  color: _captureHereEnabled ? _accent : Colors.white,
                ),
                label: 'CAPTURE HERE',
                active: _captureHereEnabled,
                onTap: _toggleCaptureHere,
              ),
              QuickSettingCircleTile(
                icon: Icon(
                  Icons.settings_outlined,
                  size: 24,
                  color: _useNativeEngine ? const Color(0xFF22C55E) : _accent,
                ),
                label: _useNativeEngine ? 'CAM2 ON' : 'PENGATURAN',
                active: true,
                onTap: () => _switchEngine(!_useNativeEngine),
              ),
              QuickSettingCircleTile(
                icon: const Icon(Icons.info_outline_rounded, size: 24, color: Colors.white),
                label: 'TENTANG',
                active: false,
                onTap: () => setState(() {
                  _showQuickDrawer = false;
                  _showCapabilities = true;
                }),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFilterStrip() {
    return GlassSurface(
      borderRadius: 16,
      tintColor: Colors.black.withValues(alpha: 0.58),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      child: SizedBox(
        height: 62,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            GestureDetector(
              onTap: _importCubeLut,
              child: Container(
                width: 56,
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(
                  color: Colors.white12,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: _customLut != null ? _accent : Colors.white24,
                  ),
                ),
                child: const Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.file_upload_outlined, color: _accent, size: 18),
                    Text('.cube', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
            ...FilmLook.values.where((l) => _mode.isVideo || l != FilmLook.logFlat).map((l) {
              final sel = !_lutEnabled && _look == l;
              return GestureDetector(
                onTap: () => setState(() {
                  _lutEnabled = false;
                  _logEnabled = _mode.isVideo && l == FilmLook.logFlat;
                  _look = l;
                }),
                child: Container(
                  width: 56,
                  margin: const EdgeInsets.only(right: 8),
                  child: Column(
                    children: [
                      Container(
                        height: 40,
                        decoration: BoxDecoration(
                          color: l.swatch,
                          borderRadius: BorderRadius.circular(9),
                          border: Border.all(
                            color: sel ? _accent : Colors.white24,
                            width: sel ? 2.0 : 0.8,
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l.label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: sel ? FontWeight.w800 : FontWeight.w500,
                          color: sel ? _accent : Colors.white70,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _buildProControlsBar() {
    final params = ['EV', 'ISO', 'S', 'MF', 'WB'];
    return GlassSurface(
      borderRadius: 16,
      tintColor: Colors.black.withValues(alpha: 0.66),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ...params.map((p) {
                final sel = _activeProParam == p;
                String valLabel = '';
                switch (p) {
                  case 'EV':
                    valLabel = _evValue >= 0 ? '+${_evValue.toStringAsFixed(1)}' : _evValue.toStringAsFixed(1);
                    break;
                  case 'ISO':
                    valLabel = _manualExposure ? '$_iso' : 'A';
                    break;
                  case 'S':
                    valLabel = _shutterAngle180 ? '180°' : '1/$_shutterDenom';
                    break;
                  case 'MF':
                    valLabel = _manualFocus ? _focusDistance.toStringAsFixed(1) : 'AF';
                    break;
                  case 'WB':
                    valLabel = '${_wbKelvin.round()}K';
                    break;
                }
                return Expanded(
                  child: GestureDetector(
                    onTap: () => setState(() => _activeProParam = p),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      decoration: BoxDecoration(
                        color: sel ? Colors.white.withValues(alpha: 0.16) : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: sel ? Colors.white : Colors.white12),
                      ),
                      child: Column(
                        children: [
                          Text(
                            p,
                            style: TextStyle(
                              fontSize: 9,
                              color: sel ? Colors.white : Colors.white60,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            valLabel,
                            style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
              const SizedBox(width: 4),
              GestureDetector(
                onTap: _toggleAeLock,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
                  decoration: BoxDecoration(
                    color: _aeLocked ? _accent : Colors.white12,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'AE',
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w800,
                      color: _aeLocked ? Colors.black : Colors.white,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 3),
              GestureDetector(
                onTap: _toggleAfLock,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
                  decoration: BoxDecoration(
                    color: _afLocked ? const Color(0xFF22C55E) : Colors.white12,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'AF',
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w800,
                      color: _afLocked ? Colors.black : Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _buildActiveProRuler(),
        ],
      ),
    );
  }

  Widget _buildActiveProRuler() {
    switch (_activeProParam) {
      case 'ISO':
        return TickRulerSlider(
          value: _iso.toDouble().clamp(_caps.minIso.toDouble(), _caps.maxIso.toDouble()),
          min: _caps.minIso.toDouble(),
          max: _caps.maxIso.toDouble(),
          valueText: '$_iso',
          onChanged: (v) {
            setState(() {
              _manualExposure = true;
              _iso = v.round();
            });
            _pushNativeParams();
          },
        );
      case 'S':
        return TickRulerSlider(
          value: _shutterDenom.toDouble().clamp(4, 2000),
          min: 4,
          max: 2000,
          valueText: _shutterAngle180 ? '180°' : '1/$_shutterDenom',
          onChanged: (v) {
            setState(() {
              _manualExposure = true;
              _shutterAngle180 = false;
              _shutterDenom = v.round();
            });
            _pushNativeParams();
          },
        );
      case 'MF':
        return TickRulerSlider(
          value: _focusDistance.clamp(0.0, math.max(1.0, _caps.minFocusDistance)),
          min: 0.0,
          max: math.max(1.0, _caps.minFocusDistance),
          valueText: _focusDistance.toStringAsFixed(1),
          onChanged: (v) {
            setState(() {
              _manualFocus = true;
              _focusDistance = v;
            });
            _pushNativeParams();
          },
        );
      case 'WB':
        return TickRulerSlider(
          value: _wbKelvin.clamp(2500, 8500),
          min: 2500,
          max: 8500,
          valueText: '${_wbKelvin.round()}K',
          onChanged: (v) {
            setState(() {
              _wbPreset = WbPreset.daylight;
              _wbKelvin = v;
            });
            _pushNativeParams();
          },
        );
      default:
        return TickRulerSlider(
          value: _evValue.clamp(_minEv, _maxEv),
          min: _minEv,
          max: _maxEv,
          valueText: _evValue >= 0 ? '+${_evValue.toStringAsFixed(1)}' : _evValue.toStringAsFixed(1),
          onChanged: (v) {
            setState(() => _evValue = v);
            if (_useNativeEngine) {
              _pushNativeParams();
            } else {
              _controller?.setExposureOffset(v);
            }
          },
        );
    }
  }

  Widget _buildMoreGrid() {
    final items = <(IconData, String, VoidCallback)>[
      (Icons.camera_outlined, 'PRO', () => _applyPillModeIndex(4, animatePage: true)),
      (Icons.nightlight_round, 'MALAM', () => _activateSubMode(SubModeTag.night)),
      (Icons.portrait_rounded, 'POTRET', () => _activateSubMode(SubModeTag.portrait)),
      (Icons.movie_filter_rounded, 'CINEMATIC', () => _activateSubMode(SubModeTag.cinematic)),
      (Icons.filter_rounded, 'FILM', () => _activateSubMode(SubModeTag.film)),
      (Icons.local_florist_outlined, 'MAKRO', () => _activateSubMode(SubModeTag.macro)),
      (Icons.hd_rounded, 'HIGH-RES', () => _activateSubMode(SubModeTag.highRes)),
      (Icons.panorama_horizontal_rounded, 'PANO', () => _activateSubMode(SubModeTag.pano)),
      (Icons.slow_motion_video_rounded, 'SLO-MO', () => _activateSubMode(SubModeTag.sloMo)),
      (Icons.timelapse_rounded, 'TIMELAPSE', () => _activateSubMode(SubModeTag.timelapse)),
      (Icons.shutter_speed_rounded, 'LONG EXP', () => _activateSubMode(SubModeTag.longExposure)),
      (Icons.blur_linear_rounded, 'TILT SHIFT', () => _activateSubMode(SubModeTag.tiltShift)),
      (Icons.document_scanner_outlined, 'SCAN TEKS', () => _activateSubMode(SubModeTag.docScan)),
      (Icons.edit_note_rounded, 'WHITEBOARD', () => _activateSubMode(SubModeTag.whiteboard)),
      (Icons.groups_rounded, 'GRUP', () => _activateSubMode(SubModeTag.groupPortrait)),
      (Icons.bookmark_border_rounded, 'PRESET', () => setState(() => _showPresets = true)),
      (Icons.center_focus_strong_rounded, 'LENS', _launchGoogleLens),
    ];

    final sheetHeight = MediaQuery.of(context).size.height * 0.54;
    final bottomPad = MediaQuery.of(context).padding.bottom;

    return Stack(
      children: [
        // Dimmed backdrop — tap outside sheet to cancel
        Positioned.fill(
          child: GestureDetector(
            onTap: () => _applyPillModeIndex(_lastNonMorePillIndex, animatePage: true),
            child: Container(color: Colors.black.withValues(alpha: 0.42)),
          ),
        ),
        // Half-screen rounded bottom sheet with top "Batal" button + scrollable grid
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: sheetHeight,
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF0E0E10).withValues(alpha: 0.88),
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
                  border: Border(
                    top: BorderSide(color: Colors.white.withValues(alpha: 0.18), width: 0.9),
                  ),
                ),
                padding: EdgeInsets.fromLTRB(16, 10, 16, bottomPad + 12),
                child: Column(
                  children: [
                    // Drag handle
                    Container(
                      width: 38,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.30),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    // Top header INSIDE the rounded sheet with clear "Batal" button
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Lainnya',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                        GestureDetector(
                          onTap: () => _applyPillModeIndex(_lastNonMorePillIndex, animatePage: true),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.22),
                                width: 0.8,
                              ),
                            ),
                            child: const Text(
                              'Batal',
                              style: TextStyle(
                                color: _accent,
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    // Smooth vertically scrollable 3-column grid
                    Expanded(
                      child: GridView.builder(
                        physics: const BouncingScrollPhysics(),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 12,
                          childAspectRatio: 1.08,
                        ),
                        itemCount: items.length,
                        itemBuilder: (context, i) {
                          final it = items[i];
                          return GestureDetector(
                            onTap: it.$3,
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.09),
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.14),
                                  width: 0.8,
                                ),
                              ),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(it.$1, color: Colors.white, size: 27),
                                  const SizedBox(height: 7),
                                  Text(
                                    it.$2,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCapabilitiesModal() {
    Widget row(String k, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(k, style: const TextStyle(color: Colors.white60, fontSize: 12.5)),
              Text(v, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12.5)),
            ],
          ),
        );

    return Container(
      color: Colors.black.withValues(alpha: 0.92),
      padding: EdgeInsets.fromLTRB(20, MediaQuery.of(context).padding.top + 32, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Tentang & Hardware (Camera2)', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800)),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => setState(() => _showCapabilities = false),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ListView(
              children: [
                row('Model', _caps.deviceModel),
                row('Profile', _caps.performanceProfile),
                row('Camera2 Level', _caps.hardwareLevel),
                row('Manual Sensor', _caps.supportsManualSensor ? 'YES' : 'NO'),
                row('RAW / DNG', _caps.supportsRaw ? 'YES' : 'NO'),
                row('OIS', _caps.supportsOis ? 'YES' : 'NO'),
                row('EIS', _caps.supportsEis ? 'YES' : 'NO'),
                row('Face Detect', _caps.supportsFaceDetect ? 'YES' : 'NO'),
                row('Concurrent Dual Cam', _caps.supportsConcurrent ? 'YES' : 'NO'),
                row('HLG 10-bit', _caps.supportsHlg10 ? 'YES' : 'NO'),
                row('Max JPEG', '${_caps.maxJpegMp} MP (${_caps.maxJpegSize})'),
                row('Max FPS', '${_caps.maxFps} fps'),
                row('ISO Range', '${_caps.minIso} – ${_caps.maxIso}'),
                row('Zoom Range', '${_caps.minZoom.toStringAsFixed(1)}× – ${_caps.maxZoom.toStringAsFixed(1)}×'),
                row('Manual Focus Dist', _caps.minFocusDistance.toStringAsFixed(2)),
                row('Thermal', _caps.thermalStatus),
                row('RAM Free', '${_caps.availRamMb} / ${_caps.totalRamMb} MB'),
                row('Storage Free', '${_caps.availStorageGb} GB'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPresetsModal() {
    return Container(
      color: Colors.black.withValues(alpha: 0.92),
      padding: EdgeInsets.fromLTRB(20, MediaQuery.of(context).padding.top + 32, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('PRO Presets', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => setState(() => _showPresets = false),
              ),
            ],
          ),
          ElevatedButton.icon(
            onPressed: () async {
              final p = ProPreset(
                name: 'Preset ${_presets.length + 1}',
                iso: _iso,
                shutterDenom: _shutterDenom,
                focusDistance: _focusDistance,
                kelvin: _wbKelvin,
                ev: _evValue,
                shutterAngle180: _shutterAngle180,
                lookName: _look.name,
              );
              setState(() => _presets = [..._presets, p]);
              await PresetStorageService.savePresets(_presets);
            },
            icon: const Icon(Icons.add),
            label: const Text('Simpan Setting Saat Ini'),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: ListView.builder(
              itemCount: _presets.length,
              itemBuilder: (context, i) {
                final p = _presets[i];
                return ListTile(
                  title: Text(p.name),
                  subtitle: Text('ISO ${p.iso} • 1/${p.shutterDenom} • ${p.kelvin.round()}K • ${p.lookName}'),
                  trailing: const Icon(Icons.play_arrow_rounded, color: _accent),
                  onTap: () {
                    final matchLook = FilmLook.values.firstWhere(
                      (l) => l.name == p.lookName,
                      orElse: () => FilmLook.clean,
                    );
                    setState(() {
                      _iso = p.iso.clamp(_caps.minIso, _caps.maxIso);
                      _shutterDenom = p.shutterDenom;
                      _focusDistance = p.focusDistance;
                      _wbKelvin = p.kelvin;
                      _evValue = p.ev.clamp(_minEv, _maxEv);
                      _shutterAngle180 = p.shutterAngle180;
                      _look = matchLook;
                      _showPresets = false;
                    });
                    _pushNativeParams();
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Clean in-app Gallery viewer shown when tapping the bottom-left thumbnail.
/// Edit button opens PreviewScreen (filters, borders, polaroid, grain)!
class _QuickGalleryView extends StatelessWidget {
  final File imageFile;
  final AspectRatioOption aspectRatio;
  final FilmLook look;
  final double wbKelvin;
  final double bokehStrength;

  const _QuickGalleryView({
    required this.imageFile,
    required this.aspectRatio,
    required this.look,
    required this.wbKelvin,
    required this.bokehStrength,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('Galeri', style: TextStyle(fontSize: 16)),
        actions: [
          TextButton.icon(
            onPressed: () async {
              final res = await Navigator.push<File>(
                context,
                MaterialPageRoute(
                  builder: (_) => PreviewScreen(
                    rawImage: imageFile,
                    aspectRatio: aspectRatio,
                    initialLook: look,
                    wbKelvin: wbKelvin,
                    bokehStrength: bokehStrength,
                  ),
                ),
              );
              if (res != null && context.mounted) {
                Navigator.pop(context, res);
              }
            },
            icon: const Icon(Icons.edit_rounded, color: Color(0xFFFACC15), size: 18),
            label: const Text(
              'Edit',
              style: TextStyle(color: Color(0xFFFACC15), fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      body: Center(
        child: InteractiveViewer(
          child: Image.file(imageFile, fit: BoxFit.contain),
        ),
      ),
    );
  }
}

/// Clean confirmation viewer when tapping the bottom-left thumbnail after recording a video.
class _QuickVideoInfoView extends StatelessWidget {
  final File videoFile;

  const _QuickVideoInfoView({required this.videoFile});

  @override
  Widget build(BuildContext context) {
    final name = videoFile.path.split('/').last;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('Video Tersimpan', style: TextStyle(fontSize: 16)),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.play_circle_fill_rounded, color: Color(0xFFFACC15), size: 72),
              const SizedBox(height: 16),
              const Text(
                'Video sudah tersimpan di Galeri HP kamu',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white, fontSize: 15.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Text(
                name,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
              const SizedBox(height: 18),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text(
                  'Kembali ke Kamera',
                  style: TextStyle(color: Color(0xFFFACC15), fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
