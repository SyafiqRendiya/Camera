import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const Color kLimeAccent = Color(0xFFCCFF00);

/// Compact pill zoom selector (`0,6  1x  2  5  10  20`) matching mockup 1/2/4.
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
    if (maxZoom >= 20.0) list.add(20.0);
    return list;
  }

  String _fmt(double z, bool active) {
    if (z < 0.95) return z.toStringAsFixed(1).replaceAll('.', ',');
    if (active && z == 1.0) return '1x';
    if ((z - z.round()).abs() < 0.08) return '${z.round()}${active ? 'x' : ''}';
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
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.42),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.22),
                width: 0.75,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: presets.map((p) {
                final active = (currentZoom - p).abs() < (p >= 5 ? 0.8 : 0.2);
                return GestureDetector(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    if (active) {
                      onExpand();
                    } else {
                      onZoomChanged(p);
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    child: Text(
                      active ? _fmt(currentZoom, true) : _fmt(p, false),
                      style: TextStyle(
                        fontSize: active ? 12.5 : 11.5,
                        fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                        color: active
                            ? kLimeAccent
                            : Colors.white.withValues(alpha: 0.90),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ),
    );
  }
}

/// Full translucent dome rising from the bottom edge behind the mode pill & shutter,
/// matching the user's mockup `HDR.jpg`!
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
    if (widget.maxZoom >= 20.0) base.add(20.0);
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
    if (z < 0.95) return z.toStringAsFixed(1).replaceAll('.', ',');
    if ((z - z.round()).abs() < 0.08) return '${z.round()}x';
    return '${z.toStringAsFixed(1).replaceAll('.', ',')}x';
  }

  void _handleDrag(DragUpdateDetails d, double width) {
    final deltaFrac = -d.delta.dx / (width * 1.15);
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
        final h = math.min(w * 0.86, 330.0);
        final currentFrac = _zoomToFrac(widget.currentZoom);
        final presets = _presets;

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragUpdate: (d) => _handleDrag(d, w),
          onTapUp: (d) {
            if (d.localPosition.dy < 26) widget.onClose();
          },
          child: SizedBox(
            width: w,
            height: h,
            child: ClipPath(
              clipper: _BottomDomeClipper(),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  width: w,
                  height: h,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.44),
                        Colors.black.withValues(alpha: 0.72),
                      ],
                    ),
                  ),
                  child: Stack(
                    children: [
                      CustomPaint(
                        size: Size(w, h),
                        painter: _DomeTicksPainter(
                          currentFrac: currentFrac,
                          presetFracs: presets.map(_zoomToFrac).toList(),
                        ),
                      ),
                      ..._buildCurvedLabels(w, h, currentFrac, presets),
                      Positioned(
                        top: 34,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: GestureDetector(
                            onTap: widget.onClose,
                            child: Text(
                              _fmt(widget.currentZoom),
                              style: const TextStyle(
                                color: kLimeAccent,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildCurvedLabels(
    double w,
    double h,
    double currentFrac,
    List<double> presets,
  ) {
    final radius = w * 0.62;
    final center = Offset(w / 2, radius + 6);
    const sweepPerFull = 0.62;
    final items = <Widget>[];

    for (final p in presets) {
      if ((widget.currentZoom - p).abs() < 0.14) continue;
      final pf = _zoomToFrac(p);
      final delta = pf - currentFrac;
      final angle = -math.pi / 2 + delta * sweepPerFull * math.pi;
      if (angle < -math.pi * 0.80 || angle > -math.pi * 0.20) continue;

      final labelR = radius - 38;
      final x = center.dx + math.cos(angle) * labelR;
      final y = center.dy + math.sin(angle) * labelR;
      final txt = p < 0.95
          ? p.toStringAsFixed(1).replaceAll('.', ',')
          : '${p.round()}';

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
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.90),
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

class _BottomDomeClipper extends CustomClipper<Path> {
  @override
  Path getClip(Size size) {
    final path = Path();
    path.moveTo(0, size.height);
    path.lineTo(0, size.height * 0.44);
    path.quadraticBezierTo(size.width / 2, -size.height * 0.44, size.width, size.height * 0.44);
    path.lineTo(size.width, size.height);
    path.close();
    return path;
  }

  @override
  bool shouldReclip(covariant CustomClipper<Path> oldClipper) => false;
}

class _DomeTicksPainter extends CustomPainter {
  final double currentFrac;
  final List<double> presetFracs;

  _DomeTicksPainter({
    required this.currentFrac,
    required this.presetFracs,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.width * 0.62;
    final center = Offset(size.width / 2, radius + 6);
    const sweepPerFull = 0.62;

    const total = 36;
    for (int i = 0; i <= total; i++) {
      final f = i / total;
      final delta = f - currentFrac;
      final angle = -math.pi / 2 + delta * sweepPerFull * math.pi;
      if (angle < -math.pi * 0.78 || angle > -math.pi * 0.22) continue;

      final isMajor = i % 6 == 0 || presetFracs.any((pf) => (pf - f).abs() < 0.02);
      if (isMajor) {
        final innerR = radius - 26;
        final outerR = radius - 10;
        final p1 = Offset(center.dx + math.cos(angle) * innerR, center.dy + math.sin(angle) * innerR);
        final p2 = Offset(center.dx + math.cos(angle) * outerR, center.dy + math.sin(angle) * outerR);
        canvas.drawLine(
          p1,
          p2,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.90)
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round,
        );
      } else {
        final dotR = radius - 18;
        final pt = Offset(center.dx + math.cos(angle) * dotR, center.dy + math.sin(angle) * dotR);
        canvas.drawCircle(
          pt,
          2.6,
          Paint()..color = Colors.white.withValues(alpha: 0.80),
        );
      }
    }

    // Active center lime-yellow tick
    canvas.drawLine(
      Offset(size.width / 2, 10),
      Offset(size.width / 2, 30),
      Paint()
        ..color = kLimeAccent
        ..strokeWidth = 2.6
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _DomeTicksPainter oldDelegate) =>
      oldDelegate.currentFrac != currentFrac;
}
