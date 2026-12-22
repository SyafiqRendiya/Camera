import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';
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
import '../widgets/glass_surface.dart';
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
  TimerOption _timerOption = TimerOption.off;
  ZoomSpeed _zoomSpeed = ZoomSpeed.cinematic;
  FlashMode _flashMode = FlashMode.off;
  FilmLook _selectedLook = FilmLook.clean;

  bool _isInitialized = false;
  bool _isReinitializing = false;
  bool _permissionDenied = false;
  bool _isFrontCamera = false;
  bool _showTopMenu = false;
  bool _showFilterStrip = false;
  bool _showMoreGrid = false;
  bool _showProPanel = false;
  bool _aeLocked = false;
  bool _afLocked = false;
  String? _lastPhotoPath;

  // Smooth Ease-In Zoom Engine + ~2% subtle motion blur during fast zoom
  double _minZoom = 1.0;
  double _maxZoom = 5.0;
  double _currentZoom = 1.0;
  double _zoomMotionBlur = 0.0; // 0.0 .. ~2.2 sigma
  late AnimationController _zoomAnimCtrl;
  Animation<double>? _zoomAnim;
  double _pinchStartZoom = 1.0;
  Timer? _blurResetTimer;

  // Real EV & Touch Focus
  double _evMin = -2.0;
  double _evMax = 2.0;
  double _evValue = 0.0;
  Offset? _focusPoint;
  Timer? _focusHideTimer;

  // Real Horizon Level
  double _rollRadians = 0.0;

  // Video Recording
  bool _isRecording = false;
  bool _isPaused = false;
  Duration _recordDuration = Duration.zero;
  Timer? _recordTimer;

  // Auto-Frame (ML Kit)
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
        if (anim != null &&
            _controller != null &&
            _controller!.value.isInitialized &&
            !_isReinitializing) {
          final prev = _currentZoom;
          _currentZoom = anim.value.clamp(_minZoom, _maxZoom);
          _controller!.setZoomLevel(_currentZoom);

          // Subtle ~2% motion blur peak proportional to zoom velocity
          final velocity = (_currentZoom - prev).abs();
          final targetBlur = (velocity * 18.0).clamp(0.0, 2.2);
          _zoomMotionBlur = _zoomMotionBlur * 0.55 + targetBlur * 0.45;
          if (mounted) setState(() {});
        }
      })
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) {
          if (mounted) setState(() => _zoomMotionBlur = 0.0);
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
      _rollRadians = _rollRadians * 0.82 + roll * 0.18;
      setState(() {});
    });
  }

  /// Safe camera initialization that NEVER calls buildPreview() on a disposed controller.
  Future<void> _initCamera() async {
    if (_isReinitializing) return;
    _isReinitializing = true;

    final camStatus = await Permission.camera.request();
    if (!camStatus.isGranted) {
      _isReinitializing = false;
      if (mounted) setState(() => _permissionDenied = true);
      return;
    }
    if (_mode.isVideo) {
      await Permission.microphone.request();
    }

    if (widget.cameras.isEmpty) {
      _isReinitializing = false;
      return;
    }

    // 1. Detach old controller from widget tree BEFORE disposing it!
    final oldController = _controller;
    if (mounted) {
      setState(() {
        _isInitialized = false;
        _controller = null;
      });
    } else {
      _isInitialized = false;
      _controller = null;
    }

    // Give Flutter one frame to unmount CameraPreview(oldController)
    await Future<void>.delayed(const Duration(milliseconds: 24));
    if (oldController != null) {
      try {
        if (oldController.value.isStreamingImages) {
          await oldController.stopImageStream();
        }
      } catch (_) {}
      try {
        await oldController.dispose();
      } catch (_) {}
    }

    final targetDirection =
        _isFrontCamera ? CameraLensDirection.front : CameraLensDirection.back;
    final selected = widget.cameras.firstWhere(
      (c) => c.lensDirection == targetDirection,
      orElse: () => widget.cameras.first,
    );

    final newController = CameraController(
      selected,
      _mode.isVideo ? ResolutionPreset.veryHigh : ResolutionPreset.high,
      enableAudio: _mode.isVideo,
      imageFormatGroup: Platform.isAndroid
          ? ImageFormatGroup.nv21
          : ImageFormatGroup.bgra8888,
    );

    try {
      await newController.initialize();
      await newController.setFlashMode(_flashMode);

      _minZoom = await newController.getMinZoomLevel();
      _maxZoom = (await newController.getMaxZoomLevel()).clamp(1.0, 10.0);
      _currentZoom = _minZoom.clamp(1.0, _maxZoom);
      _evMin = await newController.getMinExposureOffset();
      _evMax = await newController.getMaxExposureOffset();
      _evValue = 0.0;

      if (!mounted) {
        await newController.dispose();
        return;
      }
      setState(() {
        _controller = newController;
        _isInitialized = true;
      });
    } on CameraException catch (e) {
      debugPrint('Camera init error: $e');
      try {
        await newController.dispose();
      } catch (_) {}
    } finally {
      _isReinitializing = false;
    }
  }

  void _animateZoomTo(double target) {
    final clamped = target.clamp(_minZoom, _maxZoom);
    _zoomAnimCtrl.duration = Duration(milliseconds: _zoomSpeed.durationMs);
    // Ease-in-out curve for cinematic smooth zoom ramp
    _zoomAnim = Tween<double>(begin: _currentZoom, end: clamped).animate(
      CurvedAnimation(parent: _zoomAnimCtrl, curve: Curves.easeInOutCubic),
    );
    _zoomAnimCtrl.forward(from: 0);
  }

  void _setZoomImmediate(double target) {
    _zoomAnimCtrl.stop();
    final clamped = target.clamp(_minZoom, _maxZoom);
    final delta = (clamped - _currentZoom).abs();
    _currentZoom = clamped;
    if (_controller != null && _controller!.value.isInitialized && !_isReinitializing) {
      _controller!.setZoomLevel(clamped);
    }

    // Subtle ~2% motion blur when dragging zoom fast
    final targetBlur = (delta * 14.0).clamp(0.0, 2.0);
    setState(() => _zoomMotionBlur = targetBlur);
    _blurResetTimer?.cancel();
    _blurResetTimer = Timer(const Duration(milliseconds: 110), () {
      if (mounted) setState(() => _zoomMotionBlur = 0.0);
    });
  }

  Future<void> _onTapFocus(TapUpDetails details, BoxConstraints constraints) async {
    final c = _controller;
    if (c == null || !c.value.isInitialized || _isReinitializing) return;
    if (_showTopMenu) {
      setState(() => _showTopMenu = false);
      return;
    }

    final dx = (details.localPosition.dx / constraints.maxWidth).clamp(0.0, 1.0);
    final dy = (details.localPosition.dy / constraints.maxHeight).clamp(0.0, 1.0);

    HapticFeedback.selectionClick();
    setState(() => _focusPoint = details.localPosition);

    try {
      await c.setFocusPoint(Offset(dx, dy));
      await c.setExposurePoint(Offset(dx, dy));
    } catch (_) {}

    _focusHideTimer?.cancel();
    _focusHideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _focusPoint = null);
    });
  }

  Future<void> _toggleAeLock() async {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final next = !_aeLocked;
    try {
      await c.setExposureMode(next ? ExposureMode.locked : ExposureMode.auto);
      HapticFeedback.lightImpact();
      setState(() => _aeLocked = next);
    } catch (_) {}
  }

  Future<void> _toggleAfLock() async {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final next = !_afLocked;
    try {
      await c.setFocusMode(next ? FocusMode.locked : FocusMode.auto);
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

  Future<void> _onShutterPressed() async {
    if (_mode.isVideo) {
      await _toggleVideoRecording();
      return;
    }

    if (_timerOption.seconds > 0 && _framingState == FramingState.idle) {
      setState(() {
        _framingState = FramingState.scanning;
        _countdown = _timerOption.seconds;
      });
      _countdownTimer?.cancel();
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) {
          t.cancel();
          return;
        }
        if (_countdown > 1) {
          setState(() => _countdown--);
        } else {
          t.cancel();
          setState(() {
            _countdown = 0;
            _framingState = FramingState.idle;
          });
          _capturePhoto();
        }
      });
      return;
    }

    await _capturePhoto();
  }

  Future<void> _capturePhoto() async {
    final c = _controller;
    if (c == null || !c.value.isInitialized || _isReinitializing) return;
    if (_framingState == FramingState.capturing) return;

    HapticFeedback.mediumImpact();
    setState(() => _framingState = FramingState.capturing);

    try {
      if (c.value.isStreamingImages) {
        await c.stopImageStream();
      }
      final file = await c.takePicture();
      if (!mounted) return;
      setState(() => _lastPhotoPath = file.path);

      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PreviewScreen(
            imagePath: file.path,
            aspectRatio: _aspectRatio,
            initialLook: _selectedLook,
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
    final c = _controller;
    if (c == null || !c.value.isInitialized || _isReinitializing) return;

    if (!_isRecording) {
      try {
        await c.startVideoRecording();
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
      } catch (_) {}
    } else {
      try {
        _recordTimer?.cancel();
        final file = await c.stopVideoRecording();
        HapticFeedback.heavyImpact();
        await Gal.putVideo(file.path);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Video tersimpan ke galeri'),
            backgroundColor: Color(0xFF22C55E),
            behavior: SnackBarBehavior.floating,
          ),
        );
      } catch (_) {} finally {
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

  // --- Auto-Frame (ML Kit) ---
  void _startAutoFrameScan() {
    if (!_isInitialized || _controller == null || _isReinitializing) return;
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
    final c = _controller;
    if (c == null || !c.value.isInitialized || c.value.isStreamingImages) return;

    c.startImageStream((CameraImage image) async {
      if (_isProcessingFrame ||
          _isReinitializing ||
          (_framingState != FramingState.locked &&
              _framingState != FramingState.aligned)) {
        return;
      }
      _isProcessingFrame = true;

      try {
        final inputImage = _convertCameraImage(image, c.description);
        if (inputImage == null || _objectDetector == null) return;
        final objects = await _objectDetector!.processImage(inputImage);
        if (!mounted || objects.isEmpty) return;

        objects.sort((a, b) => (b.boundingBox.width * b.boundingBox.height)
            .compareTo(a.boundingBox.width * a.boundingBox.height));

        final primary = objects.first.boundingBox;
        final size = MediaQuery.of(context).size;
        final scaleX = size.width / image.height;
        final scaleY = (size.width / 0.75) / image.width;

        _evaluateFraming(
          Rect.fromLTRB(
            primary.left * scaleX,
            primary.top * scaleY,
            primary.right * scaleX,
            primary.bottom * scaleY,
          ),
          Size(size.width, size.width / 0.75),
        );
      } catch (_) {} finally {
        _isProcessingFrame = false;
      }
    });
  }

  void _evaluateFraming(Rect objectBox, Size viewSize) {
    final dx = objectBox.center.dx - viewSize.width / 2;
    final dy = objectBox.center.dy - viewSize.height / 2;
    const threshold = 42.0;

    String guide;
    bool aligned = false;
    if (dx > threshold) {
      guide = 'Move phone right →';
    } else if (dx < -threshold) {
      guide = '← Move phone left';
    } else if (dy > threshold) {
      guide = 'Tilt down ↓';
    } else if (dy < -threshold) {
      guide = '↑ Tilt up';
    } else {
      guide = 'Centered — Framing your shot...';
      aligned = true;
    }

    if (aligned && !_hasAutoZoomed && objectBox.width > 40) {
      final targetZoom = (viewSize.width * 0.60) / objectBox.width;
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
    final format = InputImageFormatValue.fromRawValue(image.format.raw) ??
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
    if (c != null && c.value.isInitialized && c.value.isStreamingImages) {
      try {
        await c.stopImageStream();
      } catch (_) {}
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
      backgroundColor: const Color(0xFF121216),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 26),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Pengaturan & Hardware',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  '${_caps.deviceModel} • Android SDK ${_caps.sdkInt}',
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                const SizedBox(height: 14),
                _infoRow('Performance Profile', _caps.performanceProfile),
                _infoRow('Camera2 Level', _caps.hardwareLevel),
                _infoRow('Stabilization (HW)', _caps.availableStabilizationSummary.join(' + ')),
                _infoRow('RAW DNG Support', _caps.supportsRaw ? 'Supported' : 'Not reported'),
                _infoRow('Manual Sensor', _caps.supportsManualSensor ? 'Supported' : 'Auto only'),
                _infoRow('ISO Range', '${_caps.minIso} – ${_caps.maxIso}'),
                _infoRow('Thermal Status', _caps.thermalStatus),
                _infoRow('RAM / Storage', '${_caps.availRamMb} MB / ${_caps.availStorageGb} GB'),
                const Divider(height: 26, color: Colors.white12),
                const Text('Zoom Speed (Ease-In)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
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
                        color: active ? Colors.black : Colors.white,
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
                const Divider(height: 26, color: Colors.white12),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Grid Sepertiga (Rule of Thirds)'),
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
                  title: const Text('Golden Ratio'),
                  value: _overlays.goldenRatio,
                  activeThumbColor: const Color(0xFFFACC15),
                  onChanged: (v) {
                    setState(() => _overlays = _overlays.copyWith(goldenRatio: v));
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

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.white54, fontSize: 12)),
          Text(value, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12)),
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
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      final old = _controller;
      if (mounted) {
        setState(() {
          _isInitialized = false;
          _controller = null;
        });
      }
      _stopAutoFrame();
      old?.dispose();
    } else if (state == AppLifecycleState.resumed) {
      _initCamera();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _zoomAnimCtrl.dispose();
    _blurResetTimer?.cancel();
    _accelSub?.cancel();
    _recordTimer?.cancel();
    _countdownTimer?.cancel();
    _autoShutterTimer?.cancel();
    _focusHideTimer?.cancel();
    _objectDetector?.close();
    final old = _controller;
    _controller = null;
    old?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_permissionDenied) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.videocam_off_rounded, size: 48, color: Color(0xFFFACC15)),
                const SizedBox(height: 16),
                const Text(
                  'Izin kamera diperlukan untuk membuka Framed Pro.',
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

    final screenSize = MediaQuery.of(context).size;
    final topBarHeight = MediaQuery.of(context).padding.top + 56.0;
    final activeRatio = _aspectRatio.value == 0.0
        ? screenSize.width / screenSize.height
        : _aspectRatio.value;
    final previewBoxWidth = screenSize.width;
    final previewBoxHeight = (_aspectRatio.value == 0.0)
        ? screenSize.height
        : (previewBoxWidth / activeRatio).clamp(240.0, screenSize.height);

    final isScanningActive = _framingState == FramingState.scanning ||
        _framingState == FramingState.locked ||
        _framingState == FramingState.aligned;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Live WYSIWYG Aspect-Ratio Clipped Viewfinder (1:1 shows actual 1:1 on screen!)
          Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              width: previewBoxWidth,
              height: previewBoxHeight,
              child: ClipRect(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final hasLiveCam = _isInitialized &&
                        _controller != null &&
                        _controller!.value.isInitialized &&
                        !_isReinitializing;

                    return GestureDetector(
                      onTapUp: (d) => _onTapFocus(d, constraints),
                      onScaleStart: (_) => _pinchStartZoom = _currentZoom,
                      onScaleUpdate: (d) {
                        if ((d.scale - 1.0).abs() > 0.02) {
                          _setZoomImmediate(_pinchStartZoom * d.scale);
                        }
                      },
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (hasLiveCam)
                            ImageFiltered(
                              imageFilter: ImageFilter.blur(
                                sigmaX: _zoomMotionBlur,
                                sigmaY: _zoomMotionBlur,
                              ),
                              child: FittedBox(
                                fit: BoxFit.cover,
                                child: SizedBox(
                                  width: _controller!.value.previewSize?.height ??
                                      constraints.maxWidth,
                                  height: _controller!.value.previewSize?.width ??
                                      constraints.maxHeight,
                                  child: CameraPreview(_controller!),
                                ),
                              ),
                            )
                          else
                            const Center(
                              child: CircularProgressIndicator(
                                color: Color(0xFFFACC15),
                                strokeWidth: 2.2,
                              ),
                            ),

                          // Viewfinder Overlays & Auto-Frame Box inside exact ratio viewport
                          ViewfinderOverlays(
                            config: _overlays,
                            rollRadians: _rollRadians,
                            framingState: _framingState,
                            targetBox: _currentBox,
                            countdown: _countdown,
                            guideText: _guideText,
                          ),

                          // Focus reticle + side brightness sun slider (like reference photo)
                          if (_focusPoint != null)
                            Positioned(
                              left: (_focusPoint!.dx - 34).clamp(6.0, constraints.maxWidth - 104.0),
                              top: (_focusPoint!.dy - 34).clamp(6.0, constraints.maxHeight - 80.0),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 68,
                                    height: 68,
                                    decoration: BoxDecoration(
                                      border: Border.all(color: Colors.white, width: 1.6),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  SizedBox(
                                    height: 92,
                                    width: 28,
                                    child: RotatedBox(
                                      quarterTurns: 3,
                                      child: SliderTheme(
                                        data: SliderTheme.of(context).copyWith(
                                          activeTrackColor: Colors.white,
                                          inactiveTrackColor: Colors.white30,
                                          thumbColor: const Color(0xFFFACC15),
                                          trackHeight: 1.8,
                                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                                          overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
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
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),

          // 2. Minimalist Top Bar (Flash • Auto-Frame Scan • Hamburger Menu)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              height: topBarHeight,
              padding: EdgeInsets.only(top: MediaQuery.of(context).padding.top, left: 12, right: 12),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.72),
                    Colors.transparent,
                  ],
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    onPressed: _cycleFlash,
                    icon: Icon(
                      _flashIcon,
                      color: _flashMode == FlashMode.off ? Colors.white : const Color(0xFFFACC15),
                      size: 22,
                    ),
                  ),

                  // Center: Recording timer OR Auto-Frame Scan button
                  if (_isRecording)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.redAccent,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '● ${_formatDuration(_recordDuration)}',
                        style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800),
                      ),
                    )
                  else
                    IconButton(
                      onPressed: _startAutoFrameScan,
                      icon: Icon(
                        isScanningActive ? Icons.close_rounded : Icons.center_focus_strong_rounded,
                        color: isScanningActive ? const Color(0xFFFACC15) : Colors.white,
                        size: 23,
                      ),
                    ),

                  IconButton(
                    onPressed: () => setState(() => _showTopMenu = !_showTopMenu),
                    icon: Icon(
                      _showTopMenu ? Icons.close_rounded : Icons.menu_rounded,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                ],
              ),
            ),
          ),

          // 3. Top Liquid Glass Dropdown Drawer (like reference image 4: Aspect Ratio, Timer, HDR/Settings)
          if (_showTopMenu)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ClipRRect(
                borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
                  child: Container(
                    padding: EdgeInsets.fromLTRB(16, MediaQuery.of(context).padding.top + 10, 16, 20),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
                      border: Border(bottom: BorderSide(color: Colors.white.withValues(alpha: 0.14))),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            IconButton(
                              onPressed: () => setState(() => _showTopMenu = false),
                              icon: const Icon(Icons.close_rounded, color: Colors.white, size: 24),
                            ),
                          ],
                        ),
                        // Aspect Ratio selector pill bar
                        GlassSurface(
                          borderRadius: 14,
                          tintColor: Colors.white.withValues(alpha: 0.08),
                          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                          child: Row(
                            children: AspectRatioOption.values.map((r) {
                              final active = r == _aspectRatio;
                              return Expanded(
                                child: GestureDetector(
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    setState(() => _aspectRatio = r);
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(vertical: 10),
                                    alignment: Alignment.center,
                                    child: Text(
                                      r.label,
                                      style: TextStyle(
                                        color: active ? const Color(0xFFFACC15) : Colors.white,
                                        fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        // Timer selector pill bar
                        GlassSurface(
                          borderRadius: 14,
                          tintColor: Colors.white.withValues(alpha: 0.08),
                          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                          child: Row(
                            children: TimerOption.values.map((t) {
                              final active = t == _timerOption;
                              return Expanded(
                                child: GestureDetector(
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    setState(() => _timerOption = t);
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(vertical: 10),
                                    alignment: Alignment.center,
                                    child: Text(
                                      t == TimerOption.off ? 'Timer: Nonaktif' : t.label,
                                      style: TextStyle(
                                        color: active ? const Color(0xFFFACC15) : Colors.white,
                                        fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: GestureDetector(
                                onTap: () {
                                  setState(() => _showTopMenu = false);
                                  _startAutoFrameScan();
                                },
                                child: GlassSurface(
                                  borderRadius: 14,
                                  tintColor: const Color(0xFFFACC15),
                                  padding: const EdgeInsets.symmetric(vertical: 12),
                                  child: const Center(
                                    child: Text(
                                      'AUTO FRAME',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(color: Colors.black, fontWeight: FontWeight.w800, fontSize: 11, height: 1.15),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: GestureDetector(
                                onTap: () {
                                  setState(() => _showTopMenu = false);
                                  _toggleAeLock();
                                },
                                child: GlassSurface(
                                  borderRadius: 14,
                                  tintColor: _aeLocked
                                      ? const Color(0xFFFACC15).withValues(alpha: 0.25)
                                      : Colors.white.withValues(alpha: 0.08),
                                  padding: const EdgeInsets.symmetric(vertical: 14),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      const Icon(Icons.lock_outline_rounded, size: 17, color: Colors.white),
                                      const SizedBox(width: 6),
                                      Text(_aeLocked ? 'AE Lock' : 'AE Auto', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: GestureDetector(
                                onTap: () {
                                  setState(() => _showTopMenu = false);
                                  _openCapabilitiesSheet();
                                },
                                child: GlassSurface(
                                  borderRadius: 14,
                                  tintColor: Colors.white.withValues(alpha: 0.08),
                                  padding: const EdgeInsets.symmetric(vertical: 14),
                                  child: const Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(Icons.settings_outlined, size: 17, color: Colors.white),
                                      SizedBox(width: 6),
                                      Text('Pengaturan', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // 4. Right Floating Filter Button (matches reference image 2)
          if (!_showTopMenu && !_showMoreGrid)
            Positioned(
              right: 14,
              bottom: 214,
              child: GestureDetector(
                onTap: () => setState(() => _showFilterStrip = !_showFilterStrip),
                child: GlassSurface(
                  padding: const EdgeInsets.all(10),
                  tintColor: _showFilterStrip
                      ? const Color(0xFFFACC15).withValues(alpha: 0.25)
                      : Colors.black.withValues(alpha: 0.36),
                  child: Icon(
                    Icons.filter_vintage_outlined,
                    color: _showFilterStrip ? const Color(0xFFFACC15) : Colors.white,
                    size: 20,
                  ),
                ),
              ),
            ),

          // 5. Bottom Control Stack (Liquid Glass)
          if (!_showMoreGrid)
            Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 26),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.84),
                      Colors.black.withValues(alpha: 0.36),
                      Colors.transparent,
                    ],
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Optional Pro EV/Lock panel
                    if (_showProPanel && _mode == CameraMode.pro)
                      GlassSurface(
                        borderRadius: 16,
                        tintColor: Colors.black.withValues(alpha: 0.56),
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'EV ${_evValue >= 0 ? '+' : ''}${_evValue.toStringAsFixed(1)}',
                                  style: const TextStyle(color: Color(0xFFFACC15), fontSize: 12, fontWeight: FontWeight.w700),
                                ),
                                Row(
                                  children: [
                                    _miniChip('AE-L', _aeLocked, _toggleAeLock),
                                    const SizedBox(width: 6),
                                    _miniChip('AF-L', _afLocked, _toggleAfLock),
                                    const SizedBox(width: 6),
                                    Text(_caps.availableStabilizationSummary.first, style: const TextStyle(fontSize: 10.5, color: Color(0xFFFACC15), fontWeight: FontWeight.w700)),
                                  ],
                                ),
                              ],
                            ),
                            SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                activeTrackColor: const Color(0xFFFACC15),
                                thumbColor: const Color(0xFFFACC15),
                                inactiveTrackColor: Colors.white24,
                                trackHeight: 2.0,
                                overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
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
                          ],
                        ),
                      ),

                    // Floating Filter Strip (matches reference image 6)
                    if (_showFilterStrip) ...[
                      SizedBox(
                        height: 68,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          itemCount: FilmLook.values.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 10),
                          itemBuilder: (context, idx) {
                            final look = FilmLook.values[idx];
                            final active = look == _selectedLook;
                            return GestureDetector(
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _selectedLook = look);
                              },
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Container(
                                    width: 58,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: active ? const Color(0xFFFACC15) : Colors.white24,
                                        width: active ? 2 : 1,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: Text(
                                      look.badge.isEmpty ? 'RAW' : look.badge.split('•').last,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: active ? const Color(0xFFFACC15) : Colors.white,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    look.label,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                                      color: active ? const Color(0xFFFACC15) : Colors.white70,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],

                    // Semicircular Liquid Glass Arc Zoom Dial
                    if (!_showFilterStrip)
                      ArcZoomDial(
                        currentZoom: _currentZoom,
                        minZoom: _minZoom,
                        maxZoom: _maxZoom,
                        onZoomChanged: _setZoomImmediate,
                        onPresetSelected: _animateZoomTo,
                      ),

                    const SizedBox(height: 12),

                    // Mode Selector Row (JALANAN • VIDEO • FOTO • PRO • SELENGKAPNYA)
                    SizedBox(
                      height: 28,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        itemCount: CameraMode.values.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 22),
                        itemBuilder: (context, idx) {
                          final m = CameraMode.values[idx];
                          final active = m == _mode;
                          return GestureDetector(
                            onTap: () async {
                              if (m == CameraMode.more) {
                                setState(() => _showMoreGrid = true);
                                return;
                              }
                              final needReinit = m.isVideo != _mode.isVideo;
                              setState(() {
                                _mode = m;
                                _showProPanel = m == CameraMode.pro;
                              });
                              if (needReinit) await _initCamera();
                            },
                            child: Center(
                              child: Text(
                                m.label,
                                style: TextStyle(
                                  color: active ? const Color(0xFFFACC15) : Colors.white70,
                                  fontSize: 12,
                                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                                  letterSpacing: 0.6,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),

                    const SizedBox(height: 14),

                    // Bottom Action Row (Last Shot Thumbnail • Shutter • Switch Camera)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        // Left: Gallery Preview Thumbnail (or Sparkle Auto-Frame if empty)
                        GestureDetector(
                          onTap: () {
                            if (_lastPhotoPath != null) {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => PreviewScreen(
                                    imagePath: _lastPhotoPath!,
                                    aspectRatio: _aspectRatio,
                                    initialLook: _selectedLook,
                                  ),
                                ),
                              );
                            } else {
                              _startAutoFrameScan();
                            }
                          },
                          child: Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              color: Colors.white.withValues(alpha: 0.14),
                              border: Border.all(color: Colors.white24),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: _lastPhotoPath != null && File(_lastPhotoPath!).existsSync()
                                ? Image.file(File(_lastPhotoPath!), fit: BoxFit.cover)
                                : const Icon(Icons.auto_awesome_rounded, color: Color(0xFFFACC15), size: 22),
                          ),
                        ),

                        // Center: Flagship Double-Ring Shutter / Record Button
                        GestureDetector(
                          onTap: _onShutterPressed,
                          child: Container(
                            width: 76,
                            height: 76,
                            padding: const EdgeInsets.all(5),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: _framingState == FramingState.aligned
                                    ? const Color(0xFF22C55E)
                                    : Colors.white,
                                width: 3.2,
                              ),
                            ),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              margin: EdgeInsets.all(_isRecording ? 14 : 0),
                              decoration: BoxDecoration(
                                color: _mode.isVideo
                                    ? Colors.redAccent
                                    : (_framingState == FramingState.aligned
                                        ? const Color(0xFF22C55E)
                                        : Colors.white),
                                borderRadius: BorderRadius.circular(_isRecording ? 9 : 999),
                              ),
                            ),
                          ),
                        ),

                        // Right: Liquid Glass Switch Camera Button
                        GestureDetector(
                          onTap: _isRecording
                              ? null
                              : () async {
                                  setState(() => _isFrontCamera = !_isFrontCamera);
                                  await _initCamera();
                                },
                          child: GlassSurface(
                            padding: const EdgeInsets.all(13),
                            tintColor: Colors.white.withValues(alpha: 0.14),
                            child: const Icon(Icons.autorenew_rounded, color: Colors.white, size: 22),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

          // 6. Fullscreen Frosted "SELENGKAPNYA" 3-Column Mode Grid (matches reference image 7)
          if (_showMoreGrid)
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                child: Container(
                  color: Colors.black.withValues(alpha: 0.86),
                  padding: EdgeInsets.fromLTRB(20, MediaQuery.of(context).padding.top + 18, 20, 32),
                  child: Column(
                    children: [
                      Align(
                        alignment: Alignment.centerRight,
                        child: IconButton(
                          onPressed: () => setState(() => _showMoreGrid = false),
                          icon: const Icon(Icons.close_rounded, color: Colors.white, size: 26),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Expanded(
                        child: GridView.count(
                          crossAxisCount: 3,
                          crossAxisSpacing: 16,
                          mainAxisSpacing: 22,
                          children: [
                            _gridTile(Icons.auto_awesome_rounded, 'AUTO-FRAME', () {
                              setState(() => _showMoreGrid = false);
                              _startAutoFrameScan();
                            }),
                            _gridTile(Icons.tune_rounded, 'PRO', () {
                              setState(() {
                                _showMoreGrid = false;
                                _mode = CameraMode.pro;
                                _showProPanel = true;
                              });
                            }),
                            _gridTile(Icons.filter_rounded, 'FILM', () {
                              setState(() {
                                _showMoreGrid = false;
                                _showFilterStrip = true;
                              });
                            }),
                            _gridTile(Icons.panorama_horizontal_rounded, 'PANO', _comingSoon),
                            _gridTile(Icons.local_florist_outlined, 'MAKRO', _comingSoon),
                            _gridTile(Icons.slow_motion_video_rounded, 'SLO-MO', _comingSoon),
                            _gridTile(Icons.timelapse_rounded, 'TIMELAPSE', _comingSoon),
                            _gridTile(Icons.document_scanner_outlined, 'SCAN TEKS', _comingSoon),
                            _gridTile(Icons.settings_outlined, 'HARDWARE', () {
                              setState(() => _showMoreGrid = false);
                              _openCapabilitiesSheet();
                            }),
                          ],
                        ),
                      ),
                      Text(
                        'SELENGKAPNYA',
                        style: TextStyle(color: const Color(0xFFFACC15), fontWeight: FontWeight.w800, fontSize: 13, letterSpacing: 1.0),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _gridTile(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: Colors.white, size: 32),
          const SizedBox(height: 10),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700, letterSpacing: 0.4),
          ),
        ],
      ),
    );
  }

  void _comingSoon() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Mode ini masuk Phase 4–5 (butuh pipeline native Camera2/ML Kit).'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Widget _miniChip(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: active ? const Color(0xFFFACC15) : Colors.white12,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          label,
          style: TextStyle(color: active ? Colors.black : Colors.white70, fontSize: 10, fontWeight: FontWeight.w800),
        ),
      ),
    );
  }
}
