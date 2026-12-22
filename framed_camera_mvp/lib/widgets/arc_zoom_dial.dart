import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ArcZoomDial extends StatefulWidget {
  final double currentZoom;
  final double minZoom;
  final double maxZoom;
  final bool expanded;
  final ValueChanged<double> onZoomChanged;
  final ValueChanged<bool> onExpandedChanged;

  const ArcZoomDial({
    super.key,
    required this.currentZoom,
    required this.minZoom,
    required this.maxZoom,
    required this.expanded,
    required this.onZoomChanged,
    required this.onExpandedChanged,
  });

  @override
  State<ArcZoomDial> createState() => _ArcZoomDialState();
}

class _ArcZoomDialState extends State<ArcZoomDial> {
  int _lastTickIndex = -1;

  List<double> get _presets {
    final base = <double>[];
    if (widget.minZoom <= 0.72) base.add(0.6);
    base.add(1.0);
    if (widget.maxZoom >= 2.0) base.add(2.0);
    if (widget.maxZoom >= 3.0) base.add(3.0);
    if (widget.maxZoom >= 5.0) base.add(5.0);
    return base;
  }

  List<double> get _compactPresets {
    final base = <double>[];
    if (widget.minZoom <= 0.72) base.add(0.6);
    base.add(1.0);
    if (widget.maxZoom >= 2.0) base.add(2.0);
    return base;
  }

  double _zoomToFrac(double zoom) {
    final minZ = widget.minZoom.clamp(0.5, 1.0);
    final maxZ = math.max(widget.maxZoom, 2.0).clamp(2.0, 12.0);
    final logMin = math.log(minZ);
    final logMax = math.log(maxZ);
    return ((math.log(zoom.clamp(minZ, maxZ)) - logMin) / (logMax - logMin))
        .clamp(0.0, 1.0);
  }

  double _fracToZoom(double frac) {
    final minZ = widget.minZoom.clamp(0.5, 1.0);
    final maxZ = math.max(widget.maxZoom, 2.0).clamp(2.0, 12.0);
    final logMin = math.log(minZ);
    final logMax = math.log(maxZ);
    return math.exp(logMin + frac.clamp(0.0, 1.0) * (logMax - logMin));
  }

  String _formatZoom(double z) {
    if (z < 0.95) return z.toStringAsFixed(1).replaceAll('.', ',');
    if ((z - z.round()).abs() < 0.08) return '${z.round()}';
    return z.toStringAsFixed(1).replaceAll('.', ',');
  }

  String _formatFocalMm(double z) {
    final mm = (26.0 * z).round();
    return '$mm mm';
  }

  void _handleDragUpdate(DragUpdateDetails d, Size size) {
    final dx = d.delta.dx;
    final sensitivity = -dx / (size.width * 1.15);
    final newFrac = (_zoomToFrac(widget.currentZoom) + sensitivity).clamp(0.0, 1.0);
    final nextZoom = _fracToZoom(newFrac);

    final tickIdx = (newFrac * 44).round();
    if (tickIdx != _lastTickIndex) {
      _lastTickIndex = tickIdx;
      HapticFeedback.selectionClick();
    }
    widget.onZoomChanged(nextZoom);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedCrossFade(
      duration: const Duration(milliseconds: 220),
      firstCurve: Curves.easeOutCubic,
      secondCurve: Curves.easeOutCubic,
      crossFadeState:
          widget.expanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
      firstChild: _buildCompactPill(),
      secondChild: _buildExpandedArc(),
    );
  }

  Widget _buildCompactPill() {
    final list = _compactPresets;
    return GestureDetector(
      onHorizontalDragStart: (_) => widget.onExpandedChanged(true),
      onLongPress: () {
        HapticFeedback.mediumImpact();
        widget.onExpandedChanged(true);
      },
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.34),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.22),
                  width: 0.85,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: list.map((p) {
                  final active = (widget.currentZoom - p).abs() < 0.16;
                  return GestureDetector(
                    onTap: () {
                      HapticFeedback.lightImpact();
                      if (active) {
                        widget.onExpandedChanged(true);
                      } else {
                        widget.onZoomChanged(p);
                      }
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      width: 38,
                      height: 32,
                      alignment: Alignment.center,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: active
                            ? Colors.white.withValues(alpha: 0.24)
                            : Colors.transparent,
                      ),
                      child: Text(
                        active ? '${_formatZoom(widget.currentZoom)}×' : _formatZoom(p),
                        style: TextStyle(
                          fontSize: active ? 11.5 : 11,
                          fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                          color: active ? const Color(0xFFFACC15) : Colors.white.withValues(alpha: 0.85),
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
    );
  }

  Widget _buildExpandedArc() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        const h = 112.0;
        final size = Size(w, h);
        final currentFrac = _zoomToFrac(widget.currentZoom);
        final presets = _presets;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (d) => _handleDragUpdate(d, size),
          onTapUp: (d) {
            if (d.localPosition.dy < 28) {
              widget.onExpandedChanged(false);
            }
          },
          child: SizedBox(
            width: w,
            height: h,
            child: ClipPath(
              clipper: _SemicircleArcClipper(),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                child: Container(
                  width: w,
                  height: h,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.26),
                        Colors.black.withValues(alpha: 0.56),
                      ],
                    ),
                  ),
                  child: Stack(
                    alignment: Alignment.bottomCenter,
                    children: [
                      CustomPaint(
                        size: size,
                        painter: _ArcTicksPainter(
                          currentFrac: currentFrac,
                          presetFracs: presets.map(_zoomToFrac).toList(),
                        ),
                      ),
                      ..._buildCurvedPresetButtons(w, h, currentFrac, presets),
                      Positioned(
                        bottom: 18,
                        child: GestureDetector(
                          onTap: () => widget.onExpandedChanged(false),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${_formatZoom(widget.currentZoom)}×',
                                style: const TextStyle(
                                  color: Color(0xFFFACC15),
                                  fontSize: 15,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.2,
                                ),
                              ),
                              Text(
                                _formatFocalMm(widget.currentZoom),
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

  List<Widget> _buildCurvedPresetButtons(
    double w,
    double h,
    double currentFrac,
    List<double> presets,
  ) {
    final center = Offset(w / 2, h + w * 0.56);
    final radius = w * 0.62;
    const sweepPerFull = 0.62;
    final widgets = <Widget>[];

    for (final p in presets) {
      final pFrac = _zoomToFrac(p);
      final delta = pFrac - currentFrac;
      final angle = -math.pi / 2 + delta * sweepPerFull * math.pi;
      if (angle < -math.pi * 0.80 || angle > -math.pi * 0.20) continue;

      final labelR = radius - 34;
      final px = center.dx + math.cos(angle) * labelR;
      final py = center.dy + math.sin(angle) * labelR;
      final active = (widget.currentZoom - p).abs() < 0.16;

      widgets.add(
        Positioned(
          left: px - 20,
          top: py - 14,
          child: Transform.rotate(
            angle: angle + math.pi / 2,
            child: GestureDetector(
              onTap: () {
                HapticFeedback.lightImpact();
                widget.onZoomChanged(p);
              },
              child: Container(
                width: 40,
                height: 28,
                alignment: Alignment.center,
                child: Text(
                  p == 1.0 ? '1×' : _formatZoom(p),
                  style: TextStyle(
                    fontSize: active ? 13 : 11.5,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    color: active
                        ? const Color(0xFFFACC15)
                        : Colors.white.withValues(alpha: 0.82),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return widgets;
  }
}

class _SemicircleArcClipper extends CustomClipper<Path> {
  @override
  Path getClip(Size size) {
    final path = Path();
    path.moveTo(0, size.height);
    path.lineTo(0, size.height * 0.72);
    path.quadraticBezierTo(size.width / 2, -size.height * 0.56, size.width, size.height * 0.72);
    path.lineTo(size.width, size.height);
    path.close();
    return path;
  }

  @override
  bool shouldReclip(covariant CustomClipper<Path> oldClipper) => false;
}

class _ArcTicksPainter extends CustomPainter {
  final double currentFrac;
  final List<double> presetFracs;

  _ArcTicksPainter({
    required this.currentFrac,
    required this.presetFracs,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height + size.width * 0.56);
    final radius = size.width * 0.62;
    const sweepPerFull = 0.62;

    final rimPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.24)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi * 0.78,
      math.pi * 0.56,
      false,
      rimPaint,
    );

    const totalTicks = 48;
    for (int i = 0; i <= totalTicks; i++) {
      final f = i / totalTicks;
      final delta = f - currentFrac;
      final angle = -math.pi / 2 + delta * sweepPerFull * math.pi;
      if (angle < -math.pi * 0.78 || angle > -math.pi * 0.22) continue;

      final isMajor = i % 6 == 0;
      final isNearPreset = presetFracs.any((pf) => (pf - f).abs() < 0.018);
      final innerR = radius - (isMajor || isNearPreset ? 15.0 : 8.5);
      final outerR = radius - 1.5;

      final p1 = Offset(center.dx + math.cos(angle) * innerR, center.dy + math.sin(angle) * innerR);
      final p2 = Offset(center.dx + math.cos(angle) * outerR, center.dy + math.sin(angle) * outerR);

      final paint = Paint()
        ..color = isNearPreset
            ? Colors.white.withValues(alpha: 0.90)
            : Colors.white.withValues(alpha: isMajor ? 0.62 : 0.30)
        ..strokeWidth = isMajor || isNearPreset ? 1.6 : 1.0
        ..strokeCap = StrokeCap.round;

      canvas.drawLine(p1, p2, paint);
    }

    final indicatorPaint = Paint()
      ..color = const Color(0xFFFACC15)
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(size.width / 2, center.dy - radius - 3),
      Offset(size.width / 2, center.dy - radius + 21),
      indicatorPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _ArcTicksPainter oldDelegate) =>
      oldDelegate.currentFrac != currentFrac;
}
