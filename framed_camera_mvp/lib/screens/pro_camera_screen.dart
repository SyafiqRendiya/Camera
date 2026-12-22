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
  List<CameraDescription> _cameras = [];
  int _cameraIndex = 0;
  CameraController? _controller;
  bool _isInitialized = false;
  bool _isSwitching = false;
  bool _useNativeEngine = false;

  DeviceCapabilities _caps = const DeviceCapabilities();
  OverlayConfig _overlays = const OverlayConfig();

  CameraMode _mode = CameraMode.photo;
  SubModeTag _subMode = SubModeTag.none;
  AspectRatioOption _aspectRatio = AspectRatioOption.r3x4;
  TimerOption _timer = TimerOption.off;
  FlashMode _flashMode = FlashMode.off;
  FilmLook _look = FilmLook.clean;
  CustomCubeLut? _customLut;
  VideoStabMode _videoStabMode = VideoStabMode.ois;
  VideoBitrateOption _videoBitrate = VideoBitrateOption.b24;
  int _videoFps = 30;
  ZoomSpeed _zoomSpeed = ZoomSpeed.cinematic;

  // Smooth spring zoom engine
  double _currentZoom = 1.0;
  double _targetZoom = 1.0;
  double _zoomVelocity = 0.0;
  double _minZoom = 1.0;
  double _maxZoom = 8.0;
  bool _zoomDialExpanded = false;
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

  // UI drawers
  bool _showTopMenu = false;
  bool _showFilters = false;
  bool _showProBar = false;
  bool _showStabPicker = false;
  bool _showCapabilities = false;
  bool _showPresets = false;

  // Recording / Capture / Multi-frame / Pano
  bool _isRecording = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  Timer? _timelapseTimer;
  bool _isCapturing = false;
  int _countdown = 0;
  File? _lastThumbnail;
  final List<File> _panoFrames = [];
  List<ProPreset> _presets = [];

  // Audio meter
  StreamSubscription<double>? _audioSub;
  double _audioDb = -60.0;

  // Sensors / Horizon Lock
  StreamSubscription<AccelerometerEvent>? _accelSub;
  double _rollDegrees = 0.0;

  // Auto-Frame
  bool _autoFrameEnabled = false;
  ObjectDetector? _detector;
  Rect? _detectedBox;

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
      if ((smoothed - _rollDegrees).abs() > 0.2 && mounted) {
        setState(() => _rollDegrees = smoothed);
      }
    });

    _cameras = await availableCameras();
    if (_cameras.isNotEmpty) {
      await _initCamera(_cameras[_cameraIndex]);
    }
  }

  void _onTick(Duration elapsed) {
    _animPhase = elapsed.inMilliseconds / 1000.0;
    final diff = _targetZoom - _currentZoom;
    if (diff.abs() > 0.002) {
      final prev = _currentZoom;
      _currentZoom += diff * _zoomSpeed.springFactor;
      _zoomVelocity = (_currentZoom - prev).abs();
      if (_useNativeEngine) {
        DeviceCapabilityService.applyNativeParams({'zoom': _currentZoom});
      } else if (_controller != null && _controller!.value.isInitialized) {
        _controller!.setZoomLevel(_currentZoom);
      }
      if (mounted) setState(() {});
    } else if (_zoomVelocity > 0.001) {
      _zoomVelocity *= 0.65;
      if (mounted) setState(() {});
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

    final ctrl = CameraController(
      desc,
      _subMode == SubModeTag.highRes ? ResolutionPreset.max : ResolutionPreset.veryHigh,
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
        _minEv = minE;
        _maxEv = maxE;
      });
      await ctrl.setFlashMode(_flashMode);
    } catch (_) {
      // safe ignore
    }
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

  Future<void> _cycleFlash() async {
    const order = [FlashMode.off, FlashMode.auto, FlashMode.always, FlashMode.torch];
    final next = order[(order.indexOf(_flashMode) + 1) % order.length];
    setState(() => _flashMode = next);
    if (!_useNativeEngine) {
      await _controller?.setFlashMode(next);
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
      setState(() => _customLut = lut);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('LUT dimuat: ${lut.title} (${lut.lutSize}³)')),
      );
    }
  }

  Future<void> _handleTapToFocus(TapUpDetails d, BoxConstraints box) async {
    final local = d.localPosition;
    setState(() {
      _showFocusReticle = true;
      _focusPoint = local;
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

  void _toggleAutoFrame() {
    setState(() => _autoFrameEnabled = !_autoFrameEnabled);
    if (_autoFrameEnabled) {
      _detector ??= ObjectDetector(
        options: ObjectDetectorOptions(
          mode: DetectionMode.single,
          classifyObjects: true,
          multipleObjects: false,
        ),
      );
      _detectedBox = const Rect.fromLTWH(92, 160, 176, 220);
      _targetZoom = (1.18).clamp(_minZoom, _maxZoom);
    } else {
      _detectedBox = null;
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
            initialLook: _look,
            initialGrain: _subMode == SubModeTag.film ? 0.28 : 0.12,
            wbKelvin: _wbKelvin,
            docEnhance: _subMode == SubModeTag.docScan || _subMode == SubModeTag.whiteboard,
            tiltShift: _subMode == SubModeTag.tiltShift,
            portraitBokeh: _subMode == SubModeTag.portrait || _subMode == SubModeTag.cinematic,
            customLutMatrix: _customLut?.matrix,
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
        _videoFps = _caps.maxFps >= 60 ? 60 : 30;
      } else if (tag == SubModeTag.cinematic) {
        _mode = CameraMode.video;
      } else if (tag == SubModeTag.film) {
        _mode = CameraMode.photo;
        _look = FilmLook.gold;
      } else if (tag == SubModeTag.macro) {
        _mode = CameraMode.photo;
        _targetZoom = math.min(2.0, _maxZoom);
      } else {
        _mode = CameraMode.photo;
      }
      if (tag == SubModeTag.highRes && !_useNativeEngine && _cameras.isNotEmpty) {
        _initCamera(_cameras[_cameraIndex]);
      }
    });
  }

  List<double> get _liveColorMatrix {
    if (_customLut != null) return _customLut!.matrix;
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
    _accelSub?.cancel();
    _audioSub?.cancel();
    _recordTimer?.cancel();
    _timelapseTimer?.cancel();
    _focusHideTimer?.cancel();
    _detector?.close();
    _controller?.dispose();
    DeviceCapabilityService.closeNativeCamera();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final motionBlurSigma = (_zoomVelocity * 18.0).clamp(0.0, 1.8);
    final isHorizonLock = _mode.isVideo && _videoStabMode == VideoStabMode.horizonLock;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Live Viewfinder with WYSIWYG Aspect Ratio Crop & GPU Color Matrix
          Center(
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
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(_aspectRatio == AspectRatioOption.full ? 0 : 12),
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
                            child: CircularProgressIndicator(color: Color(0xFFFACC15)),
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

                        if (motionBlurSigma > 0.05) {
                          preview = ImageFiltered(
                            imageFilter: ImageFilter.blur(
                              sigmaX: motionBlurSigma,
                              sigmaY: motionBlurSigma,
                            ),
                            child: preview,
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
                                isAutoFrameActive: _autoFrameEnabled && !_mode.isVideo,
                                subjectRect: _detectedBox,
                                phase: _animPhase,
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          ),

          // 2. Live Histogram & Audio Meter HUD
          if (_overlays.histogram || _overlays.audioMeter || _isRecording)
            Positioned(
              top: MediaQuery.of(context).padding.top + 64,
              left: 14,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_isRecording)
                    Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEF4444).withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        'REC  ${_formatRecTime(_recordSeconds)}  •  ${_videoFps}fps',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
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

          // 3. Top Control Bar
          Positioned(
            top: MediaQuery.of(context).padding.top + 8,
            left: 14,
            right: 14,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                GlassSurface(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: GestureDetector(
                    onTap: _cycleFlash,
                    child: Icon(
                      _flashMode == FlashMode.off
                          ? Icons.flash_off_rounded
                          : (_flashMode == FlashMode.auto
                              ? Icons.flash_auto_rounded
                              : (_flashMode == FlashMode.torch
                                  ? Icons.highlight_rounded
                                  : Icons.flash_on_rounded)),
                      size: 20,
                      color: _flashMode == FlashMode.off ? Colors.white : const Color(0xFFFACC15),
                    ),
                  ),
                ),

                // Center pill: Video Stab selector OR Photo Lens/Engine pill
                if (_mode.isVideo)
                  GestureDetector(
                    onTap: () => setState(() => _showStabPicker = !_showStabPicker),
                    child: GlassSurface(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      tintColor: _videoStabMode == VideoStabMode.off
                          ? Colors.black.withValues(alpha: 0.36)
                          : const Color(0xFFFACC15).withValues(alpha: 0.22),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.videocam_rounded,
                            size: 16,
                            color: _videoStabMode == VideoStabMode.off
                                ? Colors.white70
                                : const Color(0xFFFACC15),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            _videoStabMode.label,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: _videoStabMode == VideoStabMode.off
                                  ? Colors.white70
                                  : const Color(0xFFFACC15),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        onTap: _launchGoogleLens,
                        child: const GlassSurface(
                          padding: EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                          child: Icon(Icons.center_focus_strong_rounded, size: 20, color: Colors.white),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () => _switchEngine(!_useNativeEngine),
                        child: GlassSurface(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          tintColor: _useNativeEngine
                              ? const Color(0xFF22C55E).withValues(alpha: 0.26)
                              : Colors.black.withValues(alpha: 0.34),
                          child: Text(
                            _useNativeEngine ? 'CAM2' : 'CAMX',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              color: _useNativeEngine ? const Color(0xFF22C55E) : Colors.white70,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),

                GlassSurface(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: GestureDetector(
                    onTap: () => setState(() => _showTopMenu = !_showTopMenu),
                    child: const Icon(Icons.menu_rounded, size: 20, color: Colors.white),
                  ),
                ),
              ],
            ),
          ),

          // Stabilization quick picker (Video)
          if (_showStabPicker && _mode.isVideo)
            Positioned(
              top: MediaQuery.of(context).padding.top + 54,
              left: 24,
              right: 24,
              child: GlassSurface(
                borderRadius: 16,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                tintColor: Colors.black.withValues(alpha: 0.65),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 6,
                  runSpacing: 6,
                  children: _caps.supportedVideoStabModes.map((m) {
                    final sel = _videoStabMode == m;
                    return GestureDetector(
                      onTap: () {
                        setState(() {
                          _videoStabMode = m;
                          _showStabPicker = false;
                        });
                        _pushNativeParams();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: sel ? const Color(0xFFFACC15) : Colors.white12,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          m.label,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: sel ? Colors.black : Colors.white,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),

          // 4. Countdown overlay
          if (_countdown > 0)
            Center(
              child: Text(
                '$_countdown',
                style: const TextStyle(
                  fontSize: 96,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFFFACC15),
                ),
              ),
            ),

          // 5. Right quick-action pills
          if (_mode != CameraMode.more)
            Positioned(
              right: 14,
              bottom: 242,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _sideIconBtn(
                    icon: Icons.filter_vintage_rounded,
                    active: _showFilters || _look != FilmLook.clean || _customLut != null,
                    onTap: () => setState(() {
                      _showFilters = !_showFilters;
                      _showProBar = false;
                    }),
                  ),
                  const SizedBox(height: 10),
                  _sideIconBtn(
                    icon: Icons.auto_awesome_rounded,
                    active: _autoFrameEnabled,
                    onTap: _toggleAutoFrame,
                  ),
                  const SizedBox(height: 10),
                  _sideIconBtn(
                    icon: Icons.tune_rounded,
                    active: _showProBar || _mode == CameraMode.pro,
                    onTap: () => setState(() {
                      _showProBar = !_showProBar;
                      _showFilters = false;
                    }),
                  ),
                ],
              ),
            ),

          // 6. Bottom Deck: Filters / Pro Controls / Arc Zoom Dial / Mode Bar / Shutter
          if (_mode != CameraMode.more)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_showFilters) _buildFilterStrip(),
                  if (_showProBar || _mode == CameraMode.pro) _buildProControlsBar(),
                  if (!_showFilters)
                    ArcZoomDial(
                      currentZoom: _currentZoom,
                      minZoom: _minZoom,
                      maxZoom: _maxZoom,
                      expanded: _zoomDialExpanded,
                      onZoomChanged: (z) => setState(() => _targetZoom = z.clamp(_minZoom, _maxZoom)),
                      onExpandedChanged: (exp) => setState(() => _zoomDialExpanded = exp),
                    ),
                  Container(
                    color: Colors.black.withValues(alpha: 0.72),
                    padding: EdgeInsets.fromLTRB(
                      12,
                      8,
                      12,
                      MediaQuery.of(context).padding.bottom + 14,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: CameraMode.values.map((m) {
                              final active = _mode == m;
                              return GestureDetector(
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    _mode = m;
                                    if (m == CameraMode.pro) _showProBar = true;
                                    if (m != CameraMode.more) _subMode = SubModeTag.none;
                                  });
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                  child: Text(
                                    m.label,
                                    softWrap: false,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      letterSpacing: 0.6,
                                      fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                                      color: active
                                          ? const Color(0xFFFACC15)
                                          : Colors.white.withValues(alpha: 0.78),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            // Thumbnail
                            Container(
                              width: 50,
                              height: 50,
                              decoration: BoxDecoration(
                                color: Colors.white12,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.white24),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: _lastThumbnail != null
                                  ? Image.file(_lastThumbnail!, fit: BoxFit.cover)
                                  : const Icon(Icons.photo_outlined, color: Colors.white54),
                            ),

                            // Shutter
                            GestureDetector(
                              onTap: _onShutterPressed,
                              child: Container(
                                width: 76,
                                height: 76,
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 3.0),
                                ),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  decoration: BoxDecoration(
                                    color: (_mode.isVideo || _subMode == SubModeTag.timelapse)
                                        ? const Color(0xFFEF4444)
                                        : Colors.white,
                                    borderRadius: BorderRadius.circular(_isRecording ? 10 : 999),
                                  ),
                                ),
                              ),
                            ),

                            // Flip
                            GestureDetector(
                              onTap: _flipCamera,
                              child: Container(
                                width: 50,
                                height: 50,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: Colors.white.withValues(alpha: 0.14),
                                ),
                                child: const Icon(Icons.flip_camera_android_rounded, color: Colors.white),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

          // 7. Fullscreen More Modes Grid
          if (_mode == CameraMode.more) _buildMoreGrid(),

          // 8. Top Dropdown Menu (Ratio, Timer, Overlays, Audio, Bitrate, LUT, Capabilities, Presets)
          if (_showTopMenu) _buildTopDropdownDrawer(),

          // 9. Capabilities Modal
          if (_showCapabilities) _buildCapabilitiesModal(),

          // 10. Presets Modal
          if (_showPresets) _buildPresetsModal(),
        ],
      ),
    );
  }

  Widget _sideIconBtn({
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: GlassSurface(
        padding: const EdgeInsets.all(10),
        tintColor: active
            ? const Color(0xFFFACC15).withValues(alpha: 0.25)
            : Colors.black.withValues(alpha: 0.36),
        child: Icon(
          icon,
          size: 20,
          color: active ? const Color(0xFFFACC15) : Colors.white,
        ),
      ),
    );
  }

  Widget _buildFilterStrip() {
    return Container(
      height: 82,
      padding: const EdgeInsets.symmetric(vertical: 8),
      color: Colors.black.withValues(alpha: 0.56),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          GestureDetector(
            onTap: _importCubeLut,
            child: Container(
              width: 62,
              margin: const EdgeInsets.only(right: 10),
              decoration: BoxDecoration(
                color: Colors.white12,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _customLut != null ? const Color(0xFFFACC15) : Colors.white24,
                ),
              ),
              child: const Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.file_upload_outlined, color: Color(0xFFFACC15), size: 20),
                  SizedBox(height: 2),
                  Text('.cube', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
                ],
              ),
            ),
          ),
          ...FilmLook.values.map((l) {
            final sel = _customLut == null && _look == l;
            return GestureDetector(
              onTap: () => setState(() {
                _customLut = null;
                _look = l;
              }),
              child: Container(
                width: 64,
                margin: const EdgeInsets.only(right: 10),
                child: Column(
                  children: [
                    Container(
                      height: 44,
                      decoration: BoxDecoration(
                        color: l.swatch,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: sel ? const Color(0xFFFACC15) : Colors.white24,
                          width: sel ? 2.0 : 0.8,
                        ),
                      ),
                      alignment: Alignment.bottomCenter,
                      child: l.badge.isNotEmpty
                          ? Container(
                              width: double.infinity,
                              color: const Color(0xFFFACC15),
                              alignment: Alignment.center,
                              child: Text(
                                l.badge,
                                style: const TextStyle(
                                  fontSize: 8.5,
                                  color: Colors.black,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            )
                          : null,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      l.label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: sel ? FontWeight.w800 : FontWeight.w500,
                        color: sel ? const Color(0xFFFACC15) : Colors.white70,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildProControlsBar() {
    final params = ['EV', 'ISO', 'S', 'MF', 'WB'];
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      color: Colors.black.withValues(alpha: 0.62),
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
                        color: sel ? const Color(0xFFFACC15).withValues(alpha: 0.22) : Colors.white10,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: sel ? const Color(0xFFFACC15) : Colors.transparent,
                        ),
                      ),
                      child: Column(
                        children: [
                          Text(
                            p,
                            style: TextStyle(
                              fontSize: 9.5,
                              color: sel ? const Color(0xFFFACC15) : Colors.white60,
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
                    color: _aeLocked ? const Color(0xFFFACC15) : Colors.white12,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'AE-L',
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
                    'AF-L',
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
          const SizedBox(height: 4),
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
              child: Text(
                _manualExposure ? 'MAN' : 'AUTO',
                style: const TextStyle(color: Color(0xFFFACC15), fontSize: 11),
              ),
            ),
            Expanded(
              child: Slider(
                value: _iso.toDouble().clamp(_caps.minIso.toDouble(), _caps.maxIso.toDouble()),
                min: _caps.minIso.toDouble(),
                max: _caps.maxIso.toDouble(),
                activeColor: const Color(0xFFFACC15),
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
              child: Text(
                _shutterAngle180 ? '180°' : 'TV',
                style: const TextStyle(color: Color(0xFFFACC15), fontSize: 11),
              ),
            ),
            Expanded(
              child: Slider(
                value: _shutterDenom.toDouble().clamp(4, 2000),
                min: 4,
                max: 2000,
                activeColor: const Color(0xFFFACC15),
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
              child: Text(
                _manualFocus ? 'MF' : 'AF',
                style: const TextStyle(color: Color(0xFF22C55E), fontSize: 11),
              ),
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
                activeColor: const Color(0xFFFACC15),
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
              child: const Text('AWB', style: TextStyle(color: Color(0xFFFACC15), fontSize: 11)),
            ),
          ],
        );
      default:
        return Slider(
          value: _evValue.clamp(_minEv, _maxEv),
          min: _minEv,
          max: _maxEv,
          activeColor: const Color(0xFFFACC15),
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
      (Icons.camera_outlined, 'PRO', () => setState(() { _mode = CameraMode.pro; _showProBar = true; })),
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
            onPressed: () => setState(() => _mode = CameraMode.photo),
            child: const Text('KEMBALI KE FOTO', style: TextStyle(color: Color(0xFFFACC15))),
          ),
        ],
      ),
    );
  }

  Widget _buildTopDropdownDrawer() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
          child: Container(
            padding: EdgeInsets.fromLTRB(16, MediaQuery.of(context).padding.top + 10, 16, 18),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.84),
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
              border: Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.14))),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Pengaturan Cepat', style: TextStyle(fontWeight: FontWeight.w700)),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => setState(() => _showTopMenu = false),
                    ),
                  ],
                ),
                // Aspect Ratio
                Wrap(
                  spacing: 6,
                  children: AspectRatioOption.values.map((r) {
                    final sel = _aspectRatio == r;
                    return ChoiceChip(
                      label: Text(r.label),
                      selected: sel,
                      selectedColor: const Color(0xFFFACC15),
                      labelStyle: TextStyle(color: sel ? Colors.black : Colors.white, fontSize: 12),
                      onSelected: (_) => setState(() => _aspectRatio = r),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 6),
                // Timer
                Wrap(
                  spacing: 6,
                  children: TimerOption.values.map((t) {
                    final sel = _timer == t;
                    return ChoiceChip(
                      label: Text('Timer ${t.label}'),
                      selected: sel,
                      selectedColor: const Color(0xFFFACC15),
                      labelStyle: TextStyle(color: sel ? Colors.black : Colors.white, fontSize: 11.5),
                      onSelected: (_) => setState(() => _timer = t),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
                // Pro Overlays
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _overlayChip('Focus Peak', _overlays.focusPeaking,
                        (v) => _overlays = _overlays.copyWith(focusPeaking: v)),
                    _overlayChip('Zebra', _overlays.zebraStripes,
                        (v) => _overlays = _overlays.copyWith(zebraStripes: v)),
                    _overlayChip('Histogram', _overlays.histogram,
                        (v) => _overlays = _overlays.copyWith(histogram: v)),
                    _overlayChip('Audio dB', _overlays.audioMeter, (v) {
                      _overlays = _overlays.copyWith(audioMeter: v);
                      _toggleAudioMeter(v);
                    }),
                    _overlayChip('Golden', _overlays.goldenRatio,
                        (v) => _overlays = _overlays.copyWith(goldenRatio: v)),
                  ],
                ),
                const SizedBox(height: 8),
                // Video Bitrate & FPS
                Wrap(
                  spacing: 6,
                  children: [
                    ...VideoBitrateOption.values.map((b) {
                      final sel = _videoBitrate == b;
                      return ChoiceChip(
                        label: Text(b.label),
                        selected: sel,
                        selectedColor: const Color(0xFF22C55E),
                        labelStyle: TextStyle(color: sel ? Colors.black : Colors.white, fontSize: 10.5),
                        onSelected: (_) => setState(() => _videoBitrate = b),
                      );
                    }),
                    ChoiceChip(
                      label: Text('${_videoFps}fps'),
                      selected: _videoFps == 60,
                      selectedColor: const Color(0xFF22C55E),
                      labelStyle: TextStyle(color: _videoFps == 60 ? Colors.black : Colors.white, fontSize: 10.5),
                      onSelected: (_) => setState(() => _videoFps = _videoFps == 30 ? 60 : 30),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    TextButton.icon(
                      onPressed: () => setState(() {
                        _showTopMenu = false;
                        _showCapabilities = true;
                      }),
                      icon: const Icon(Icons.memory_rounded, size: 18, color: Color(0xFFFACC15)),
                      label: const Text('Hardware Audit', style: TextStyle(color: Color(0xFFFACC15))),
                    ),
                    TextButton.icon(
                      onPressed: () {
                        setState(() => _showTopMenu = false);
                        _importCubeLut();
                      },
                      icon: const Icon(Icons.color_lens_outlined, size: 18, color: Colors.white),
                      label: const Text('Import .cube', style: TextStyle(color: Colors.white)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _overlayChip(String label, bool active, ValueChanged<bool> onChanged) {
    return FilterChip(
      label: Text(label, style: TextStyle(fontSize: 11, color: active ? Colors.black : Colors.white)),
      selected: active,
      selectedColor: const Color(0xFFFACC15),
      onSelected: (v) => setState(() => onChanged(v)),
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
              const Text('Device Capabilities (Camera2)', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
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
                  trailing: const Icon(Icons.play_arrow_rounded, color: Color(0xFFFACC15)),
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
