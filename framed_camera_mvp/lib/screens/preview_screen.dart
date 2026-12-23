import 'dart:io';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import '../models/camera_models.dart';
import '../utils/image_processor.dart';

class PreviewScreen extends StatefulWidget {
  final File rawImage;
  final AspectRatioOption aspectRatio;
  final FilmLook initialLook;
  final double initialGrain;
  final double wbKelvin;
  final bool docEnhance;
  final bool tiltShift;
  final bool portraitBokeh;
  final double bokehStrength;
  final List<double>? customLutMatrix;

  const PreviewScreen({
    super.key,
    required this.rawImage,
    required this.aspectRatio,
    this.initialLook = FilmLook.clean,
    this.initialGrain = 0.12,
    this.wbKelvin = 5500,
    this.docEnhance = false,
    this.tiltShift = false,
    this.portraitBokeh = false,
    this.bokehStrength = 0.65,
    this.customLutMatrix,
  });

  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

class _PreviewScreenState extends State<PreviewScreen> {
  late FilmLook _look;
  late double _grain;
  FrameStyle _frameStyle = FrameStyle.none;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _look = widget.initialLook;
    _grain = widget.initialGrain;
  }

  Future<void> _saveToGallery() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final processed = await ImageProcessor.processAndRender(
        inputFile: widget.rawImage,
        aspectRatio: widget.aspectRatio,
        look: _look,
        frameStyle: _frameStyle,
        grain: _grain,
        wbKelvin: widget.wbKelvin,
        docEnhance: widget.docEnhance,
        tiltShift: widget.tiltShift,
        portraitBokeh: widget.portraitBokeh,
        bokehStrength: widget.bokehStrength,
        customLutMatrix: widget.customLutMatrix,
      );
      await Gal.putImage(processed.path);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Disimpan ke Galeri')),
      );
      Navigator.pop(context, processed);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gagal simpan: $e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeMatrix = widget.customLutMatrix ?? _look.colorMatrix;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('Preview & Finish', style: TextStyle(fontSize: 16)),
        actions: [
          TextButton.icon(
            onPressed: _saving ? null : _saveToGallery,
            icon: _saving
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_alt_rounded, color: Color(0xFFFACC15)),
            label: const Text(
              'Simpan',
              style: TextStyle(color: Color(0xFFFACC15), fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: Container(
                margin: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: _frameStyle == FrameStyle.none
                      ? Colors.transparent
                      : (_frameStyle == FrameStyle.filmStrip
                          ? const Color(0xFF121214)
                          : const Color(0xFFF8F6F1)),
                  borderRadius: BorderRadius.circular(10),
                ),
                padding: EdgeInsets.fromLTRB(
                  _frameStyle == FrameStyle.none ? 0 : 12,
                  _frameStyle == FrameStyle.none ? 0 : 12,
                  _frameStyle == FrameStyle.none ? 0 : 12,
                  _frameStyle == FrameStyle.polaroid ? 38 : (_frameStyle == FrameStyle.none ? 0 : 12),
                ),
                child: ColorFiltered(
                  colorFilter: ColorFilter.matrix(activeMatrix),
                  child: Image.file(widget.rawImage, fit: BoxFit.contain),
                ),
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            decoration: BoxDecoration(
              color: const Color(0xFF101014),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
              border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.12))),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: FilmLook.values.map((l) {
                      final selected = _look == l;
                      return GestureDetector(
                        onTap: () => setState(() => _look = l),
                        child: Container(
                          margin: const EdgeInsets.only(right: 10),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: selected ? const Color(0xFFFACC15) : Colors.white10,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            l.label,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: selected ? Colors.black : Colors.white,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: FrameStyle.values.map((fs) {
                    final sel = _frameStyle == fs;
                    return Expanded(
                      child: GestureDetector(
                        onTap: () => setState(() => _frameStyle = fs),
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: sel ? Colors.white24 : Colors.white10,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            fs.label,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: sel ? const Color(0xFFFACC15) : Colors.white70,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Text('Grain', style: TextStyle(fontSize: 12, color: Colors.white70)),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                          overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                        ),
                        child: Slider(
                          value: _grain,
                          min: 0.0,
                          max: 0.6,
                          activeColor: const Color(0xFFFACC15),
                          onChanged: (v) => setState(() => _grain = v),
                        ),
                      ),
                    ),
                    Text(
                      '${(_grain * 100).round()}%',
                      style: const TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
