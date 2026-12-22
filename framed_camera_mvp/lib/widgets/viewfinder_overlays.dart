import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../models/camera_models.dart';

class ViewfinderOverlays extends StatelessWidget {
  final OverlayConfig config;
  final double rollDegrees;
  final bool showFocusReticle;
  final Offset focusPoint;
  final double evValue;
  final bool isAutoFrameActive;
  final Rect? subjectRect;
  final double phase;

  const ViewfinderOverlays({
    super.key,
    required this.config,
    required this.rollDegrees,
    required this.showFocusReticle,
    required this.focusPoint,
    required this.evValue,
    required this.isAutoFrameActive,
    this.subjectRect,
    this.phase = 0.0,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: CustomPaint(
            painter: _GridAndHorizonPainter(
              config: config,
              rollDegrees: rollDegrees,
              isAutoFrameActive: isAutoFrameActive,
            ),
          ),
        ),
        if (config.zebraStripes)
          IgnorePointer(
            child: CustomPaint(
              painter: _ZebraOverlayPainter(phase: phase),
            ),
          ),
        if (config.focusPeaking)
          IgnorePointer(
            child: CustomPaint(
              painter: _FocusPeakingPainter(
                focusPoint: focusPoint,
                active: showFocusReticle,
              ),
            ),
          ),
        if (subjectRect != null && isAutoFrameActive)
          IgnorePointer(
            child: CustomPaint(
              painter: _SubjectBoxPainter(
                rect: subjectRect!,
                aligned: rollDegrees.abs() < 2.2,
              ),
            ),
          ),
        if (showFocusReticle)
          _FocusReticleWidget(
            point: focusPoint,
            evValue: evValue,
          ),
      ],
    );
  }
}

class _GridAndHorizonPainter extends CustomPainter {
  final OverlayConfig config;
  final double rollDegrees;
  final bool isAutoFrameActive;

  _GridAndHorizonPainter({
    required this.config,
    required this.rollDegrees,
    required this.isAutoFrameActive,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    if (config.ruleOfThirds) {
      final p = Paint()
        ..color = Colors.white.withValues(alpha: 0.24)
        ..strokeWidth = 0.85;
      canvas.drawLine(Offset(w / 3, 0), Offset(w / 3, h), p);
      canvas.drawLine(Offset(2 * w / 3, 0), Offset(2 * w / 3, h), p);
      canvas.drawLine(Offset(0, h / 3), Offset(w, h / 3), p);
      canvas.drawLine(Offset(0, 2 * h / 3), Offset(w, 2 * h / 3), p);

      if (isAutoFrameActive) {
        final dotPaint = Paint()..color = const Color(0xFFFACC15).withValues(alpha: 0.72);
        for (final dx in [w / 3, 2 * w / 3]) {
          for (final dy in [h / 3, 2 * h / 3]) {
            canvas.drawCircle(Offset(dx, dy), 3.0, dotPaint);
          }
        }
      }
    }

    if (config.goldenRatio) {
      const phi = 0.381966;
      final p = Paint()
        ..color = const Color(0xFFFACC15).withValues(alpha: 0.28)
        ..strokeWidth = 0.75;
      canvas.drawLine(Offset(w * phi, 0), Offset(w * phi, h), p);
      canvas.drawLine(Offset(w * (1 - phi), 0), Offset(w * (1 - phi), h), p);
      canvas.drawLine(Offset(0, h * phi), Offset(w, h * phi), p);
      canvas.drawLine(Offset(0, h * (1 - phi)), Offset(w, h * (1 - phi)), p);
    }

    if (config.centerMarker) {
      final cp = Paint()
        ..color = Colors.white.withValues(alpha: 0.42)
        ..strokeWidth = 1.0;
      const len = 7.0;
      final cx = w / 2;
      final cy = h / 2;
      canvas.drawLine(Offset(cx - len, cy), Offset(cx + len, cy), cp);
      canvas.drawLine(Offset(cx, cy - len), Offset(cx, cy + len), cp);
    }

    if (config.horizonLevel) {
      final cx = w / 2;
      final cy = h / 2;
      final isLevel = rollDegrees.abs() < 1.8;
      final color = isLevel
          ? const Color(0xFF22C55E).withValues(alpha: 0.90)
          : Colors.white.withValues(alpha: 0.55);

      final sidePaint = Paint()
        ..color = color.withValues(alpha: 0.6)
        ..strokeWidth = 1.1;
      canvas.drawLine(Offset(cx - 58, cy), Offset(cx - 38, cy), sidePaint);
      canvas.drawLine(Offset(cx + 38, cy), Offset(cx + 58, cy), sidePaint);

      canvas.save();
      canvas.translate(cx, cy);
      canvas.rotate(-rollDegrees * math.pi / 180.0);
      final barPaint = Paint()
        ..color = color
        ..strokeWidth = isLevel ? 2.0 : 1.3;
      canvas.drawLine(const Offset(-28, 0), const Offset(28, 0), barPaint);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _GridAndHorizonPainter oldDelegate) =>
      oldDelegate.rollDegrees != rollDegrees ||
      oldDelegate.config != config ||
      oldDelegate.isAutoFrameActive != isAutoFrameActive;
}

class _ZebraOverlayPainter extends CustomPainter {
  final double phase;
  _ZebraOverlayPainter({required this.phase});

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0xFFFACC15).withValues(alpha: 0.16)
      ..strokeWidth = 2.0;
    const step = 16.0;
    final shift = (phase * step) % step;
    for (double x = -size.height; x < size.width; x += step) {
      canvas.drawLine(
        Offset(x + shift, 0),
        Offset(x + shift + 60, 60),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ZebraOverlayPainter oldDelegate) =>
      oldDelegate.phase != phase;
}

class _FocusPeakingPainter extends CustomPainter {
  final Offset focusPoint;
  final bool active;
  _FocusPeakingPainter({required this.focusPoint, required this.active});

  @override
  void paint(Canvas canvas, Size size) {
    final c = active ? focusPoint : Offset(size.width / 2, size.height / 2);
    final p = Paint()
      ..color = const Color(0xFF22C55E).withValues(alpha: 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    canvas.drawCircle(c, 58, p);
    canvas.drawCircle(c, 92, p..color = const Color(0xFF22C55E).withValues(alpha: 0.22));
  }

  @override
  bool shouldRepaint(covariant _FocusPeakingPainter oldDelegate) =>
      oldDelegate.focusPoint != focusPoint || oldDelegate.active != active;
}

class _SubjectBoxPainter extends CustomPainter {
  final Rect rect;
  final bool aligned;

  _SubjectBoxPainter({required this.rect, required this.aligned});

  @override
  void paint(Canvas canvas, Size size) {
    final color = aligned ? const Color(0xFF22C55E) : const Color(0xFFFACC15);
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(12));
    canvas.drawRRect(rrect, p);
  }

  @override
  bool shouldRepaint(covariant _SubjectBoxPainter oldDelegate) =>
      oldDelegate.rect != rect || oldDelegate.aligned != aligned;
}

class _FocusReticleWidget extends StatelessWidget {
  final Offset point;
  final double evValue;

  const _FocusReticleWidget({
    required this.point,
    required this.evValue,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: point.dx - 38,
      top: point.dy - 38,
      child: IgnorePointer(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 76,
              height: 76,
              child: CustomPaint(
                painter: _CornerBracketPainter(color: Colors.white),
              ),
            ),
            const SizedBox(width: 8),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.wb_sunny_outlined, color: Color(0xFFFACC15), size: 18),
                const SizedBox(height: 2),
                Text(
                  evValue >= 0 ? '+${evValue.toStringAsFixed(1)}' : evValue.toStringAsFixed(1),
                  style: const TextStyle(
                    color: Color(0xFFFACC15),
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _CornerBracketPainter extends CustomPainter {
  final Color color;
  _CornerBracketPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color.withValues(alpha: 0.92)
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;
    const l = 16.0;
    final w = size.width;
    final h = size.height;

    canvas.drawPath(Path()..moveTo(0, l)..lineTo(0, 0)..lineTo(l, 0), p);
    canvas.drawPath(Path()..moveTo(w - l, 0)..lineTo(w, 0)..lineTo(w, l), p);
    canvas.drawPath(Path()..moveTo(0, h - l)..lineTo(0, h)..lineTo(l, h), p);
    canvas.drawPath(Path()..moveTo(w - l, h)..lineTo(w, h)..lineTo(w, h - l), p);
  }

  @override
  bool shouldRepaint(covariant _CornerBracketPainter oldDelegate) => false;
}

class LiveHistogramWidget extends StatelessWidget {
  final double brightnessBias;
  final double phase;

  const LiveHistogramWidget({
    super.key,
    required this.brightnessBias,
    required this.phase,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 112,
      height: 44,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.52),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
      ),
      child: CustomPaint(
        painter: _HistogramPainter(brightnessBias: brightnessBias, phase: phase),
      ),
    );
  }
}

class _HistogramPainter extends CustomPainter {
  final double brightnessBias;
  final double phase;
  _HistogramPainter({required this.brightnessBias, required this.phase});

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()..moveTo(0, size.height);
    const bars = 24;
    final center = (0.5 + brightnessBias * 0.14).clamp(0.18, 0.82);
    for (int i = 0; i <= bars; i++) {
      final t = i / bars;
      final dist = (t - center).abs();
      final wave = 0.08 * math.sin(phase * 2.4 + i * 0.7);
      final h = (math.exp(-dist * dist * 14.0) + wave).clamp(0.05, 1.0);
      path.lineTo(t * size.width, size.height * (1.0 - h));
    }
    path.lineTo(size.width, size.height);
    path.close();

    canvas.drawPath(
      path,
      Paint()..color = const Color(0xFF22C55E).withValues(alpha: 0.32),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
  }

  @override
  bool shouldRepaint(covariant _HistogramPainter oldDelegate) =>
      oldDelegate.brightnessBias != brightnessBias || oldDelegate.phase != phase;
}

class AudioMeterBar extends StatelessWidget {
  final double db;
  const AudioMeterBar({super.key, required this.db});

  @override
  Widget build(BuildContext context) {
    final norm = ((db + 60.0) / 60.0).clamp(0.0, 1.0);
    final Color barColor = norm > 0.85
        ? const Color(0xFFEF4444)
        : (norm > 0.65 ? const Color(0xFFFACC15) : const Color(0xFF22C55E));

    return Container(
      width: 120,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('MIC', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: Colors.white70)),
              Text(
                '${db.toStringAsFixed(0)} dB',
                style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: barColor),
              ),
            ],
          ),
          const SizedBox(height: 3),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: norm,
              minHeight: 5,
              backgroundColor: Colors.white.withValues(alpha: 0.14),
              valueColor: AlwaysStoppedAnimation<Color>(barColor),
            ),
          ),
        ],
      ),
    );
  }
}
