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
                duration: const Duration(milliseconds: 140),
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

/// Zero-latency iPhone/Realme-style arc zoom wheel:
/// - Tracks finger 1:1 locally (no lag waiting for hardware zoom callback!)
/// - Smooth inertia fling when released
/// - Seamless bottom gradient fade (no harsh half-circle cut)
/// - Thick ticks ONLY at integer zooms (1x, 2x, 3x, ...), thin ticks at decimals
class ArcZoomDome extends StatefulWidget {
  final double currentZoom;
  final double minZoom;
  final double maxZoom;
  final ValueChanged<double> onZoomChanged;
  final ValueChanged<double>? onZoomImmediate;
  final VoidCallback onClose;

  const ArcZoomDome({
    super.key,
    required this.currentZoom,
    required this.minZoom,
    required this.maxZoom,
    required this.onZoomChanged,
    this.onZoomImmediate,
    required this.onClose,
  });

  @override
  State<ArcZoomDome> createState() => _ArcZoomDomeState();
}

class _ArcZoomDomeState extends State<ArcZoomDome> with SingleTickerProviderStateMixin {
  late final AnimationController _flingCtrl;
  bool _isDragging = false;
  double _localFrac = 0.0;
  double _flingStartFrac = 0.0;
  double _flingTargetFrac = 0.0;
  int _lastTick = -1;

  double get _minZ => widget.minZoom.clamp(0.5, 1.0);
  double get _maxZ => math.max(widget.maxZoom, 2.0).clamp(2.0, 12.0);

  double _zoomToFrac(double zoom) {
    return ((math.log(zoom.clamp(_minZ, _maxZ)) - math.log(_minZ)) /
            (math.log(_maxZ) - math.log(_minZ)))
        .clamp(0.0, 1.0);
  }

  double _fracToZoom(double frac) {
    return math.exp(math.log(_minZ) + frac.clamp(0.0, 1.0) * (math.log(_maxZ) - math.log(_minZ)));
  }

  @override
  void initState() {
    super.initState();
    _localFrac = _zoomToFrac(widget.currentZoom);
    _flingCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    )..addListener(() {
        final t = Curves.decelerate.transform(_flingCtrl.value);
        final nextFrac = (_flingStartFrac + (_flingTargetFrac - _flingStartFrac) * t).clamp(0.0, 1.0);
        setState(() => _localFrac = nextFrac);
        final nz = _fracToZoom(nextFrac);
        final tick = nz.round();
        if (tick != _lastTick && (nz - tick).abs() < 0.08) {
          _lastTick = tick;
          HapticFeedback.selectionClick();
        }
        if (widget.onZoomImmediate != null) {
          widget.onZoomImmediate!(nz);
        } else {
          widget.onZoomChanged(nz);
        }
      });
  }

  @override
  void didUpdateWidget(covariant ArcZoomDome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isDragging && !_flingCtrl.isAnimating) {
      _localFrac = _zoomToFrac(widget.currentZoom);
    }
  }

  @override
  void dispose() {
    _flingCtrl.dispose();
    super.dispose();
  }

  String _fmt(double z) {
    if (z < 0.95) return '${z.toStringAsFixed(1).replaceAll('.', ',')}×';
    if ((z - z.round()).abs() < 0.07) return '${z.round()}×';
    return '${z.toStringAsFixed(1).replaceAll('.', ',')}×';
  }

  void _onDragStart(DragStartDetails d) {
    _flingCtrl.stop();
    _isDragging = true;
    _localFrac = _zoomToFrac(widget.currentZoom);
  }

  void _onDragUpdate(DragUpdateDetails d, double width) {
    // Crisp sensitivity tuned for single-thumb drag across 1x..10x
    final deltaFrac = -d.delta.dx / (width * 0.54);
    final nextFrac = (_localFrac + deltaFrac).clamp(0.0, 1.0);
    setState(() => _localFrac = nextFrac);
    final nextZoom = _fracToZoom(nextFrac);
    final intNear = nextZoom.round();
    if (intNear != _lastTick && (nextZoom - intNear).abs() < 0.08) {
      _lastTick = intNear;
      HapticFeedback.selectionClick();
    }
    if (widget.onZoomImmediate != null) {
      widget.onZoomImmediate!(nextZoom);
    } else {
      widget.onZoomChanged(nextZoom);
    }
  }

  void _onDragEnd(DragEndDetails d, double width) {
    _isDragging = false;
    final vx = d.velocity.pixelsPerSecond.dx;
    if (vx.abs() > 140) {
      final coast = (-vx / (width * 3.8)).clamp(-0.32, 0.32);
      _flingStartFrac = _localFrac;
      _flingTargetFrac = (_localFrac + coast).clamp(0.0, 1.0);
      _flingCtrl.forward(from: 0.0);
    }
  }

  void _jumpTo(double z) {
    HapticFeedback.lightImpact();
    _flingCtrl.stop();
    _isDragging = false;
    final targetFrac = _zoomToFrac(z);
    _flingStartFrac = _localFrac;
    _flingTargetFrac = targetFrac;
    _flingCtrl.forward(from: 0.0);
  }

  @override
  Widget build(BuildContext context) {
    final minZ = _minZ;
    final maxZ = _maxZ;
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
        // Gentler, wider curvature so it doesn't look like a cut half-circle
        final radius = w * 0.88;
        const topOffset = 14.0;
        const height = 168.0;
        final center = Offset(w / 2, radius + topOffset);
        final displayZoom = _isDragging || _flingCtrl.isAnimating
            ? _fracToZoom(_localFrac)
            : widget.currentZoom;
        final currentFrac = _isDragging || _flingCtrl.isAnimating
            ? _localFrac
            : _zoomToFrac(widget.currentZoom);

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: _onDragStart,
          onHorizontalDragUpdate: (d) => _onDragUpdate(d, w),
          onHorizontalDragEnd: (d) => _onDragEnd(d, w),
          onTapUp: (d) {
            if (d.localPosition.dy < 22) widget.onClose();
          },
          child: SizedBox(
            width: w,
            height: height,
            child: Stack(
              clipBehavior: Clip.none,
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
                  if ((displayZoom - z).abs() < 0.16) return const SizedBox.shrink();
                  final zFrac = _zoomToFrac(z);
                  final angle = -math.pi / 2 + (zFrac - currentFrac) * 0.50 * math.pi;
                  if (angle < -math.pi * 0.72 || angle > -math.pi * 0.28) {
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
                        onTap: () => _jumpTo(z),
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
                            _fmt(displayZoom),
                            style: const TextStyle(
                              color: kZoomAccent,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            '${(26 * displayZoom).round()} mm',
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
    // Seamless arc backdrop that fades smoothly into transparent at the bottom
    final fillPath = Path()
      ..addArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi * 0.76,
        math.pi * 0.52,
      )
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    final fadeShader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Colors.black.withValues(alpha: 0.50),
        Colors.black.withValues(alpha: 0.36),
        Colors.black.withValues(alpha: 0.0),
      ],
      stops: const [0.0, 0.58, 1.0],
    ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));

    canvas.drawPath(fillPath, Paint()..shader = fadeShader);

    // Subtle top rim arc
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi * 0.74,
      math.pi * 0.48,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.24)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );

    // Subtle decimal ticks every 0.2x
    final decimalPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.26)
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;
    for (double z = 0.6; z <= maxZoom; z += 0.2) {
      if (z < minZoom) continue;
      final isInt = (z - z.round()).abs() < 0.05;
      if (isInt) continue;
      final f = _zToF(z);
      final angle = -math.pi / 2 + (f - currentFrac) * 0.50 * math.pi;
      if (angle < -math.pi * 0.72 || angle > -math.pi * 0.28) continue;
      final p1 = Offset(center.dx + math.cos(angle) * (radius - 8), center.dy + math.sin(angle) * (radius - 8));
      final p2 = Offset(center.dx + math.cos(angle) * (radius - 2), center.dy + math.sin(angle) * (radius - 2));
      canvas.drawLine(p1, p2, decimalPaint);
    }

    // Thick long ticks ONLY at integer zooms (1x, 2x, 3x, 4x, 5x, ...)
    final intPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.94)
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (int zi = 1; zi <= maxZoom.floor(); zi++) {
      final f = _zToF(zi.toDouble());
      final angle = -math.pi / 2 + (f - currentFrac) * 0.50 * math.pi;
      if (angle < -math.pi * 0.72 || angle > -math.pi * 0.28) continue;
      final p1 = Offset(center.dx + math.cos(angle) * (radius - 19), center.dy + math.sin(angle) * (radius - 19));
      final p2 = Offset(center.dx + math.cos(angle) * (radius - 1), center.dy + math.sin(angle) * (radius - 1));
      canvas.drawLine(p1, p2, intPaint);
    }

    // Center active indicator
    canvas.drawLine(
      Offset(center.dx, center.dy - radius - 2),
      Offset(center.dx, center.dy - radius + 23),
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
