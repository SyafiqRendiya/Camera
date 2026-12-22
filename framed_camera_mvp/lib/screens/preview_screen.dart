import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import '../models/framing_state.dart';
import '../utils/image_processor.dart';

class PreviewScreen extends StatefulWidget {
  final String imagePath;
  final AspectRatioOption aspectRatio;

  const PreviewScreen({
    super.key,
    required this.imagePath,
    required this.aspectRatio,
  });

  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

class _PreviewScreenState extends State<PreviewScreen> {
  int _activeTab = 0; // 0: Looks, 1: Adjust, 2: Effects, 3: Frames
  FilmLook _selectedLook = FilmLook.portra;
  FrameStyle _selectedFrame = FrameStyle.none;
  double _warmth = 0.08;
  double _contrast = 1.04;
  double _grain = 0.22;
  double _vignette = 0.18;

  Uint8List? _renderedBytes;
  bool _isDeveloping = true;
  bool _isSaving = false;
  bool _showOriginal = false;

  @override
  void initState() {
    super.initState();
    _developImage();
  }

  Future<void> _developImage() async {
    setState(() => _isDeveloping = true);
    try {
      final bytes = await ImageProcessor.processInIsolate(
        ProcessParams(
          inputPath: widget.imagePath,
          targetAspectRatio: widget.aspectRatio.value,
          look: _selectedLook,
          warmth: _warmth,
          contrast: _contrast,
          grain: _grain,
          vignette: _vignette,
          frameStyle: _selectedFrame,
        ),
      );
      if (!mounted) return;
      setState(() {
        _renderedBytes = bytes;
        _isDeveloping = false;
      });
    } catch (e) {
      debugPrint('Error developing image: $e');
      if (mounted) setState(() => _isDeveloping = false);
    }
  }

  Future<void> _saveToGallery() async {
    if (_renderedBytes == null || _isSaving) return;
    setState(() => _isSaving = true);

    try {
      final tempDir = await getTemporaryDirectory();
      final outPath =
          '${tempDir.path}/framed_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final file = File(outPath);
      await file.writeAsBytes(_renderedBytes!);
      await Gal.putImage(file.path);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Foto berhasil disimpan ke galeri'),
          backgroundColor: Color(0xFF22C55E),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Gagal menyimpan: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0D0D0F),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0D0D0F),
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close_rounded, color: Colors.white),
        ),
        title: Text(
          _isDeveloping ? 'Developing...' : 'Framed Lab',
          style: const TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.3,
          ),
        ),
        centerTitle: true,
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: (_renderedBytes == null || _isSaving) ? null : _saveToGallery,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFFACC15),
                foregroundColor: const Color(0xFF0D0D0F),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                minimumSize: const Size(0, 34),
              ),
              child: _isSaving
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Color(0xFF0D0D0F),
                      ),
                    )
                  : const Text(
                      'Simpan',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                    ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // Area Preview Foto (tahan untuk Before/After)
          Expanded(
            child: GestureDetector(
              onTapDown: (_) => setState(() => _showOriginal = true),
              onTapUp: (_) => setState(() => _showOriginal = false),
              onTapCancel: () => setState(() => _showOriginal = false),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: _showOriginal
                        ? Image.file(
                            File(widget.imagePath),
                            fit: BoxFit.contain,
                          )
                        : (_renderedBytes != null
                            ? Image.memory(
                                _renderedBytes!,
                                fit: BoxFit.contain,
                              )
                            : const SizedBox.shrink()),
                  ),
                  if (_isDeveloping)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: const Color(0xFFFACC15)),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Color(0xFFFACC15),
                            ),
                          ),
                          SizedBox(width: 10),
                          Text(
                            'Developing film...',
                            style: TextStyle(
                              color: Color(0xFFFACC15),
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  Positioned(
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        _showOriginal ? 'BEFORE (RAW)' : 'Tahan foto untuk Before/After',
                        style: const TextStyle(fontSize: 11, color: Colors.white70),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Panel Kontrol Tab (Looks / Adjust / Effects / Frames)
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            decoration: const BoxDecoration(
              color: Color(0xFF16161A),
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Tab Bar
                Row(
                  children: [
                    _buildTab('Looks', 0),
                    _buildTab('Adjust', 1),
                    _buildTab('Effects', 2),
                    _buildTab('Frames', 3),
                  ],
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 92,
                  child: _buildActivePanel(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTab(String label, int index) {
    final isSelected = _activeTab == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _activeTab = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: isSelected ? const Color(0xFFFACC15) : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: isSelected ? const Color(0xFFFACC15) : Colors.white54,
              fontSize: 13,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActivePanel() {
    switch (_activeTab) {
      case 0: // Looks
        return ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: FilmLook.values.length,
          separatorBuilder: (_, __) => const SizedBox(width: 10),
          itemBuilder: (context, idx) {
            final look = FilmLook.values[idx];
            final active = look == _selectedLook;
            return GestureDetector(
              onTap: () {
                setState(() => _selectedLook = look);
                _developImage();
              },
              child: Container(
                width: 108,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: active
                      ? const Color(0xFFFACC15).withValues(alpha: 0.14)
                      : Colors.white.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: active ? const Color(0xFFFACC15) : Colors.white12,
                    width: active ? 1.5 : 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      look.label,
                      style: TextStyle(
                        color: active ? const Color(0xFFFACC15) : Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      look.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white54, fontSize: 10.5),
                    ),
                  ],
                ),
              ),
            );
          },
        );

      case 1: // Adjust
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildSlider(
              label: 'Warmth',
              value: _warmth,
              min: -0.6,
              max: 0.6,
              onChanged: (v) => setState(() => _warmth = v),
              onChangeEnd: (_) => _developImage(),
            ),
            _buildSlider(
              label: 'Contrast',
              value: _contrast,
              min: 0.7,
              max: 1.4,
              onChanged: (v) => setState(() => _contrast = v),
              onChangeEnd: (_) => _developImage(),
            ),
          ],
        );

      case 2: // Effects
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _buildSlider(
              label: 'Grain',
              value: _grain,
              min: 0.0,
              max: 0.8,
              onChanged: (v) => setState(() => _grain = v),
              onChangeEnd: (_) => _developImage(),
            ),
            _buildSlider(
              label: 'Vignette',
              value: _vignette,
              min: 0.0,
              max: 0.8,
              onChanged: (v) => setState(() => _vignette = v),
              onChangeEnd: (_) => _developImage(),
            ),
          ],
        );

      case 3: // Frames
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: FrameStyle.values.map((style) {
            final active = style == _selectedFrame;
            return GestureDetector(
              onTap: () {
                setState(() => _selectedFrame = style);
                _developImage();
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: active
                      ? const Color(0xFFFACC15).withValues(alpha: 0.16)
                      : Colors.white.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: active ? const Color(0xFFFACC15) : Colors.white12,
                  ),
                ),
                child: Text(
                  style.label,
                  style: TextStyle(
                    color: active ? const Color(0xFFFACC15) : Colors.white70,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            );
          }).toList(),
        );

      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildSlider({
    required String label,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
  }) {
    return Row(
      children: [
        SizedBox(
          width: 68,
          child: Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 12.5),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: const Color(0xFFFACC15),
              thumbColor: const Color(0xFFFACC15),
              inactiveTrackColor: Colors.white24,
              trackHeight: 2.5,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              value: value,
              min: min,
              max: max,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
        ),
      ],
    );
  }
}
