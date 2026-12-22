import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Flagship Liquid Glass Semicircular Arc Zoom Dial (matches Realme / OPPO / Vivo / iPhone).
/// Compact frosted pill bar when inactive; smoothly expands into curved dial with mm readouts.
class ArcZoomDial extends StatefulWidget {
  final double currentZoom;
  final double minZoom;
  final double maxZoom;
  final ValueChanged<double> onZoomChanged;
  final ValueChanged<double> onPresetSelected;

  const ArcZoomDial({
    super.key,
    required this.currentZoom,
    required this.minZoom,
    required this.maxZoom,
    required this.onZoomChanged,
    required this.onPresetSelected,
  });

  @override
  State<ArcZoomDial> createState() => _ArcZoomDialState();
}

class _ArcZoomDialState extends State<ArcZoomDial> {
  bool _isExpanded = false;
  int _lastHapticStep = -1;
  double _dragStartAngle = 0.0;
  double _dragStartZoom = 1.0;

  List<double> get _presets {
    final candidates = [0.6, 1.0, 2.0, 3.0, 5.0];
    final valid = candidates
        .where((z) => z >= widget.minZoom - 0.05 && z <= widget.maxZoom + 0.05)
        .toList();
    if (valid.isEmpty) return [widget.minZoom, widget.maxZoom];
    return valid;
  }

  String _formatZoom(double z) {
    if ((z - z.roundToDouble()).abs() < 0.06) {
      return '${z.round()}×';
    }
    return z.toStringAsFixed(1).replaceAll('.', ',');
  }

  double _angleFromPoint(Offset localPos, Size size) {
    final center = Offset(size.width / 2, size.height + 115);
    return math.atan2(localPos.dx - center.dx, center.dy - localPos.dy);
  }

  void _startDrag(Offset localPos, Size size) {
    setState(() => _isExpanded = true);
    _dragStartAngle = _angleFromPoint(localPos, size);
    _dragStartZoom = widget.currentZoom;
  }

  void _updateDrag(Offset localPos, Size size) {
    final angle = _angleFromPoint(localPos, size);
    final delta = _dragStartAngle - angle;
    final logMin = math.log(widget.minZoom.clamp(0.4, 20.0));
    final logMax = math.log(widget.maxZoom.clamp(0.5, 30.0));
    final startLog = math.log(_dragStartZoom.clamp(widget.minZoom, widget.maxZoom));
    final nextZoom = math.exp((startLog + delta * 1.95).clamp(logMin, logMax));

    final step = (nextZoom * 3).round();
    if (step != _lastHapticStep) {
      HapticFeedback.selectionClick();
      _lastHapticStep = step;
    }
    widget.onZoomChanged(nextZoom);
  }

  void _endDrag() {
    Future.delayed(const Duration(milliseconds: 1100), () {
      if (mounted) setState(() => _isExpanded = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final presets = _presets;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Expandable Liquid Glass Semicircular Arc
        AnimatedOpacity(
          duration: const Duration(milliseconds: 220),
          opacity: _isExpanded ? 1.0 : 0.0,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            height: _isExpanded ? 108 : 0,
            width: double.infinity,
            child: _isExpanded
                ? LayoutBuilder(
                    builder: (context, constraints) {
                      final size = Size(constraints.maxWidth, 108);
                      return GestureDetector(
                        onPanStart: (d) => _startDrag(d.localPosition, size),
                        onPanUpdate: (d) => _updateDrag(d.localPosition, size),
                        onPanEnd: (_) => _endDrag(),
                        behavior: HitTestBehavior.opaque,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ClipRect(
                              child: BackdropFilter(
                                filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                                child: CustomPaint(
                                  size: size,
                                  painter: _ArcDialPainter(
                                    currentZoom: widget.currentZoom,
                                    minZoom: widget.minZoom,
                                    maxZoom: widget.maxZoom,
                                    presets: presets,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  )
                : const SizedBox.shrink(),
          ),
        ),

        // Compact Frosted Liquid Glass Pill Bar (like stock Realme / iPhone)
        GestureDetector(
          onHorizontalDragStart: (d) =>
              _startDrag(d.localPosition, const Size(320, 108)),
          onHorizontalDragUpdate: (d) =>
              _updateDrag(d.localPosition, const Size(320, 108)),
          onHorizontalDragEnd: (_) => _endDrag(),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.34),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.20),
                    width: 0.85,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: presets.map((z) {
                    final isActive =
                        (widget.currentZoom - z).abs() < (z < 1.5 ? 0.24 : 0.45);
                    return GestureDetector(
                      onTap: () {
                        HapticFeedback.lightImpact();
                        widget.onPresetSelected(z);
                        setState(() => _isExpanded = true);
                        Future.delayed(const Duration(milliseconds: 1400), () {
                          if (mounted) setState(() => _isExpanded = false);
                        });
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        width: isActive ? 42 : 34,
                        height: 32,
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isActive
                              ? Colors.black.withValues(alpha: 0.56)
                              : Colors.transparent,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          isActive
                              ? _formatZoom(widget.currentZoom)
                              : _formatZoom(z),
                          style: TextStyle(
                            color: isActive
                                ? const Color(0xFFFACC15)
                                : Colors.white.withValues(alpha: 0.88),
                            fontSize: isActive ? 11.5 : 11,
                            fontWeight:
                                isActive ? FontWeight.w800 : FontWeight.w600,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ArcDialPainter extends CustomPainter {
  final double currentZoom;
  final double minZoom;
  final double maxZoom;
  final List<double> presets;

  _ArcDialPainter({
    required this.currentZoom,
    required this.minZoom,
    required this.maxZoom,
    required this.presets,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height + 175);
    const radius = 250.0;

    // Semicircular frosted dark surface
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius - 26),
      -math.pi / 2 - 0.78,
      1.56,
      false,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.44)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 76,
    );

    // Subtle crisp glass rim
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius + 12),
      -math.pi / 2 - 0.78,
      1.56,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.20)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );

    final logMin = math.log(minZoom.clamp(0.4, 20.0));
    final logMax = math.log(maxZoom.clamp(0.5, 30.0));
    final currentLog = math.log(currentZoom.clamp(minZoom, maxZoom));
    final norm = ((currentLog - logMin) / (logMax - logMin)).clamp(0.0, 1.0);

    // Fine graduated ticks
    const totalTicks = 56;
    for (int i = 0; i <= totalTicks; i++) {
      final t = i / totalTicks;
      final angle = -math.pi / 2 + (t - norm) * 2.05;
      if ((angle + math.pi / 2).abs() > 0.72) continue;
      final isMajor = i % 7 == 0;
      final rIn = radius - (isMajor ? 14 : 6);
      final rOut = radius + 6;
      canvas.drawLine(
        Offset(center.dx + rIn * math.cos(angle), center.dy + rIn * math.sin(angle)),
        Offset(center.dx + rOut * math.cos(angle), center.dy + rOut * math.sin(angle)),
        Paint()
          ..color = isMajor ? Colors.white : Colors.white38
          ..strokeWidth = isMajor ? 1.5 : 0.9,
      );
    }

    // Center yellow needle
    const topAngle = -math.pi / 2;
    canvas.drawLine(
      Offset(center.dx + (radius - 16) * math.cos(topAngle),
          center.dy + (radius - 16) * math.sin(topAngle)),
      Offset(center.dx + (radius + 10) * math.cos(topAngle),
          center.dy + (radius + 10) * math.sin(topAngle)),
      Paint()
        ..color = const Color(0xFFFACC15)
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round,
    );

    // Equivalent focal length readout (26 mm @ 1x)
    final equivMm = (currentZoom * 26).round();
    final zoomTp = TextPainter(
      text: TextSpan(
        text: '${currentZoom.toStringAsFixed(1)}×',
        style: const TextStyle(
          color: Color(0xFFFACC15),
          fontSize: 13.5,
          fontWeight: FontWeight.w800,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    zoomTp.paint(canvas, Offset(size.width / 2 - zoomTp.width / 2, 48));

    final mmTp = TextPainter(
      text: TextSpan(
        text: '$equivMm mm',
        style: TextStyle(
          color: const Color(0xFFFACC15).withValues(alpha: 0.78),
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    mmTp.paint(canvas, Offset(size.width / 2 - mmTp.width / 2, 66));
  }

  @override
  bool shouldRepaint(covariant _ArcDialPainter oldDelegate) {
    return oldDelegate.currentZoom != currentZoom;
  }
}
