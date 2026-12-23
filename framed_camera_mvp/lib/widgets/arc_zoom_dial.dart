import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const Color kZoomAccent = Color(0xFFFACC15);

/// Compact pill zoom selector (`0,6  1x  2  5  10`) — pure flat glass, no gradients.
/// Tapping `1x` always jumps back to 1.0x! Long-press / swipe opens the arc wheel.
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

/// Ultra-light Realme/iPhone-style smooth circular arc dial (`image_16c77a.jpg`).
/// NO heavy BackdropFilter inside drag rebuilds, NO gradients, pure silky 120Hz feel!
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

  List<double> get _presets {
    final base = <double>[];
    if (widget.minZoom <= 0.72) base.add(0.6);
    base.add(1.0);
    if (widget.maxZoom >= 2.0) base.add(2.0);
    if (widget.maxZoom >= 5.0) base.add(5.0);
    if (widget.maxZoom >= 10.0) base.add(10.0);
    return base;
  }

  double _zoomToFrac(double zoom) {
    final minZ = widget.minZoom.clamp(0.5, 1.0);
    final maxZ = math.max(widget.maxZoom, 2.0).clamp(2.0, 20.0);
    final logMin = math.log(minZ);
    final logMax = math.log(maxZ);
    return ((math.log(zoom.clamp(minZ, maxZ)) - logMin) / (logMax - logMin))
        .clamp(0.0, 1.0);
  }

  double _fracToZoom(double frac) {
    final minZ = widget.minZoom.clamp(0.5, 1.0);
    final maxZ = math.max(widget.maxZoom, 2.0).clamp(2.0, 20.0);
    final logMin = math.log(minZ);
    final logMax = math.log(maxZ);
    return math.exp(logMin + frac.clamp(0.0, 1.0) * (logMax - logMin));
  }

  String _fmt(double z) {
    if (z < 0.95) return '${z.toStringAsFixed(1).replaceAll('.', ',')}×';
    if ((z - z.round()).abs() < 0.08) return '${z.round()}×';
    return '${z.toStringAsFixed(1).replaceAll('.', ',')}×';
  }

  void _handleDrag(DragUpdateDetails d, double width) {
    // Super light & responsive horizontal drag
    final deltaFrac = -d.delta.dx / (width * 0.85);
    final nextFrac = (_zoomToFrac(widget.currentZoom) + deltaFrac).clamp(0.0, 1.0);
    final nextZoom = _fracToZoom(nextFrac);
    final tick = (nextFrac * 44).round();
    if (tick != _lastTick) {
      _lastTick = tick;
      HapticFeedback.selectionClick();
    }
    widget.onZoomChanged(nextZoom);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final radius = w * 0.62;
        const topOffset = 8.0;
        final center = Offset(w / 2, radius + topOffset);
        const height = 148.0;
        final currentFrac = _zoomToFrac(widget.currentZoom);
        final presets = _presets;

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragUpdate: (d) => _handleDrag(d, w),
          onTapUp: (d) {
            if (d.localPosition.dy < 22) widget.onClose();
          },
          child: SizedBox(
            width: w,
            height: height,
            child: Stack(
              children: [
                CustomPaint(
                  size: Size(w, height),
                  painter: _LightArcPainter(
                    center: center,
                    radius: radius,
                    currentFrac: currentFrac,
                    presetFracs: presets.map(_zoomToFrac).toList(),
                  ),
                ),
                ..._buildLabels(center, radius, currentFrac, presets),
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

  List<Widget> _buildLabels(
    Offset center,
    double radius,
    double currentFrac,
    List<double> presets,
  ) {
    const sweepPerFull = 0.56;
    final items = <Widget>[];
    for (final p in presets) {
      if ((widget.currentZoom - p).abs() < 0.14) continue;
      final pf = _zoomToFrac(p);
      final delta = pf - currentFrac;
      final angle = -math.pi / 2 + delta * sweepPerFull * math.pi;
      if (angle < -math.pi * 0.78 || angle > -math.pi * 0.22) continue;

      final labelR = radius - 38;
      final x = center.dx + math.cos(angle) * labelR;
      final y = center.dy + math.sin(angle) * labelR;
      final txt = p < 0.95 ? p.toStringAsFixed(1).replaceAll('.', ',') : '${p.round()}';

      items.add(
        Positioned(
          left: x - 18,
          top: y - 12,
          child: Transform.rotate(
            angle: angle + math.pi / 2,
            child: GestureDetector(
              onTap: () {
                HapticFeedback.lightImpact();
                widget.onZoomChanged(p);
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
        ),
      );
    }
    return items;
  }
}

class _LightArcPainter extends CustomPainter {
  final Offset center;
  final double radius;
  final double currentFrac;
  final List<double> presetFracs;

  _LightArcPainter({
    required this.center,
    required this.radius,
    required this.currentFrac,
    required this.presetFracs,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const sweepPerFull = 0.56;

    // Flat semi-transparent arc backing (zero gradient, zero lag!)
    final fillPath = Path()
      ..addArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi * 0.82,
        math.pi * 0.64,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fillPath,
      Paint()..color = Colors.black.withValues(alpha: 0.42),
    );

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

    const total = 48;
    for (int i = 0; i <= total; i++) {
      final f = i / total;
      final delta = f - currentFrac;
      final angle = -math.pi / 2 + delta * sweepPerFull * math.pi;
      if (angle < -math.pi * 0.78 || angle > -math.pi * 0.22) continue;

      final isMajor = i % 6 == 0 || presetFracs.any((pf) => (pf - f).abs() < 0.018);
      final innerR = radius - (isMajor ? 18.0 : 10.0);
      final outerR = radius - 1.5;

      canvas.drawLine(
        Offset(center.dx + math.cos(angle) * innerR, center.dy + math.sin(angle) * innerR),
        Offset(center.dx + math.cos(angle) * outerR, center.dy + math.sin(angle) * outerR),
        Paint()
          ..color = Colors.white.withValues(alpha: isMajor ? 0.90 : 0.36)
          ..strokeWidth = isMajor ? 1.8 : 1.0
          ..strokeCap = StrokeCap.round,
      );
    }

    canvas.drawLine(
      Offset(center.dx, center.dy - radius - 2),
      Offset(center.dx, center.dy - radius + 24),
      Paint()
        ..color = kZoomAccent
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _LightArcPainter oldDelegate) =>
      oldDelegate.currentFrac != currentFrac || oldDelegate.radius != radius;
}
