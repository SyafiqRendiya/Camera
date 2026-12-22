import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';
import '../models/camera_models.dart';
import '../services/device_capability_service.dart';
import '../widgets/arc_zoom_dial.dart';
import '../widgets/viewfinder_overlays.dart';
import 'preview_screen.dart';

class ProCameraScreen extends StatefulWidget {
  final List<CameraDescription> cameras;

  const ProCameraScreen({super.key, required this.cameras});

  @override
  State<ProCameraScreen> createState() => _ProCameraScreenState();
}

class _ProCameraScreenState extends State<ProCameraScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  CameraController? _controller;
  ObjectDetector? _objectDetector;
  StreamSubscription<AccelerometerEvent>? _accelSub;

  DeviceCapabilities _caps = const DeviceCapabilities();
  CameraMode _mode = CameraMode.photo;
  AspectRatioOption _aspectRatio = AspectRatioOption.r3x4;
  OverlayConfig _overlays = const OverlayConfig();
  StabilizationPref _stabPref = StabilizationPref.wide;
  ZoomSpeed _zoomSpeed = ZoomSpeed.cinematic;
  FlashMode _flashMode = FlashMode.off;

  bool _isInitialized = false;
  bool _permissionDenied = false;
  bool _isFrontCamera = false;
  bool _showProPanel = false;
  bool _aeLocked = false;
  bool _afLocked = false;

  // Real Zoom Engine
  double _minZoom = 1.0;
  double _maxZoom = 4.0;
  double _currentZoom = 1.0;
  late AnimationController _zoomAnimCtrl;
  Animation<double>? _zoomAnim;
  double _pinchStartZoom = 1.0;

  // Real EV / Exposure Offset
  double _evMin = -2.0;
  double _evMax = 2.0;
  double _evValue = 0.0;

  // Touch Focus indicator
  Offset? _focusPoint;
  Timer? _focusHideTimer;

  // Real Horizon Level from accelerometer
  double _rollRadians = 0.0;

  // Real Video Recording state
  bool _isRecording = false;
  bool _isPaused = false;
  Duration _recordDuration = Duration.zero;
  Timer? _recordTimer;

  // Auto-Frame (ML Kit) state
  FramingState _framingState = FramingState.idle;
  bool _isProcessingFrame = false;
  int _countdown = 0;
  Timer? _countdownTimer;
  Timer? _autoShutterTimer;
  Rect? _currentBox;
  String _guideText = '';
  bool _hasAutoZoomed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _zoomAnimCtrl = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: _zoomSpeed.durationMs),
    )..addListener(() {
        final anim = _zoomAnim;
        if (anim != null && _controller != null && _controller!.value.isInitialized) {
          _currentZoom = anim.value;
          _controller!.setZoomLevel(anim.value.clamp(_minZoom, _maxZoom));
          if (mounted) setState(() {});
        }
      });

    _initDetector();
    _initSensors();
    _boot();
  }

  Future<void> _boot() async {
    final caps = await DeviceCapabilityService.fetchCapabilities();
    if (mounted) setState(() => _caps = caps);
    await _initCamera();
  }

  void _initDetector() {
    _objectDetector = ObjectDetector(
      options: ObjectDetectorOptions(
        mode: DetectionMode.stream,
        classifyObjects: false,
        multipleObjects: true,
      ),
    );
  }

  void _initSensors() {
    _accelSub = accelerometerEventStream().listen((event) {
      if (!_overlays.horizonLevel || !mounted) return;
      final roll = math.atan2(event.x, event.y);
      // Low-pass filter for natural smooth horizon bar (no jitter)
      _rollRadians = _rollRadians * 0.82 + roll * 0.18;
      setState(() {});
    });
  }

  Future<void> _initCamera() async {
    final camStatus = await Permission.camera.request();
    if (!camStatus.isGranted) {
      setState(() => _permissionDenied = true);
      return;
    }
    await Permission.microphone.request();

    if (widget.cameras.isEmpty) return;

    final targetDirection =
        _isFrontCamera ? CameraLensDirection.front : CameraLensDirection.back;
    final selected = widget.cameras.firstWhere(
      (c) => c.lensDirection == targetDirection,
      orElse: () => widget.cameras.first,
    );

    final oldController = _controller;
    if (oldController != null) {
      await _stopAutoFrame();
      await oldController.dispose();
    }

    final controller = CameraController(
      selected,
      _mode.isVideo ? ResolutionPreset.veryHigh : ResolutionPreset.high,
      enableAudio: _mode.isVideo,
      imageFormatGroup: Platform.isAndroid
          ? ImageFormatGroup.nv21
          : ImageFormatGroup.bgra8888,
    );

    try {
      await controller.initialize();
      await controller.setFlashMode(_flashMode);

      _minZoom = await controller.getMinZoomLevel();
      _maxZoom = (await controller.getMaxZoomLevel()).clamp(1.0, 10.0);
      _currentZoom = _minZoom;

      _evMin = await controller.getMinExposureOffset();
      _evMax = await controller.getMaxExposureOffset();
      _evValue = 0.0;

      if (!mounted) return;
      setState(() {
        _controller = controller;
        _isInitialized = true;
      });
    } on CameraException catch (e) {
      debugPrint('Camera init error: $e');
    }
  }

  void _animateZoomTo(double target) {
    final clamped = target.clamp(_minZoom, _maxZoom);
    _zoomAnimCtrl.duration = Duration(milliseconds: _zoomSpeed.durationMs);
    _zoomAnim = Tween<double>(begin: _currentZoom, end: clamped).animate(
      CurvedAnimation(parent: _zoomAnimCtrl, curve: Curves.easeInOutCubic),
    );
    _zoomAnimCtrl.forward(from: 0);
  }

  void _setZoomImmediate(double target) {
    _zoomAnimCtrl.stop();
    final clamped = target.clamp(_minZoom, _maxZoom);
    _currentZoom = clamped;
    _controller?.setZoomLevel(clamped);
    setState(() {});
  }

  Future<void> _onTapFocus(TapUpDetails details, BoxConstraints constraints) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;

    final dx = (details.localPosition.dx / constraints.maxWidth).clamp(0.0, 1.0);
    final dy = (details.localPosition.dy / constraints.maxHeight).clamp(0.0, 1.0);

    HapticFeedback.selectionClick();
    setState(() => _focusPoint = details.localPosition);

    try {
      await controller.setFocusPoint(Offset(dx, dy));
      await controller.setExposurePoint(Offset(dx, dy));
    } catch (_) {}

    _focusHideTimer?.cancel();
    _focusHideTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _focusPoint = null);
    });
  }

  Future<void> _toggleAeLock() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final next = !_aeLocked;
    try {
      await controller.setExposureMode(
        next ? ExposureMode.locked : ExposureMode.auto,
      );
      HapticFeedback.lightImpact();
      setState(() => _aeLocked = next);
    } catch (_) {}
  }

  Future<void> _toggleAfLock() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final next = !_afLocked;
    try {
      await controller.setFocusMode(
        next ? FocusMode.locked : FocusMode.auto,
      );
      HapticFeedback.lightImpact();
      setState(() => _afLocked = next);
    } catch (_) {}
  }

  Future<void> _cycleFlash() async {
    final modes = [FlashMode.off, FlashMode.auto, FlashMode.always, FlashMode.torch];
    final next = modes[(modes.indexOf(_flashMode) + 1) % modes.length];
    try {
      await _controller?.setFlashMode(next);
      setState(() => _flashMode = next);
    } catch (_) {}
  }

  IconData get _flashIcon {
    switch (_flashMode) {
      case FlashMode.off:
        return Icons.flash_off_rounded;
      case FlashMode.auto:
        return Icons.flash_auto_rounded;
      case FlashMode.always:
        return Icons.flash_on_rounded;
      case FlashMode.torch:
        return Icons.highlight_rounded;
    }
  }

  Future<void> _onPrimaryShutter() async {
    if (_mode.isVideo) {
      await _toggleVideoRecording();
    } else {
      await _capturePhoto();
    }
  }

  Future<void> _capturePhoto() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (_framingState == FramingState.capturing) return;

    HapticFeedback.mediumImpact();
    setState(() => _framingState = FramingState.capturing);

    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
      final file = await controller.takePicture();
      if (!mounted) return;

      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PreviewScreen(
            imagePath: file.path,
            aspectRatio: _aspectRatio,
          ),
        ),
      );
    } on CameraException catch (e) {
      debugPrint('Capture error: $e');
    } finally {
      await _stopAutoFrame();
    }
  }

  Future<void> _toggleVideoRecording() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;

    if (!_isRecording) {
      try {
        await controller.startVideoRecording();
        HapticFeedback.heavyImpact();
        setState(() {
          _isRecording = true;
          _isPaused = false;
          _recordDuration = Duration.zero;
        });
        _recordTimer?.cancel();
        _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted && _isRecording && !_isPaused) {
            setState(() => _recordDuration += const Duration(seconds: 1));
          }
        });
      } on CameraException catch (e) {
        debugPrint('Start recording error: $e');
      }
    } else {
      try {
        _recordTimer?.cancel();
        final file = await controller.stopVideoRecording();
        HapticFeedback.heavyImpact();
        await Gal.putVideo(file.path);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Video berhasil disimpan ke galeri'),
            backgroundColor: Color(0xFF22C55E),
            behavior: SnackBarBehavior.floating,
          ),
        );
      } on CameraException catch (e) {
        debugPrint('Stop recording error: $e');
      } finally {
        if (mounted) {
          setState(() {
            _isRecording = false;
            _isPaused = false;
            _recordDuration = Duration.zero;
          });
        }
      }
    }
  }

  Future<void> _togglePauseVideo() async {
    final controller = _controller;
    if (controller == null || !_isRecording) return;
    try {
      if (_isPaused) {
        await controller.resumeVideoRecording();
      } else {
        await controller.pauseVideoRecording();
      }
      setState(() => _isPaused = !_isPaused);
    } catch (_) {}
  }

  // --- Auto-Frame (ML Kit) ---
  void _startAutoFrameScan() {
    if (!_isInitialized || _controller == null) return;
    if (_framingState == FramingState.scanning ||
        _framingState == FramingState.locked ||
        _framingState == FramingState.aligned) {
      _stopAutoFrame();
      return;
    }

    setState(() {
      _framingState = FramingState.scanning;
      _countdown = 3;
      _guideText = 'Finding your shot...';
      _currentBox = null;
      _hasAutoZoomed = false;
    });
    _animateZoomTo(_minZoom);

    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_countdown > 1) {
        setState(() => _countdown--);
      } else {
        timer.cancel();
        setState(() {
          _countdown = 0;
          _framingState = FramingState.locked;
          _guideText = 'Locking subject...';
        });
        _startImageStream();
      }
    });
  }

  void _startImageStream() {
    final controller = _controller;
    if (controller == null || controller.value.isStreamingImages) return;

    controller.startImageStream((CameraImage image) async {
      if (_isProcessingFrame ||
          (_framingState != FramingState.locked &&
              _framingState != FramingState.aligned)) {
        return;
      }
      _isProcessingFrame = true;

      try {
        final inputImage = _convertCameraImage(image, controller.description);
        if (inputImage == null || _objectDetector == null) return;
        final objects = await _objectDetector!.processImage(inputImage);
        if (!mounted || objects.isEmpty) return;

        objects.sort((a, b) => (b.boundingBox.width * b.boundingBox.height)
            .compareTo(a.boundingBox.width * a.boundingBox.height));

        final primary = objects.first.boundingBox;
        final size = MediaQuery.of(context).size;
        final scaleX = size.width / image.height;
        final scaleY = size.height / image.width;

        _evaluateFraming(
          Rect.fromLTRB(
            primary.left * scaleX,
            primary.top * scaleY,
            primary.right * scaleX,
            primary.bottom * scaleY,
          ),
          size,
        );
      } catch (_) {} finally {
        _isProcessingFrame = false;
      }
    });
  }

  void _evaluateFraming(Rect objectBox, Size screenSize) {
    final dx = objectBox.center.dx - screenSize.width / 2;
    final dy = objectBox.center.dy - screenSize.height / 2;
    const threshold = 42.0;

    String guide;
    bool aligned = false;
    if (dx > threshold) {
      guide = 'Move your phone right →';
    } else if (dx < -threshold) {
      guide = '← Move your phone left';
    } else if (dy > threshold) {
      guide = 'Tilt slightly down ↓';
    } else if (dy < -threshold) {
      guide = '↑ Tilt slightly up';
    } else {
      guide = 'Centered — Framing your shot...';
      aligned = true;
    }

    if (aligned && !_hasAutoZoomed && objectBox.width > 40) {
      final targetZoom = (screenSize.width * 0.60) / objectBox.width;
      _animateZoomTo(targetZoom);
      _hasAutoZoomed = true;
      _autoShutterTimer?.cancel();
      _autoShutterTimer = Timer(const Duration(milliseconds: 900), () {
        if (mounted && _framingState == FramingState.aligned) {
          _capturePhoto();
        }
      });
    }

    if (!aligned) _autoShutterTimer?.cancel();

    setState(() {
      _currentBox = objectBox;
      _guideText = guide;
      _framingState = aligned ? FramingState.aligned : FramingState.locked;
    });
  }

  InputImage? _convertCameraImage(CameraImage image, CameraDescription desc) {
    final rotation =
        InputImageRotationValue.fromRawValue(desc.sensorOrientation) ??
            InputImageRotation.rotation90deg;
    final format =
        InputImageFormatValue.fromRawValue(image.format.raw) ??
            InputImageFormat.nv21;
    if (image.planes.isEmpty) return null;
    final WriteBuffer allBytes = WriteBuffer();
    for (final Plane plane in image.planes) {
      allBytes.putUint8List(plane.bytes);
    }
    return InputImage.fromBytes(
      bytes: allBytes.done().buffer.asUint8List(),
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: image.planes.first.bytesPerRow,
      ),
    );
  }

  Future<void> _stopAutoFrame() async {
    _countdownTimer?.cancel();
    _autoShutterTimer?.cancel();
    final c = _controller;
    if (c != null && c.value.isStreamingImages) {
      await c.stopImageStream();
    }
    if (mounted) {
      setState(() {
        _framingState = FramingState.idle;
        _countdown = 0;
        _currentBox = null;
        _guideText = '';
        _hasAutoZoomed = false;
      });
    }
  }

  void _openCapabilitiesSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF141418),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Device Capabilities & Settings',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  '${_caps.deviceModel} • Android SDK ${_caps.sdkInt}',
                  style: const TextStyle(color: Colors.white54, fontSize: 12.5),
                ),
                const SizedBox(height: 16),

                // Real Hardware Report
                _infoRow('Performance Profile', _caps.performanceProfile),
                _infoRow('Camera2 Level', _caps.hardwareLevel),
                _infoRow('Stabilization (HW)', _caps.availableStabilizationSummary.join(' + ')),
                _infoRow('RAW DNG Support', _caps.supportsRaw ? 'Supported' : 'Not reported'),
                _infoRow('Manual Sensor', _caps.supportsManualSensor ? 'Supported' : 'Auto only'),
                _infoRow('ISO Range', '${_caps.minIso} – ${_caps.maxIso}'),
                _infoRow('Zoom Range', '${_minZoom.toStringAsFixed(1)}× – ${_maxZoom.toStringAsFixed(1)}×'),
                _infoRow('Thermal Status', _caps.thermalStatus),
                _infoRow('RAM / Free Storage', '${_caps.availRamMb} MB / ${_caps.availStorageGb} GB'),

                const Divider(height: 28, color: Colors.white12),
                const Text(
                  'Stabilization Crop Preference',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: StabilizationPref.values.map((pref) {
                    final active = pref == _stabPref;
                    return ChoiceChip(
                      label: Text(pref.label),
                      selected: active,
                      selectedColor: const Color(0xFFFACC15),
                      labelStyle: TextStyle(
                        color: active ? const Color(0xFF0A0A0C) : Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                      onSelected: (_) {
                        setState(() => _stabPref = pref);
                        Navigator.pop(ctx);
                      },
                    );
                  }).toList(),
                ),

                const SizedBox(height: 16),
                const Text(
                  'Zoom Ramp Speed',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: ZoomSpeed.values.map((spd) {
                    final active = spd == _zoomSpeed;
                    return ChoiceChip(
                      label: Text(spd.label),
                      selected: active,
                      selectedColor: const Color(0xFFFACC15),
                      labelStyle: TextStyle(
                        color: active ? const Color(0xFF0A0A0C) : Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                      onSelected: (_) {
                        setState(() => _zoomSpeed = spd);
                        Navigator.pop(ctx);
                      },
                    );
                  }).toList(),
                ),

                const Divider(height: 28, color: Colors.white12),
                const Text(
                  'Viewfinder Overlays',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Rule of Thirds'),
                  value: _overlays.ruleOfThirds,
                  activeThumbColor: const Color(0xFFFACC15),
                  onChanged: (v) {
                    setState(() => _overlays = _overlays.copyWith(ruleOfThirds: v));
                    Navigator.pop(ctx);
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Golden Ratio'),
                  value: _overlays.goldenRatio,
                  activeThumbColor: const Color(0xFFFACC15),
                  onChanged: (v) {
                    setState(() => _overlays = _overlays.copyWith(goldenRatio: v));
                    Navigator.pop(ctx);
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Horizon Level (Accelerometer)'),
                  value: _overlays.horizonLevel,
                  activeThumbColor: const Color(0xFFFACC15),
                  onChanged: (v) {
                    setState(() => _overlays = _overlays.copyWith(horizonLevel: v));
                    Navigator.pop(ctx);
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Safe Area Guide'),
                  value: _overlays.safeArea,
                  activeThumbColor: const Color(0xFFFACC15),
                  onChanged: (v) {
                    setState(() => _overlays = _overlays.copyWith(safeArea: v));
                    Navigator.pop(ctx);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openMoreModesSheet() {
    final planned = [
      ('Film Camera', 'Tersedia di Framed Lab'),
      ('Panorama', 'Roadmap Phase 5'),
      ('Document Scanner', 'Roadmap Phase 5 (ML Kit)'),
      ('Whiteboard Scanner', 'Roadmap Phase 5 (ML Kit)'),
      ('Time Lapse', 'Roadmap Phase 4'),
      ('Long Exposure', 'Membutuhkan Manual Sensor'),
      ('Slow Motion', 'Tergantung FPS perangkat'),
      ('Dual View', 'Multi-cam API hardware'),
    ];
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF141418),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'More Modes',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: planned
                    .map(
                      (item) => Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 9),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              item.$1,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 12.5,
                              ),
                            ),
                            Text(
                              item.$2,
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.white54, fontSize: 12.5)),
          Text(value, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12.5)),
        ],
      ),
    );
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      _stopAutoFrame();
      c.dispose();
    } else if (state == AppLifecycleState.resumed) {
      _initCamera();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _zoomAnimCtrl.dispose();
    _accelSub?.cancel();
    _recordTimer?.cancel();
    _countdownTimer?.cancel();
    _autoShutterTimer?.cancel();
    _focusHideTimer?.cancel();
    _objectDetector?.close();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_permissionDenied) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.videocam_off_rounded,
                    size: 48, color: Color(0xFFFACC15)),
                const SizedBox(height: 16),
                const Text(
                  'Izin kamera diperlukan untuk menggunakan Framed Pro.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => openAppSettings(),
                  child: const Text('Buka Pengaturan'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final isProMode =
        _mode == CameraMode.proPhoto || _mode == CameraMode.proVideo;
    final isScanningActive = _framingState == FramingState.scanning ||
        _framingState == FramingState.locked ||
        _framingState == FramingState.aligned;

    return Scaffold(
      backgroundColor: const Color(0xFF0A0A0C),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Live Viewfinder with Pinch-to-Zoom & Touch-to-Focus
          LayoutBuilder(
            builder: (context, constraints) => GestureDetector(
              onTapUp: (d) => _onTapFocus(d, constraints),
              onScaleStart: (_) => _pinchStartZoom = _currentZoom,
              onScaleUpdate: (d) {
                if ((d.scale - 1.0).abs() > 0.02) {
                  _setZoomImmediate(_pinchStartZoom * d.scale);
                }
              },
              child: _isInitialized && _controller != null
                  ? Center(
                      child: AspectRatio(
                        aspectRatio: 1 / _controller!.value.aspectRatio,
                        child: CameraPreview(_controller!),
                      ),
                    )
                  : const Center(
                      child: CircularProgressIndicator(color: Color(0xFFFACC15)),
                    ),
            ),
          ),

          // Viewfinder Overlays & Auto-Frame Box
          ViewfinderOverlays(
            config: _overlays,
            rollRadians: _rollRadians,
            framingState: _framingState,
            targetBox: _currentBox,
            countdown: _countdown,
            guideText: _guideText,
          ),

          // Touch focus ring indicator
          if (_focusPoint != null)
            Positioned(
              left: _focusPoint!.dx - 28,
              top: _focusPoint!.dy - 28,
              child: IgnorePointer(
                child: Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: const Color(0xFFFACC15),
                      width: 1.6,
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ),

          // Top Minimalist Control Bar
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        IconButton(
                          onPressed: _cycleFlash,
                          icon: Icon(_flashIcon,
                              color: _flashMode == FlashMode.off
                                  ? Colors.white70
                                  : const Color(0xFFFACC15),
                              size: 21),
                        ),
                        // Aspect ratio pill
                        GestureDetector(
                          onTap: () {
                            final list = AspectRatioOption.values;
                            final next =
                                (list.indexOf(_aspectRatio) + 1) % list.length;
                            setState(() => _aspectRatio = list[next]);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: Text(
                              _aspectRatio.label,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),

                    // Recording Timer pill when recording
                    if (_isRecording)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                          color: Colors.redAccent.withValues(alpha: 0.88),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '● ${_formatDuration(_recordDuration)}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      )
                    else
                      GestureDetector(
                        onTap: _openCapabilitiesSheet,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: Text(
                            _caps.availableStabilizationSummary.first,
                            style: const TextStyle(
                              fontSize: 11,
                              color: Color(0xFFFACC15),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),

                    Row(
                      children: [
                        if (isProMode)
                          TextButton(
                            onPressed: () =>
                                setState(() => _showProPanel = !_showProPanel),
                            child: Text(
                              'PRO',
                              style: TextStyle(
                                color: _showProPanel
                                    ? const Color(0xFFFACC15)
                                    : Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        IconButton(
                          onPressed: _openCapabilitiesSheet,
                          icon: const Icon(Icons.tune_rounded,
                              color: Colors.white, size: 21),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Bottom Stack: Pro Panel + Arc Zoom Dial + Mode Selector + Shutter Row
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 28),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    const Color(0xFF0A0A0C).withValues(alpha: 0.96),
                    const Color(0xFF0A0A0C).withValues(alpha: 0.65),
                    Colors.transparent,
                  ],
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Collapsible Real Pro Control Panel
                  if (isProMode && _showProPanel)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141418).withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'EV ${_evValue >= 0 ? '+' : ''}${_evValue.toStringAsFixed(1)}',
                                style: const TextStyle(
                                  color: Color(0xFFFACC15),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Row(
                                children: [
                                  _lockChip('AE-L', _aeLocked, _toggleAeLock),
                                  const SizedBox(width: 6),
                                  _lockChip('AF-L', _afLocked, _toggleAfLock),
                                ],
                              ),
                            ],
                          ),
                          SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              activeTrackColor: const Color(0xFFFACC15),
                              thumbColor: const Color(0xFFFACC15),
                              inactiveTrackColor: Colors.white24,
                              trackHeight: 2.2,
                              overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 12,
                              ),
                            ),
                            child: Slider(
                              value: _evValue.clamp(_evMin, _evMax),
                              min: _evMin,
                              max: _evMax,
                              onChanged: (v) {
                                setState(() => _evValue = v);
                                _controller?.setExposureOffset(v);
                              },
                            ),
                          ),
                          Text(
                            'HW Sensor: ${_caps.hardwareLevel} • ISO ${_caps.minIso}-${_caps.maxIso} • ${_caps.supportsRaw ? 'RAW Ready' : 'JPEG'}',
                            style: const TextStyle(
                              color: Colors.white38,
                              fontSize: 10.5,
                            ),
                          ),
                        ],
                      ),
                    ),

                  // Premium Semicircular Arc Zoom Dial
                  ArcZoomDial(
                    currentZoom: _currentZoom,
                    minZoom: _minZoom,
                    maxZoom: _maxZoom,
                    onZoomChanged: _setZoomImmediate,
                    onPresetSelected: _animateZoomTo,
                  ),

                  const SizedBox(height: 12),

                  // Main Camera Mode Selector
                  SizedBox(
                    height: 30,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: CameraMode.values.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 18),
                      itemBuilder: (context, idx) {
                        final m = CameraMode.values[idx];
                        final active = m == _mode;
                        return GestureDetector(
                          onTap: () async {
                            if (m == CameraMode.more) {
                              _openMoreModesSheet();
                              return;
                            }
                            final needReinit = m.isVideo != _mode.isVideo;
                            setState(() {
                              _mode = m;
                              _showProPanel = (m == CameraMode.proPhoto ||
                                  m == CameraMode.proVideo);
                            });
                            if (needReinit) await _initCamera();
                          },
                          child: Center(
                            child: Text(
                              m.label.toUpperCase(),
                              style: TextStyle(
                                color: active
                                    ? const Color(0xFFFACC15)
                                    : Colors.white60,
                                fontSize: 11.5,
                                fontWeight: active
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                                letterSpacing: 0.7,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),

                  const SizedBox(height: 14),

                  // Shutter / Record / Auto-Frame Scan / Switch Camera Row
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      // Left button: Pause (while recording) OR Sparkle Auto-Frame
                      if (_isRecording)
                        IconButton(
                          onPressed: _togglePauseVideo,
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.white12,
                            fixedSize: const Size(52, 52),
                          ),
                          icon: Icon(
                            _isPaused
                                ? Icons.play_arrow_rounded
                                : Icons.pause_rounded,
                            color: Colors.white,
                            size: 26,
                          ),
                        )
                      else
                        GestureDetector(
                          onTap: _startAutoFrameScan,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            width: 52,
                            height: 52,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isScanningActive
                                  ? const Color(0xFFFACC15)
                                  : Colors.white.withValues(alpha: 0.12),
                              border: Border.all(
                                color: isScanningActive
                                    ? const Color(0xFFFACC15)
                                    : Colors.white24,
                              ),
                            ),
                            child: Icon(
                              isScanningActive
                                  ? Icons.close_rounded
                                  : Icons.auto_awesome_rounded,
                              color: isScanningActive
                                  ? const Color(0xFF0A0A0C)
                                  : const Color(0xFFFACC15),
                              size: 23,
                            ),
                          ),
                        ),

                      // Primary Shutter / Record Button
                      GestureDetector(
                        onTap: _onPrimaryShutter,
                        child: Container(
                          width: 78,
                          height: 78,
                          padding: const EdgeInsets.all(5),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: _framingState == FramingState.aligned
                                  ? const Color(0xFF22C55E)
                                  : Colors.white,
                              width: 3.5,
                            ),
                          ),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            decoration: BoxDecoration(
                              color: _mode.isVideo
                                  ? Colors.redAccent
                                  : (_framingState == FramingState.aligned
                                      ? const Color(0xFF22C55E)
                                      : Colors.white),
                              borderRadius: BorderRadius.circular(
                                _isRecording ? 10 : 999,
                              ),
                            ),
                            margin: EdgeInsets.all(_isRecording ? 14 : 0),
                          ),
                        ),
                      ),

                      // Right button: Switch Front / Rear Camera
                      IconButton(
                        onPressed: _isRecording
                            ? null
                            : () async {
                                setState(() => _isFrontCamera = !_isFrontCamera);
                                await _initCamera();
                              },
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.white.withValues(alpha: 0.12),
                          fixedSize: const Size(52, 52),
                        ),
                        icon: const Icon(
                          Icons.cameraswitch_rounded,
                          color: Colors.white,
                          size: 23,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _lockChip(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: active ? const Color(0xFFFACC15) : Colors.white10,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? const Color(0xFF0A0A0C) : Colors.white70,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
}
