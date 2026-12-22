import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_object_detection/google_mlkit_object_detection.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/framing_state.dart';
import '../widgets/framing_overlay.dart';
import 'preview_screen.dart';

class CameraScreen extends StatefulWidget {
  final List<CameraDescription> cameras;

  const CameraScreen({super.key, required this.cameras});

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> with WidgetsBindingObserver {
  CameraController? _controller;
  ObjectDetector? _objectDetector;
  bool _isCameraInitialized = false;
  bool _isProcessingFrame = false;
  bool _permissionDenied = false;

  FramingState _framingState = FramingState.idle;
  AspectRatioOption _aspectRatio = AspectRatioOption.r4x5;
  bool _showGrid = true;

  int _countdown = 0;
  Timer? _countdownTimer;
  Timer? _autoShutterTimer;

  Rect? _currentBox;
  String _guideText = '';
  double _minZoom = 1.0;
  double _maxZoom = 4.0;
  double _currentZoom = 1.0;
  bool _hasAutoZoomed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initDetector();
    _initCamera();
  }

  void _initDetector() {
    final options = ObjectDetectorOptions(
      mode: DetectionMode.stream,
      classifyObjects: false,
      multipleObjects: true,
    );
    _objectDetector = ObjectDetector(options: options);
  }

  Future<void> _initCamera() async {
    final status = await Permission.camera.request();
    if (!status.isGranted) {
      setState(() => _permissionDenied = true);
      return;
    }

    if (widget.cameras.isEmpty) {
      setState(() => _guideText = 'Kamera tidak terdeteksi di perangkat ini');
      return;
    }

    final backCamera = widget.cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => widget.cameras.first,
    );

    final controller = CameraController(
      backCamera,
      ResolutionPreset.high,
      enableAudio: false,
      imageFormatGroup: Platform.isAndroid
          ? ImageFormatGroup.nv21
          : ImageFormatGroup.bgra8888,
    );

    try {
      await controller.initialize();
      _minZoom = await controller.getMinZoomLevel();
      _maxZoom = (await controller.getMaxZoomLevel()).clamp(1.0, 6.0);
      _currentZoom = _minZoom;

      if (!mounted) return;
      setState(() {
        _controller = controller;
        _isCameraInitialized = true;
      });
    } on CameraException catch (e) {
      debugPrint('Error inisialisasi kamera: $e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      _stopScanning();
      controller.dispose();
    } else if (state == AppLifecycleState.resumed) {
      _initCamera();
    }
  }

  void _startAutoFramingScan() {
    if (!_isCameraInitialized || _controller == null) return;
    if (_framingState == FramingState.scanning ||
        _framingState == FramingState.locked ||
        _framingState == FramingState.aligned) {
      _stopScanning();
      return;
    }

    setState(() {
      _framingState = FramingState.scanning;
      _countdown = 3;
      _guideText = 'Arahkan ke objek utama...';
      _currentBox = null;
      _hasAutoZoomed = false;
    });

    _controller!.setZoomLevel(_minZoom);
    _currentZoom = _minZoom;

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
          _guideText = 'Mencari subjek...';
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

        // Ambil objek dengan luas terbesar / paling dominan
        objects.sort((a, b) {
          final areaA = a.boundingBox.width * a.boundingBox.height;
          final areaB = b.boundingBox.width * b.boundingBox.height;
          return areaB.compareTo(areaA);
        });

        final primary = objects.first.boundingBox;
        final previewSize = MediaQuery.of(context).size;

        // Skala koordinat ML Kit (portrait rotation 90° -> height/width ditukar)
        final double scaleX = previewSize.width / image.height;
        final double scaleY = previewSize.height / image.width;

        final mappedBox = Rect.fromLTRB(
          primary.left * scaleX,
          primary.top * scaleY,
          primary.right * scaleX,
          primary.bottom * scaleY,
        );

        _evaluateFraming(mappedBox, previewSize);
      } catch (e) {
        debugPrint('ML Kit stream error: $e');
      } finally {
        _isProcessingFrame = false;
      }
    });
  }

  void _evaluateFraming(Rect objectBox, Size screenSize) {
    final centerObj = objectBox.center;
    final centerScreen = Offset(screenSize.width / 2, screenSize.height / 2);

    final dx = centerObj.dx - centerScreen.dx;
    final dy = centerObj.dy - centerScreen.dy;
    const threshold = 42.0; // toleransi piksel

    String guide;
    bool isAligned = false;

    if (dx > threshold) {
      guide = 'Geser kamera ke kanan →';
    } else if (dx < -threshold) {
      guide = '← Geser kamera ke kiri';
    } else if (dy > threshold) {
      guide = 'Arahkan sedikit ke bawah ↓';
    } else if (dy < -threshold) {
      guide = '↑ Arahkan sedikit ke atas';
    } else {
      guide = 'Centered — Auto-framing...';
      isAligned = true;
    }

    // Auto-zoom agar subjek mengisi ~60% lebar layar saat aligned
    if (isAligned && !_hasAutoZoomed && _controller != null && objectBox.width > 40) {
      final targetZoom = (screenSize.width * 0.60) / objectBox.width;
      final clampedZoom = targetZoom.clamp(_minZoom, _maxZoom);
      _controller!.setZoomLevel(clampedZoom);
      _currentZoom = clampedZoom;
      _hasAutoZoomed = true;

      // Jadwalkan jepret otomatis 850ms setelah lock hijau
      _autoShutterTimer?.cancel();
      _autoShutterTimer = Timer(const Duration(milliseconds: 850), () {
        if (mounted && _framingState == FramingState.aligned) {
          _capturePhoto();
        }
      });
    }

    if (!isAligned) {
      _autoShutterTimer?.cancel();
    }

    setState(() {
      _currentBox = objectBox;
      _guideText = guide;
      _framingState = isAligned ? FramingState.aligned : FramingState.locked;
    });
  }

  InputImage? _convertCameraImage(CameraImage image, CameraDescription desc) {
    final rotation = InputImageRotationValue.fromRawValue(desc.sensorOrientation) ??
        InputImageRotation.rotation90deg;
    final format = InputImageFormatValue.fromRawValue(image.format.raw) ??
        InputImageFormat.nv21;

    if (image.planes.isEmpty) return null;

    final WriteBuffer allBytes = WriteBuffer();
    for (final Plane plane in image.planes) {
      allBytes.putUint8List(plane.bytes);
    }
    final bytes = allBytes.done().buffer.asUint8List();

    return InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: Size(image.width.toDouble(), image.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: image.planes.first.bytesPerRow,
      ),
    );
  }

  Future<void> _stopScanning() async {
    _countdownTimer?.cancel();
    _autoShutterTimer?.cancel();
    final controller = _controller;
    if (controller != null && controller.value.isStreamingImages) {
      await controller.stopImageStream();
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

  Future<void> _capturePhoto() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (_framingState == FramingState.capturing) return;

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
      debugPrint('Gagal mengambil foto: $e');
    } finally {
      await _stopScanning();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _autoShutterTimer?.cancel();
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
                const Icon(Icons.videocam_off_outlined, size: 48, color: Color(0xFFFACC15)),
                const SizedBox(height: 16),
                const Text(
                  'Akses kamera diperlukan buat fitur Auto-Framing.',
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

    final isScanningActive = _framingState == FramingState.scanning ||
        _framingState == FramingState.locked ||
        _framingState == FramingState.aligned;

    return Scaffold(
      backgroundColor: const Color(0xFF0D0D0F),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Live Camera Viewfinder
          if (_isCameraInitialized && _controller != null)
            Center(
              child: AspectRatio(
                aspectRatio: 1 / _controller!.value.aspectRatio,
                child: CameraPreview(_controller!),
              ),
            )
          else
            const Center(
              child: CircularProgressIndicator(color: Color(0xFFFACC15)),
            ),

          // Viewfinder Auto-Framing Overlay (Kotak Kuning / Hijau + Guide)
          FramingOverlay(
            state: _framingState,
            targetBox: _currentBox,
            countdown: _countdown,
            guideText: _guideText,
            showGrid: _showGrid,
            aspectRatio: _aspectRatio,
          ),

          // Top Bar Minimalis (Ratio + Grid + Zoom badge)
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    // Aspect Ratio pill
                    GestureDetector(
                      onTap: () {
                        final list = AspectRatioOption.values;
                        final next = (list.indexOf(_aspectRatio) + 1) % list.length;
                        setState(() => _aspectRatio = list[next]);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.52),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Text(
                          _aspectRatio.label,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),

                    // Zoom level indicator
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.52),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: _hasAutoZoomed
                              ? const Color(0xFF22C55E)
                              : Colors.white24,
                        ),
                      ),
                      child: Text(
                        '${_currentZoom.toStringAsFixed(1)}x',
                        style: TextStyle(
                          color: _hasAutoZoomed
                              ? const Color(0xFF22C55E)
                              : Colors.white,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),

                    // Toggle Grid 3x3
                    IconButton(
                      onPressed: () => setState(() => _showGrid = !_showGrid),
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.black.withValues(alpha: 0.52),
                        side: const BorderSide(color: Colors.white24),
                      ),
                      icon: Icon(
                        _showGrid ? Icons.grid_on_rounded : Icons.grid_off_rounded,
                        color: _showGrid ? const Color(0xFFFACC15) : Colors.white70,
                        size: 20,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Bottom Control Bar (Sparkle Scan + Shutter + Reset Zoom)
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              padding: const EdgeInsets.fromLTRB(28, 22, 28, 42),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    const Color(0xFF0D0D0F).withValues(alpha: 0.92),
                    const Color(0xFF0D0D0F).withValues(alpha: 0.0),
                  ],
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  // Tombol Sparkle (Auto-Framing Scan)
                  GestureDetector(
                    onTap: _startAutoFramingScan,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isScanningActive
                            ? const Color(0xFFFACC15)
                            : Colors.white.withValues(alpha: 0.14),
                        border: Border.all(
                          color: isScanningActive
                              ? const Color(0xFFFACC15)
                              : Colors.white30,
                          width: 1.5,
                        ),
                      ),
                      child: Icon(
                        isScanningActive
                            ? Icons.close_rounded
                            : Icons.auto_awesome_rounded,
                        color: isScanningActive
                            ? const Color(0xFF0D0D0F)
                            : const Color(0xFFFACC15),
                        size: 26,
                      ),
                    ),
                  ),

                  // Tombol Shutter Utama
                  GestureDetector(
                    onTap: _capturePhoto,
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
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _framingState == FramingState.aligned
                              ? const Color(0xFF22C55E)
                              : Colors.white,
                        ),
                      ),
                    ),
                  ),

                  // Reset Zoom 1.0x
                  GestureDetector(
                    onTap: () {
                      _controller?.setZoomLevel(_minZoom);
                      setState(() {
                        _currentZoom = _minZoom;
                        _hasAutoZoomed = false;
                      });
                    },
                    child: Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.14),
                        border: Border.all(color: Colors.white30, width: 1.2),
                      ),
                      alignment: Alignment.center,
                      child: const Text(
                        '1x',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
