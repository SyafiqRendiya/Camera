import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Premium semicircular Arc Zoom Dial inspired by iPhone, OPPO Find, Vivo X & Xiaomi Ultra.
/// Expands smoothly into a curved tick-mark arc when interacted with.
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

class _ArcZoomDialState extends State<ArcZoomDial>
    with SingleTickerProviderStateMixin {
  bool _isExpanded = false;
  int _lastHapticStep = -1;
  double _dragStartAngle = 0.0;
  double _dragStartZoom = 1.0;

  List<double> get _presets {
    final candidates = [0.5, 1.0, 2.0, 3.0, 5.0, 10.0];
    final valid = candidates
        .where((z) => z >= widget.minZoom - 0.02 && z <= widget.maxZoom + 0.02)
        .toList();
    if (valid.isEmpty) return [widget.minZoom, widget.maxZoom];
    return valid;
  }

  String _formatZoom(double z) {
    if ((z - z.roundToDouble()).abs() < 0.05) {
      return '${z.round()}×';
    }
    return '${z.toStringAsFixed(1)}×';
  }

  double _angleToZoom(Offset localPos, Size size) {
    final center = Offset(size.width / 2, size.height + 70);
    final dx = localPos.dx - center.dx;
    final dy = center.dy - localPos.dy;
    final angle = math.atan2(dx, dy); // 0 at top center, - left, + right
    return angle;
  }

  void _handleDragStart(DragStartDetails details, Size size) {
    setState(() => _isExpanded = true);
    _dragStartAngle = _angleToZoom(details.localPosition, size);
    _dragStartZoom = widget.currentZoom;
  }

  void _handleDragUpdate(DragUpdateDetails details, Size size) {
    final currentAngle = _angleToZoom(details.localPosition, size);
    final deltaAngle = _dragStartAngle - currentAngle; // swipe left -> zoom in
    // Exponential zoom mapping feels much more natural across 0.5x..10x
    final logMin = math.log(widget.minZoom.clamp(0.4, 20.0));
    final logMax = math.log(widget.maxZoom.clamp(0.5, 30.0));
    final startLog = math.log(_dragStartZoom.clamp(widget.minZoom, widget.maxZoom));
    final nextLog = (startLog + deltaAngle * 1.9).clamp(logMin, logMax);
    final nextZoom = math.exp(nextLog);

    final hapticStep = (nextZoom * 2).round();
    if (hapticStep != _lastHapticStep) {
      HapticFeedback.selectionClick();
      _lastHapticStep = hapticStep;
    }

    widget.onZoomChanged(nextZoom);
  }

  void _handleDragEnd(DragEndDetails details) {
    Future.delayed(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _isExpanded = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final presets = _presets;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Expandable curved arc dial
        AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          height: _isExpanded ? 78 : 0,
          width: double.infinity,
          child: _isExpanded
              ? LayoutBuilder(
                  builder: (context, constraints) {
                    final size = Size(constraints.maxWidth, 78);
                    return GestureDetector(
                      onPanStart: (d) => _handleDragStart(d, size),
                      onPanUpdate: (d) => _handleDragUpdate(d, size),
                      onPanEnd: _handleDragEnd,
                      behavior: HitTestBehavior.opaque,
                      child: CustomPaint(
                        size: size,
                        painter: _ArcZoomPainter(
                          currentZoom: widget.currentZoom,
                          minZoom: widget.minZoom,
                          maxZoom: widget.maxZoom,
                        ),
                      ),
                    );
                  },
                )
              : const SizedBox.shrink(),
        ),

        // Dynamic preset pill bar (tap preset or drag horizontally to open arc)
        GestureDetector(
          onHorizontalDragStart: (d) {
            setState(() => _isExpanded = true);
            _dragStartAngle = _angleToZoom(d.localPosition, const Size(320, 78));
            _dragStartZoom = widget.currentZoom;
          },
          onHorizontalDragUpdate: (d) {
            _handleDragUpdate(d, const Size(320, 78));
          },
          onHorizontalDragEnd: _handleDragEnd,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.48),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: Colors.white12),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: presets.map((z) {
                final isNear = (widget.currentZoom - z).abs() < (z < 1.5 ? 0.25 : 0.45);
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
                    width: isNear ? 44 : 36,
                    height: 32,
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isNear
                          ? const Color(0xFFFACC15).withValues(alpha: 0.18)
                          : Colors.transparent,
                      border: isNear
                          ? Border.all(color: const Color(0xFFFACC15), width: 1.2)
                          : null,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      isNear ? _formatZoom(widget.currentZoom) : _formatZoom(z),
                      style: TextStyle(
                        color: isNear ? const Color(0xFFFACC15) : Colors.white70,
                        fontSize: isNear ? 11.5 : 11,
                        fontWeight: isNear ? FontWeight.w800 : FontWeight.w600,
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ],
    );
  }
}

class _ArcZoomPainter extends CustomPainter {
  final double currentZoom;
  final double minZoom;
  final double maxZoom;

  _ArcZoomPainter({
    required this.currentZoom,
    required this.minZoom,
    required this.maxZoom,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height + 155);
    const radius = 212.0;

    // Soft curved background arc band
    final bgPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.56)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 54;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius - 14),
      -math.pi / 2 - 0.72,
      1.44,
      false,
      bgPaint,
    );

    // Fine rim stroke
    final rimPaint = Paint()
      ..color = Colors.white24
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius + 13),
      -math.pi / 2 - 0.72,
      1.44,
      false,
      rimPaint,
    );

    final logMin = math.log(minZoom.clamp(0.4, 20.0));
    final logMax = math.log(maxZoom.clamp(0.5, 30.0));
    final currentLog = math.log(currentZoom.clamp(minZoom, maxZoom));
    final norm = ((currentLog - logMin) / (logMax - logMin)).clamp(0.0, 1.0);

    // Graduated tick marks along the semicircular arc
    const totalTicks = 44;
    for (int i = 0; i <= totalTicks; i++) {
      final t = i / totalTicks;
      final angle = -math.pi / 2 + (t - norm) * 1.9;
      if ((angle + math.pi / 2).abs() > 0.68) continue;

      final isMajor = i % 8 == 0;
      final innerR = radius - (isMajor ? 14 : 7);
      final outerR = radius + 4;
      final p1 = Offset(
        center.dx + innerR * math.cos(angle),
        center.dy + innerR * math.sin(angle),
      );
      final p2 = Offset(
        center.dx + outerR * math.cos(angle),
        center.dy + outerR * math.sin(angle),
      );

      final paint = Paint()
        ..color = isMajor ? Colors.white : Colors.white54
        ..strokeWidth = isMajor ? 1.8 : 1.0;
      canvas.drawLine(p1, p2, paint);
    }

    // Center active indicator needle (amber yellow)
    const needleAngle = -math.pi / 2;
    final n1 = Offset(
      center.dx + (radius - 20) * math.cos(needleAngle),
      center.dy + (radius - 20) * math.sin(needleAngle),
    );
    final n2 = Offset(
      center.dx + (radius + 10) * math.cos(needleAngle),
      center.dy + (radius + 10) * math.sin(needleAngle),
    );
    canvas.drawLine(
      n1,
      n2,
      Paint()
        ..color = const Color(0xFFFACC15)
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round,
    );

    // Crisp live zoom readout above the needle
    final tp = TextPainter(
      text: TextSpan(
        text: '${currentZoom.toStringAsFixed(1)}×',
        style: const TextStyle(
          color: Color(0xFFFACC15),
          fontSize: 13.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(size.width / 2 - tp.width / 2, 10));
  }

  @override
  bool shouldRepaint(covariant _ArcZoomPainter oldDelegate) {
    return oldDelegate.currentZoom != currentZoom ||
        oldDelegate.minZoom != minZoom ||
        oldDelegate.maxZoom != maxZoom;
  }
}
