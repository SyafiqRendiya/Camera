import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const Color kZoomAccent = Color(0xFFFACC15);

/// Compact pill zoom selector (`0,6  1x  2  5  10`).
class CompactZoomPill extends StatelessWidget {
  final double currentZoom;
  final double minZoom;
  final double maxZoom;
  final ValueChanged<double> onZoomChanged;
  final VoidCallback onExpand;

  const CompactZoomPill({
    super.key,
    required this.currentZoom,
    required this.minZoom,
    required this.maxZoom,
    required this.onZoomChanged,
    required this.onExpand,
  });

  List<double> get _presets {
    final list = <double>[];
    if (minZoom <= 0.72) list.add(0.6);
    list.add(1.0);
    if (maxZoom >= 2.0) list.add(2.0);
    if (maxZoom >= 5.0) list.add(5.0);
    if (maxZoom >= 10.0) list.add(10.0);
    return list;
  }

  String _fmt(double z, bool active) {
    if (z < 0.95) return z.toStringAsFixed(1).replaceAll('.', ',');
    if (active && (z - 1.0).abs() < 0.1) return '1x';
    if ((z - z.round()).abs() < 0.1) return '${z.round()}${active ? 'x' : ''}';
    return '${z.toStringAsFixed(1).replaceAll('.', ',')}${active ? 'x' : ''}';
  }

  @override
  Widget build(BuildContext context) {
    final presets = _presets;
    return GestureDetector(
      onHorizontalDragStart: (_) {
        HapticFeedback.lightImpact();
        onExpand();
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        onExpand();
      },
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.46),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.24),
            width: 0.85,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: presets.map((p) {
            final active = (currentZoom - p).abs() < (p >= 5 ? 0.9 : 0.22);
            return GestureDetector(
              onTap: () {
                HapticFeedback.selectionClick();
                if (active && p == 1.0 && (currentZoom - 1.0).abs() > 0.08) {
                  onZoomChanged(1.0);
                } else if (active) {
                  onExpand();
                } else {
                  onZoomChanged(p);
                }
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: active ? Colors.white.withValues(alpha: 0.18) : Colors.transparent,
                ),
                child: Text(
                  active ? _fmt(currentZoom, true) : _fmt(p, false),
                  style: TextStyle(
                    fontSize: active ? 13 : 12,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    color: active ? kZoomAccent : Colors.white.withValues(alpha: 0.90),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }
}

/// Realme/iPhone-style ultra-light zoom wheel:
/// THICK ticks appear ONLY at integer zooms (1x, 2x, 3x, 4x, 5x, ...),
/// thin short ticks for decimals in between!
class ArcZoomDome extends StatefulWidget {
  final double currentZoom;
  final double minZoom;
  final double maxZoom;
  final ValueChanged<double> onZoomChanged;
  final VoidCallback onClose;

  const ArcZoomDome({
    super.key,
    required this.currentZoom,
    required this.minZoom,
    required this.maxZoom,
    required this.onZoomChanged,
    required this.onClose,
  });

  @override
  State<ArcZoomDome> createState() => _ArcZoomDomeState();
}

class _ArcZoomDomeState extends State<ArcZoomDome> {
  int _lastTick = -1;

  double _zoomToFrac(double zoom) {
    final minZ = widget.minZoom.clamp(0.5, 1.0);
    final maxZ = math.max(widget.maxZoom, 2.0).clamp(2.0, 12.0);
    return ((math.log(zoom.clamp(minZ, maxZ)) - math.log(minZ)) /
            (math.log(maxZ) - math.log(minZ)))
        .clamp(0.0, 1.0);
  }

  double _fracToZoom(double frac) {
    final minZ = widget.minZoom.clamp(0.5, 1.0);
    final maxZ = math.max(widget.maxZoom, 2.0).clamp(2.0, 12.0);
    return math.exp(math.log(minZ) + frac.clamp(0.0, 1.0) * (math.log(maxZ) - math.log(minZ)));
  }

  String _fmt(double z) {
    if (z < 0.95) return '${z.toStringAsFixed(1).replaceAll('.', ',')}×';
    if ((z - z.round()).abs() < 0.08) return '${z.round()}×';
    return '${z.toStringAsFixed(1).replaceAll('.', ',')}×';
  }

  void _handleDrag(DragUpdateDetails d, double width) {
    final deltaFrac = -d.delta.dx / (width * 0.72);
    final nextFrac = (_zoomToFrac(widget.currentZoom) + deltaFrac).clamp(0.0, 1.0);
    final nextZoom = _fracToZoom(nextFrac);
    final tick = (nextZoom * 5).round();
    if (tick != _lastTick) {
      _lastTick = tick;
      HapticFeedback.selectionClick();
    }
    widget.onZoomChanged(nextZoom);
  }

  @override
  Widget build(BuildContext context) {
    final minZ = widget.minZoom.clamp(0.5, 1.0);
    final maxZ = math.max(widget.maxZoom, 2.0).clamp(2.0, 12.0);
    final labelInts = <double>[
      if (minZ <= 0.72) 0.6,
      1.0,
      if (maxZ >= 2.0) 2.0,
      if (maxZ >= 5.0) 5.0,
      if (maxZ >= 10.0) 10.0,
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final radius = w * 0.68;
        const topOffset = 10.0;
        final center = Offset(w / 2, radius + topOffset);
        const height = 148.0;
        final currentFrac = _zoomToFrac(widget.currentZoom);

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragUpdate: (d) => _handleDrag(d, w),
          onTapUp: (d) {
            if (d.localPosition.dy < 24) widget.onClose();
          },
          child: SizedBox(
            width: w,
            height: height,
            child: Stack(
              children: [
                CustomPaint(
                  size: Size(w, height),
                  painter: _IntegerArcPainter(
                    center: center,
                    radius: radius,
                    minZoom: minZ,
                    maxZoom: maxZ,
                    currentFrac: currentFrac,
                  ),
                ),
                ...labelInts.map((z) {
                  if ((widget.currentZoom - z).abs() < 0.16) return const SizedBox.shrink();
                  final zFrac = _zoomToFrac(z);
                  final angle = -math.pi / 2 + (zFrac - currentFrac) * 0.62 * math.pi;
                  if (angle < -math.pi * 0.78 || angle > -math.pi * 0.22) {
                    return const SizedBox.shrink();
                  }
                  final labelR = radius - 38;
                  final x = center.dx + math.cos(angle) * labelR;
                  final y = center.dy + math.sin(angle) * labelR;
                  final txt = z < 0.95 ? '0,6' : '${z.round()}';
                  return Positioned(
                    left: x - 18,
                    top: y - 12,
                    child: Transform.rotate(
                      angle: angle + math.pi / 2,
                      child: GestureDetector(
                        onTap: () {
                          HapticFeedback.lightImpact();
                          widget.onZoomChanged(z);
                        },
                        child: SizedBox(
                          width: 36,
                          height: 24,
                          child: Center(
                            child: Text(
                              txt,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }),
                Positioned(
                  top: topOffset + 34,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: GestureDetector(
                      onTap: widget.onClose,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _fmt(widget.currentZoom),
                            style: const TextStyle(
                              color: kZoomAccent,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            '${(26 * widget.currentZoom).round()} mm',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.72),
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _IntegerArcPainter extends CustomPainter {
  final Offset center;
  final double radius;
  final double minZoom;
  final double maxZoom;
  final double currentFrac;

  _IntegerArcPainter({
    required this.center,
    required this.radius,
    required this.minZoom,
    required this.maxZoom,
    required this.currentFrac,
  });

  double _zToF(double z) =>
      ((math.log(z.clamp(minZoom, maxZoom)) - math.log(minZoom)) /
              (math.log(maxZoom) - math.log(minZoom)))
          .clamp(0.0, 1.0);

  @override
  void paint(Canvas canvas, Size size) {
    final fillPath = Path()
      ..addArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi * 0.82,
        math.pi * 0.64,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(fillPath, Paint()..color = Colors.black.withValues(alpha: 0.42));

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi * 0.80,
      math.pi * 0.60,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    // Draw subtle decimal ticks every 0.2x from minZ..maxZ
    final decimalPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.28)
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;
    for (double z = 0.6; z <= maxZoom; z += 0.2) {
      if (z < minZoom) continue;
      final isInt = (z - z.round()).abs() < 0.05;
      if (isInt) continue; // integer ticks drawn thick below!
      final f = _zToF(z);
      final angle = -math.pi / 2 + (f - currentFrac) * 0.62 * math.pi;
      if (angle < -math.pi * 0.78 || angle > -math.pi * 0.22) continue;
      final p1 = Offset(center.dx + math.cos(angle) * (radius - 9), center.dy + math.sin(angle) * (radius - 9));
      final p2 = Offset(center.dx + math.cos(angle) * (radius - 2), center.dy + math.sin(angle) * (radius - 2));
      canvas.drawLine(p1, p2, decimalPaint);
    }

    // Draw THICK long ticks ONLY at integer zooms (1x, 2x, 3x, 4x, 5x, ...)
    final intPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.94)
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (int zi = 1; zi <= maxZoom.floor(); zi++) {
      final f = _zToF(zi.toDouble());
      final angle = -math.pi / 2 + (f - currentFrac) * 0.62 * math.pi;
      if (angle < -math.pi * 0.78 || angle > -math.pi * 0.22) continue;
      final p1 = Offset(center.dx + math.cos(angle) * (radius - 20), center.dy + math.sin(angle) * (radius - 20));
      final p2 = Offset(center.dx + math.cos(angle) * (radius - 1), center.dy + math.sin(angle) * (radius - 1));
      canvas.drawLine(p1, p2, intPaint);
    }

    // Center active indicator
    canvas.drawLine(
      Offset(center.dx, center.dy - radius - 2),
      Offset(center.dx, center.dy - radius + 24),
      Paint()
        ..color = kZoomAccent
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _IntegerArcPainter oldDelegate) =>
      oldDelegate.currentFrac != currentFrac || oldDelegate.radius != radius;
}
