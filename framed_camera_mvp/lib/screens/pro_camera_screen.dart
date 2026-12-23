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
  bool _liquidGlassBlur = true;

  VideoStabMode _videoStabMode = VideoStabMode.ois;
  VideoBitrateOption _videoBitrate = VideoBitrateOption.b24;
  String _videoResolution = '1080P'; // 720P, 1080P, 2K, 4K
  int _videoFps = 30; // 24, 30, 60

  // Smooth THROTTLED zoom engine (eliminates flicker & lag!)
  final ValueNotifier<double> _zoomNotifier = ValueNotifier<double>(1.0);
  double _currentZoom = 1.0;
  double _targetZoom = 1.0;
  double _minZoom = 1.0;
  double _maxZoom = 10.0;
  bool _zoomDialExpanded = false;
  bool _zoomCallInFlight = false;
  int _lastZoomPushMs = 0;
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

  // Popovers & Drawers (animated!)
  String? _activePopover; // 'flash' | 'stab' | 'res' | 'ratio' | 'guides' | 'tools'
  bool _showTopMenu = false;
  bool _showFilters = false;
  bool _showProBar = false;
  bool _showCapabilities = false;
  bool _showPresets = false;
  bool _macroOn = false;
  bool _apertureBokehOn = false;

  // Recording / Capture
  bool _isRecording = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  bool _isCapturing = false;
  int _countdown = 0;
  File? _lastThumbnail;
  final List<File> _panoFrames = [];
  List<ProPreset> _presets = [];

  // Audio meter & sensors
  StreamSubscription<double>? _audioSub;
  double _audioDb = -60.0;
  StreamSubscription<AccelerometerEvent>? _accelSub;
  double _rollDegrees = 0.0;
  ObjectDetector? _detector;
  Rect? _detectedBox;

  static const List<String> _pillModes = ['JALANAN', 'VIDEO', 'FOTO', 'POTRET', 'PRO', 'LAIN'];
  int _pillIndex = 2; // FOTO

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
        final supportedStab = caps.supportedVideoStabModes;
        _videoStabMode = supportedStab.contains(VideoStabMode.ois)
            ? VideoStabMode.ois
            : supportedStab.first;
      });
    }

    _accelSub = accelerometerEventStream().listen((e) {
      final raw = math.atan2(e.x, e.y) * 180.0 / math.pi;
      final smoothed = _rollDegrees * 0.86 + raw * 0.14;
      if ((smoothed - _rollDegrees).abs() > 0.4 && mounted && (_overlays.horizonLevel || _videoStabMode == VideoStabMode.horizonLock)) {
        setState(() => _rollDegrees = smoothed);
      }
    });

    _cameras = await availableCameras();
    if (_cameras.isNotEmpty) {
      await _initCamera(_cameras[_cameraIndex]);
    }
  }

  /// Snappy, non-blocking zoom interpolator: ZERO flickering, ZERO lag!
  void _onTick(Duration elapsed) {
    _animPhase = elapsed.inMilliseconds / 1000.0;
    final diff = _targetZoom - _currentZoom;
    if (diff.abs() > 0.006) {
      // Smooth exponential ramp (~280ms from 1x -> 5x)
      _currentZoom += diff * 0.24;
      if ((_targetZoom - _currentZoom).abs() <= 0.01) {
        _currentZoom = _targetZoom;
      }
      _zoomNotifier.value = _currentZoom;

      final nowMs = elapsed.inMilliseconds;
      final shouldPush = (nowMs - _lastZoomPushMs >= 32) || _currentZoom == _targetZoom;
      if (shouldPush && !_zoomCallInFlight) {
        _lastZoomPushMs = nowMs;
        _pushZoomHardware(_currentZoom);
      }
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
        _maxZoom = maxZ.clamp(2.0, 20.0);
        _currentZoom = _currentZoom.clamp(_minZoom, _maxZoom);
        _targetZoom = _currentZoom;
        _zoomNotifier.value = _currentZoom;
        _minEv = minE;
        _maxEv = maxE;
      });
      await ctrl.setFlashMode(_flashMode);
    } catch (_) {}
  }

  void _selectPillMode(int idx) {
    HapticFeedback.selectionClick();
    setState(() {
      _pillIndex = idx;
      _zoomDialExpanded = false;
      _activePopover = null;
      switch (idx) {
        case 0:
          _mode = CameraMode.street;
          _subMode = SubModeTag.none;
          _showProBar = false;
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
          break;
        case 3:
          _mode = CameraMode.photo;
          _subMode = SubModeTag.portrait;
          _apertureBokehOn = true;
          _showProBar = false;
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
      _showTopMenu = false;
    });
  }

  void _toggleAudioMeter(bool enable) {
    _audioSub?.cancel();
    _audioSub = null;
    if (enable) {
      _audioSub = DeviceCapabilityService.audioDbStream().listen((db) {
        if (mounted) setState(() => _audioDb = db);
      });
    }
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
      'ois': _videoStabMode == VideoStabMode.ois || _videoStabMode == VideoStabMode.horizonLock,
      'eis': _videoStabMode == VideoStabMode.eisStandard || _videoStabMode == VideoStabMode.eisUltra,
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
    if (_activePopover != null || _showTopMenu) {
      setState(() {
        _activePopover = null;
        _showTopMenu = false;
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
    await _capturePhoto();
  }

  Future<void> _capturePhoto() async {
    setState(() => _isCapturing = true);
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
                SnackBar(content: Text('Panorama: ${_panoFrames.length}/3 frame diambil — geser & jepret lagi')),
              );
            }
            setState(() => _isCapturing = false);
            return;
          }
          raw = await ImageProcessor.stitchPanorama(List.from(_panoFrames));
          _panoFrames.clear();
        } else {
          final xf = await c.takePicture();
          raw = File(xf.path);
        }
      }

      if (!mounted) return;
      final saved = await Navigator.push<File>(
        context,
        MaterialPageRoute(
          builder: (_) => PreviewScreen(
            rawImage: raw,
            aspectRatio: _aspectRatio,
            initialLook: _logEnabled ? FilmLook.logFlat : _look,
            initialGrain: _subMode == SubModeTag.film ? 0.28 : 0.12,
            wbKelvin: _wbKelvin,
            docEnhance: _subMode == SubModeTag.docScan || _subMode == SubModeTag.whiteboard,
            tiltShift: _subMode == SubModeTag.tiltShift,
            portraitBokeh: _subMode == SubModeTag.portrait || _apertureBokehOn,
            customLutMatrix: _lutEnabled ? _customLut?.matrix : null,
          ),
        ),
      );
      if (saved != null && mounted) {
        setState(() => _lastThumbnail = saved);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Capture error: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isCapturing = false);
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
    if (_overlays.audioMeter) _toggleAudioMeter(true);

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
    try {
      String? path;
      if (_useNativeEngine) {
        path = await DeviceCapabilityService.stopNativeVideo();
      } else {
        final xf = await _controller?.stopVideoRecording();
        path = xf?.path;
      }
      if (path != null) {
        await Gal.putVideo(path);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Video disimpan ke Galeri')),
          );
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

  Future<void> _saveCurrentPreset() async {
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
  }

  void _applyPreset(ProPreset p) {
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
        _apertureBokehOn = true;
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
    if (_logEnabled) return FilmLook.logFlat.colorMatrix;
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
    _zoomNotifier.dispose();
    _accelSub?.cancel();
    _audioSub?.cancel();
    _recordTimer?.cancel();
    _focusHideTimer?.cancel();
    _detector?.close();
    _controller?.dispose();
    DeviceCapabilityService.closeNativeCamera();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isHorizonLock = _mode.isVideo && _videoStabMode == VideoStabMode.horizonLock;
    final topPad = MediaQuery.of(context).padding.top;
    final bottomPad = MediaQuery.of(context).padding.bottom;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Live Viewfinder with WYSIWYG Aspect Ratio Crop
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
                  duration: const Duration(milliseconds: 240),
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

                      if (isHorizonLock) {
                        preview = Transform.scale(
                          scale: 1.16,
                          child: Transform.rotate(
                            angle: -_rollDegrees * math.pi / 180.0,
                            child: preview,
                          ),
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
                            ViewfinderOverlays(
                              config: _overlays,
                              rollDegrees: _rollDegrees,
                              showFocusReticle: _showFocusReticle,
                              focusPoint: _focusPoint,
                              evValue: _evValue,
                              isAutoFrameActive: false,
                              subjectRect: _detectedBox,
                              phase: _animPhase,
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

          // 2. Live HUD (REC badge, Histogram, Audio dB)
          if (_overlays.histogram || _overlays.audioMeter || _isRecording)
            Positioned(
              top: topPad + 60,
              left: 16,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_isRecording)
                    Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF1F1F).withValues(alpha: 0.90),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        'REC  ${_formatRecTime(_recordSeconds)}  •  $_videoResolution ${_videoFps}fps',
                        style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800),
                      ),
                    ),
                  if (_overlays.histogram)
                    LiveHistogramWidget(
                      brightnessBias: _evValue,
                      phase: _animPhase,
                    ),
                  if (_overlays.audioMeter)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: AudioMeterBar(db: _audioDb),
                    ),
                ],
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
                  // LEFT CAPSULE
                  if (_mode.isVideo)
                    GestureDetector(
                      onTap: () => _togglePopover('res'),
                      child: GlassSurface(
                        enableBlur: _liquidGlassBlur,
                        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _videoResolution,
                              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(width: 2),
                            const Text('RES', style: TextStyle(color: Colors.white60, fontSize: 8.5, fontWeight: FontWeight.w700)),
                            const SizedBox(width: 8),
                            Text(
                              '$_videoFps',
                              style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900),
                            ),
                            const SizedBox(width: 2),
                            const Text('FPS', style: TextStyle(color: Colors.white60, fontSize: 8.5, fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    )
                  else
                    GlassSurface(
                      enableBlur: _liquidGlassBlur,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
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
                              size: 20,
                              color: _flashMode == FlashMode.off ? Colors.white : _accent,
                            ),
                          ),
                          const SizedBox(width: 14),
                          GestureDetector(
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _livePhotoEnabled = !_livePhotoEnabled);
                            },
                            child: Icon(
                              Icons.motion_photos_on_rounded,
                              size: 20,
                              color: _livePhotoEnabled ? _accent : Colors.white.withValues(alpha: 0.85),
                            ),
                          ),
                        ],
                      ),
                    ),

                  // RIGHT CAPSULE
                  GlassSurface(
                    enableBlur: _liquidGlassBlur,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_mode.isVideo) ...[
                          GestureDetector(
                            onTap: () => _togglePopover('flash'),
                            child: Icon(
                              _flashMode == FlashMode.off
                                  ? Icons.flash_off_rounded
                                  : Icons.flash_on_rounded,
                              size: 20,
                              color: _flashMode == FlashMode.off ? Colors.white : _accent,
                            ),
                          ),
                          const SizedBox(width: 10),
                          GestureDetector(
                            onTap: () => _togglePopover('stab'),
                            child: Icon(
                              Icons.vibration_rounded,
                              size: 20,
                              color: _videoStabMode == VideoStabMode.off ? Colors.white60 : _accent,
                            ),
                          ),
                          const SizedBox(width: 10),
                          VerticalBadgeButton(
                            label: 'LOG',
                            active: _logEnabled,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              setState(() => _logEnabled = !_logEnabled);
                            },
                          ),
                        ] else ...[
                          VerticalBadgeButton(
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
                          VerticalBadgeButton(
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
                              _showTopMenu = !_showTopMenu;
                              _activePopover = null;
                            });
                          },
                          child: const Icon(Icons.apps_rounded, size: 22, color: _accent),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

          // 4. Smooth Animated Popover Boxes for Flash / Stab / Resolution+FPS
          Positioned(
            top: topPad + 60,
            left: 14,
            right: 14,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              transitionBuilder: (child, anim) => FadeTransition(
                opacity: anim,
                child: SlideTransition(
                  position: Tween<Offset>(begin: const Offset(0, -0.15), end: Offset.zero).animate(
                    CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
                  ),
                  child: child,
                ),
              ),
              child: _buildActivePopover(),
            ),
          ),

          // 5. Countdown Overlay
          if (_countdown > 0)
            Center(
              child: Text(
                '$_countdown',
                style: const TextStyle(
                  fontSize: 96,
                  fontWeight: FontWeight.w900,
                  color: _accent,
                ),
              ),
            ),

          // 6. TRUE Circular Arc Zoom Dome (behind Mode Pill & Shutter)
          if (_mode != CameraMode.more)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                ignoring: !_zoomDialExpanded || _showFilters,
                child: AnimatedSlide(
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutCubic,
                  offset: (_zoomDialExpanded && !_showFilters) ? Offset.zero : const Offset(0, 1),
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 200),
                    opacity: (_zoomDialExpanded && !_showFilters) ? 1.0 : 0.0,
                    child: ValueListenableBuilder<double>(
                      valueListenable: _zoomNotifier,
                      builder: (_, z, __) => ArcZoomDome(
                        currentZoom: z,
                        minZoom: _minZoom,
                        maxZoom: _maxZoom,
                        onZoomChanged: (nz) => _targetZoom = nz.clamp(_minZoom, _maxZoom),
                        onClose: () => setState(() => _zoomDialExpanded = false),
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // 7. Side Circular Icons + Compact Zoom Pill (RAISED for comfy reach!)
          if (_mode != CameraMode.more && !_zoomDialExpanded)
            Positioned(
              left: 16,
              right: 16,
              bottom: bottomPad + 196,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: _showFilters
                        ? Padding(
                            key: const ValueKey('filters'),
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _buildFilterStrip(),
                          )
                        : const SizedBox.shrink(key: ValueKey('no-filters')),
                  ),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: (_showProBar || _mode == CameraMode.pro)
                        ? Padding(
                            key: const ValueKey('probar'),
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _buildProControlsBar(),
                          )
                        : const SizedBox.shrink(key: ValueKey('no-probar')),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      GlassCircleButton(
                        active: _mode.isVideo ? _apertureBokehOn : _macroOn,
                        onTap: () {
                          HapticFeedback.lightImpact();
                          setState(() {
                            if (_mode.isVideo) {
                              _apertureBokehOn = !_apertureBokehOn;
                            } else {
                              _macroOn = !_macroOn;
                              _targetZoom = _macroOn ? math.min(2.0, _maxZoom) : 1.0;
                            }
                          });
                        },
                        child: _mode.isVideo
                            ? Text(
                                'f',
                                style: TextStyle(
                                  fontFamily: 'serif',
                                  fontStyle: FontStyle.italic,
                                  fontSize: 20,
                                  color: _apertureBokehOn ? _accent : Colors.white,
                                ),
                              )
                            : Icon(
                                Icons.local_florist_outlined,
                                size: 20,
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
                          });
                        },
                        child: Icon(
                          Icons.filter_vintage_outlined,
                          size: 20,
                          color: (_showFilters || _look != FilmLook.clean) ? _accent : Colors.white,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          // 8. Bottom Mode Capsule Pill + Shutter Row (RAISED higher!)
          if (_mode != CameraMode.more)
            Positioned(
              left: 0,
              right: 0,
              bottom: bottomPad + 42,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GlassSurface(
                    enableBlur: _liquidGlassBlur,
                    glossy: false,
                    tintColor: Colors.black.withValues(alpha: 0.36),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.56),
                      width: 0.9,
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate(_pillModes.length, (i) {
                          final active = i == _pillIndex;
                          return GestureDetector(
                            onTap: () => _selectPillMode(i),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: Text(
                                _pillModes[i],
                                softWrap: false,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  letterSpacing: 0.5,
                                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                                  color: active
                                      ? _accent
                                      : Colors.white.withValues(alpha: 0.80),
                                ),
                              ),
                            ),
                          );
                        }),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: Colors.white12,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white, width: 1.6),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: _lastThumbnail != null
                            ? Image.file(_lastThumbnail!, fit: BoxFit.cover)
                            : const Icon(Icons.photo_outlined, color: Colors.white70),
                      ),
                      GestureDetector(
                        onTap: _onShutterPressed,
                        child: Container(
                          width: 78,
                          height: 78,
                          padding: const EdgeInsets.all(4.5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2.0),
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
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white.withValues(alpha: 0.16),
                          ),
                          child: const Icon(
                            Icons.autorenew_rounded,
                            size: 28,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

          // 9. Fullscreen More Modes Grid
          if (_mode == CameraMode.more) _buildMoreGrid(),

          // 10. Top Sliding Quick Settings Drawer (slides from top like `image_17995a.jpg`,
          //     3x3 circular icons matching `image_179956.jpg`!)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(
              ignoring: !_showTopMenu,
              child: AnimatedSlide(
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutCubic,
                offset: _showTopMenu ? Offset.zero : const Offset(0, -1),
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 200),
                  opacity: _showTopMenu ? 1.0 : 0.0,
                  child: _buildTopQuickSettingsDrawer(),
                ),
              ),
            ),
          ),

          // 11. Modals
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
          enableBlur: _liquidGlassBlur,
          tintColor: Colors.black.withValues(alpha: 0.72),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: opts.map((o) {
              final sel = _flashMode == o.$1;
              return GestureDetector(
                onTap: () => _setFlash(o.$1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: sel ? _accent : Colors.white10,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(o.$3, size: 16, color: sel ? Colors.black : Colors.white),
                      const SizedBox(width: 4),
                      Text(
                        o.$2,
                        style: TextStyle(
                          fontSize: 11,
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
          enableBlur: _liquidGlassBlur,
          tintColor: Colors.black.withValues(alpha: 0.72),
          padding: const EdgeInsets.all(10),
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: _caps.supportedVideoStabModes.map((m) {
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
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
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
                          fontSize: 11.5,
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
          enableBlur: _liquidGlassBlur,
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
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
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
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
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

  Widget _buildTopQuickSettingsDrawer() {
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
        child: Container(
          padding: EdgeInsets.fromLTRB(18, MediaQuery.of(context).padding.top + 8, 18, 22),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.86),
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
            border: Border(
              bottom: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Pengaturan Cepat',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    onPressed: () => setState(() => _showTopMenu = false),
                  ),
                ],
              ),
              // Quick Ratio & Timer strip (compact top like `image_17995a.jpg`)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: AspectRatioOption.values.map((r) {
                    final sel = _aspectRatio == r;
                    return GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _aspectRatio = r);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: sel ? _accent.withValues(alpha: 0.18) : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          r.label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: sel ? _accent : Colors.white,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 16),
              // 3x3 Circular Icon Grid matching `image_179956.jpg`!
              Wrap(
                spacing: 24,
                runSpacing: 16,
                alignment: WrapAlignment.center,
                children: [
                  QuickSettingCircleTile(
                    icon: Icon(
                      _flashMode == FlashMode.off ? Icons.flash_off_rounded : Icons.flash_on_rounded,
                      color: _flashMode == FlashMode.off ? Colors.white : _accent,
                    ),
                    label: 'FLASH',
                    active: _flashMode != FlashMode.off,
                    onTap: () {
                      setState(() => _showTopMenu = false);
                      _togglePopover('flash');
                    },
                  ),
                  QuickSettingCircleTile(
                    icon: Icon(
                      Icons.vibration_rounded,
                      color: _videoStabMode == VideoStabMode.off ? Colors.white : _accent,
                    ),
                    label: 'STABILISASI',
                    active: _videoStabMode != VideoStabMode.off,
                    onTap: () {
                      setState(() => _showTopMenu = false);
                      _togglePopover('stab');
                    },
                  ),
                  QuickSettingCircleTile(
                    icon: Text(
                      _aspectRatio.label,
                      style: TextStyle(
                        fontSize: 11,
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
                    icon: Text(
                      _videoResolution,
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.white),
                    ),
                    label: 'KUALITAS',
                    active: _videoResolution != '1080P' || _videoFps != 30,
                    onTap: () {
                      setState(() => _showTopMenu = false);
                      _togglePopover('res');
                    },
                  ),
                  QuickSettingCircleTile(
                    icon: const Text(
                      '±',
                      style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: Colors.white),
                    ),
                    label: 'EKSPOSUR',
                    active: _showProBar,
                    onTap: () => setState(() {
                      _showProBar = !_showProBar;
                      _showTopMenu = false;
                    }),
                  ),
                  QuickSettingCircleTile(
                    icon: Icon(
                      Icons.grid_on_rounded,
                      color: _overlays.ruleOfThirds ? _accent : Colors.white,
                    ),
                    label: 'PANDUAN',
                    active: _overlays.ruleOfThirds,
                    onTap: () => setState(() {
                      _overlays = _overlays.copyWith(
                        ruleOfThirds: !_overlays.ruleOfThirds,
                        horizonLevel: !_overlays.horizonLevel,
                      );
                    }),
                  ),
                  QuickSettingCircleTile(
                    icon: Icon(
                      Icons.show_chart_rounded,
                      color: (_overlays.histogram || _overlays.audioMeter) ? _accent : Colors.white,
                    ),
                    label: 'ALAT',
                    active: _overlays.histogram || _overlays.audioMeter,
                    onTap: () {
                      final next = !(_overlays.histogram || _overlays.audioMeter);
                      setState(() {
                        _overlays = _overlays.copyWith(
                          histogram: next,
                          audioMeter: next,
                          focusPeaking: next,
                        );
                      });
                      _toggleAudioMeter(next);
                    },
                  ),
                  QuickSettingCircleTile(
                    icon: Icon(
                      Icons.blur_on_rounded,
                      color: _liquidGlassBlur ? _accent : Colors.white,
                    ),
                    label: 'LIQUID GLASS',
                    active: _liquidGlassBlur,
                    onTap: () => setState(() => _liquidGlassBlur = !_liquidGlassBlur),
                  ),
                  QuickSettingCircleTile(
                    icon: Icon(
                      Icons.settings_outlined,
                      color: _useNativeEngine ? const Color(0xFF22C55E) : _accent,
                    ),
                    label: _useNativeEngine ? 'CAM2 ON' : 'PENGATURAN',
                    active: true,
                    onTap: () => _switchEngine(!_useNativeEngine),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  QuickSettingCircleTile(
                    icon: const Icon(Icons.info_outline_rounded, color: Colors.white),
                    label: 'TENTANG',
                    active: false,
                    onTap: () => setState(() {
                      _showTopMenu = false;
                      _showCapabilities = true;
                    }),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterStrip() {
    return GlassSurface(
      enableBlur: _liquidGlassBlur,
      borderRadius: 16,
      tintColor: Colors.black.withValues(alpha: 0.56),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      child: SizedBox(
        height: 62,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            GestureDetector(
              onTap: _importCubeLut,
              child: Container(
                width: 54,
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
            ...FilmLook.values.map((l) {
              final sel = !_lutEnabled && _look == l;
              return GestureDetector(
                onTap: () => setState(() {
                  _lutEnabled = false;
                  _logEnabled = l == FilmLook.logFlat;
                  _look = l;
                }),
                child: Container(
                  width: 54,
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
      enableBlur: _liquidGlassBlur,
      borderRadius: 16,
      tintColor: Colors.black.withValues(alpha: 0.66),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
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
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      decoration: BoxDecoration(
                        color: sel ? _accent.withValues(alpha: 0.22) : Colors.white10,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: sel ? _accent : Colors.transparent),
                      ),
                      child: Column(
                        children: [
                          Text(
                            p,
                            style: TextStyle(
                              fontSize: 9,
                              color: sel ? _accent : Colors.white60,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            valLabel,
                            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800),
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
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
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
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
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
          _buildActiveProSlider(),
        ],
      ),
    );
  }

  Widget _buildActiveProSlider() {
    switch (_activeProParam) {
      case 'ISO':
        return Row(
          children: [
            TextButton(
              onPressed: () {
                setState(() => _manualExposure = !_manualExposure);
                _pushNativeParams();
              },
              child: Text(_manualExposure ? 'MAN' : 'AUTO', style: const TextStyle(color: _accent, fontSize: 10.5)),
            ),
            Expanded(
              child: Slider(
                value: _iso.toDouble().clamp(_caps.minIso.toDouble(), _caps.maxIso.toDouble()),
                min: _caps.minIso.toDouble(),
                max: _caps.maxIso.toDouble(),
                activeColor: _accent,
                onChanged: (v) {
                  setState(() {
                    _manualExposure = true;
                    _iso = v.round();
                  });
                  _pushNativeParams();
                },
              ),
            ),
          ],
        );
      case 'S':
        return Row(
          children: [
            TextButton(
              onPressed: () {
                setState(() => _shutterAngle180 = !_shutterAngle180);
                _pushNativeParams();
              },
              child: Text(_shutterAngle180 ? '180°' : 'TV', style: const TextStyle(color: _accent, fontSize: 10.5)),
            ),
            Expanded(
              child: Slider(
                value: _shutterDenom.toDouble().clamp(4, 2000),
                min: 4,
                max: 2000,
                activeColor: _accent,
                onChanged: (v) {
                  setState(() {
                    _manualExposure = true;
                    _shutterAngle180 = false;
                    _shutterDenom = v.round();
                  });
                  _pushNativeParams();
                },
              ),
            ),
          ],
        );
      case 'MF':
        return Row(
          children: [
            TextButton(
              onPressed: () {
                setState(() => _manualFocus = !_manualFocus);
                _pushNativeParams();
              },
              child: Text(_manualFocus ? 'MF' : 'AF', style: const TextStyle(color: Color(0xFF22C55E), fontSize: 10.5)),
            ),
            Expanded(
              child: Slider(
                value: _focusDistance.clamp(0.0, math.max(1.0, _caps.minFocusDistance)),
                min: 0.0,
                max: math.max(1.0, _caps.minFocusDistance),
                activeColor: const Color(0xFF22C55E),
                onChanged: (v) {
                  setState(() {
                    _manualFocus = true;
                    _focusDistance = v;
                  });
                  _pushNativeParams();
                },
              ),
            ),
          ],
        );
      case 'WB':
        return Row(
          children: [
            Expanded(
              child: Slider(
                value: _wbKelvin.clamp(2500, 8500),
                min: 2500,
                max: 8500,
                activeColor: _accent,
                onChanged: (v) {
                  setState(() {
                    _wbPreset = WbPreset.daylight;
                    _wbKelvin = v;
                  });
                  _pushNativeParams();
                },
              ),
            ),
            TextButton(
              onPressed: () {
                setState(() {
                  _wbPreset = WbPreset.auto;
                  _wbKelvin = 5500;
                });
                _pushNativeParams();
              },
              child: const Text('AWB', style: TextStyle(color: _accent, fontSize: 10.5)),
            ),
          ],
        );
      default:
        return Slider(
          value: _evValue.clamp(_minEv, _maxEv),
          min: _minEv,
          max: _maxEv,
          activeColor: _accent,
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
      (Icons.camera_outlined, 'PRO', () => _selectPillMode(4)),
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
      (Icons.view_stream_rounded, 'DUAL VIEW', () {
        if (!_caps.supportsConcurrent) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Hardware HP ini tidak membuka concurrent Dual Camera')),
          );
        } else {
          _activateSubMode(SubModeTag.dualView);
        }
      }),
      (Icons.bookmark_border_rounded, 'PRESET', () => setState(() => _showPresets = true)),
      (Icons.center_focus_strong_rounded, 'LENS', _launchGoogleLens),
    ];

    return Container(
      color: Colors.black.withValues(alpha: 0.94),
      padding: EdgeInsets.fromLTRB(16, MediaQuery.of(context).padding.top + 48, 16, 20),
      child: Column(
        children: [
          Expanded(
            child: GridView.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: 1.05,
              ),
              itemCount: items.length,
              itemBuilder: (context, i) {
                final it = items[i];
                return GestureDetector(
                  onTap: it.$3,
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(it.$1, color: Colors.white, size: 28),
                        const SizedBox(height: 8),
                        Text(
                          it.$2,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          TextButton(
            onPressed: () => _selectPillMode(2),
            child: const Text('KEMBALI KE FOTO', style: TextStyle(color: _accent)),
          ),
        ],
      ),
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
      color: Colors.black.withValues(alpha: 0.90),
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
      color: Colors.black.withValues(alpha: 0.90),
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
            onPressed: _saveCurrentPreset,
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
                  onTap: () => _applyPreset(p),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
