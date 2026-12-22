import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../models/camera_models.dart';

class ViewfinderOverlays extends StatelessWidget {
  final OverlayConfig config;
  final double rollRadians; // from real accelerometer
  final FramingState framingState;
  final Rect? targetBox;
  final int countdown;
  final String guideText;

  const ViewfinderOverlays({
    super.key,
    required this.config,
    required this.rollRadians,
    required this.framingState,
    this.targetBox,
    required this.countdown,
    required this.guideText,
  });

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: _OverlayPainter(
              config: config,
              rollRadians: rollRadians,
              framingState: framingState,
              targetBox: targetBox,
            ),
          ),

          // Auto-Frame Countdown 3..2..1
          if (framingState == FramingState.scanning && countdown > 0)
            Center(
              child: Container(
                width: 90,
                height: 90,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF0A0A0C).withValues(alpha: 0.56),
                  border: Border.all(
                    color: const Color(0xFFFACC15),
                    width: 2.5,
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  '$countdown',
                  style: const TextStyle(
                    fontSize: 42,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFFFACC15),
                  ),
                ),
              ),
            ),

          // Guidance pill for Auto-Frame
          if (guideText.isNotEmpty)
            Positioned(
              top: 96,
              left: 24,
              right: 24,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0A0A0C).withValues(alpha: 0.74),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: framingState == FramingState.aligned
                          ? const Color(0xFF22C55E)
                          : const Color(0xFFFACC15).withValues(alpha: 0.85),
                      width: 1.2,
                    ),
                  ),
                  child: Text(
                    guideText,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: framingState == FramingState.aligned
                          ? const Color(0xFF22C55E)
                          : Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _OverlayPainter extends CustomPainter {
  final OverlayConfig config;
  final double rollRadians;
  final FramingState framingState;
  final Rect? targetBox;

  _OverlayPainter({
    required this.config,
    required this.rollRadians,
    required this.framingState,
    required this.targetBox,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);

    // 1. Rule of Thirds
    if (config.ruleOfThirds) {
      final p = Paint()
        ..color = Colors.white.withValues(alpha: 0.16)
        ..strokeWidth = 0.75;
      for (int i = 1; i < 3; i++) {
        canvas.drawLine(
          Offset(size.width * i / 3, 0),
          Offset(size.width * i / 3, size.height),
          p,
        );
        canvas.drawLine(
          Offset(0, size.height * i / 3),
          Offset(size.width, size.height * i / 3),
          p,
        );
      }
    }

    // 2. Golden Ratio (phi = 0.618 / 0.382)
    if (config.goldenRatio) {
      final p = Paint()
        ..color = const Color(0xFFFACC15).withValues(alpha: 0.24)
        ..strokeWidth = 0.85;
      for (final ratio in [0.382, 0.618]) {
        canvas.drawLine(
          Offset(size.width * ratio, 0),
          Offset(size.width * ratio, size.height),
          p,
        );
        canvas.drawLine(
          Offset(0, size.height * ratio),
          Offset(size.width, size.height * ratio),
          p,
        );
      }
    }

    // 3. Safe Area Guide (90% action safe)
    if (config.safeArea) {
      final rect = Rect.fromLTWH(
        size.width * 0.05,
        size.height * 0.10,
        size.width * 0.90,
        size.height * 0.80,
      );
      canvas.drawRect(
        rect,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.22)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }

    // 4. Real Horizon Level Bar (powered by device accelerometer)
    if (config.horizonLevel) {
      final clampedRoll = rollRadians.clamp(-0.55, 0.55);
      final isLevel = clampedRoll.abs() < 0.035; // ~2 degrees
      final color = isLevel
          ? const Color(0xFFFACC15)
          : Colors.white.withValues(alpha: 0.55);

      canvas.save();
      canvas.translate(center.dx, center.dy);

      // Fixed reference ticks
      final refPaint = Paint()
        ..color = color
        ..strokeWidth = isLevel ? 2.0 : 1.2;
      canvas.drawLine(const Offset(-52, 0), const Offset(-34, 0), refPaint);
      canvas.drawLine(const Offset(34, 0), const Offset(52, 0), refPaint);

      // Rotating horizon line
      canvas.rotate(-clampedRoll);
      canvas.drawLine(
        const Offset(-28, 0),
        const Offset(28, 0),
        Paint()
          ..color = color
          ..strokeWidth = isLevel ? 2.4 : 1.5
          ..strokeCap = StrokeCap.round,
      );
      canvas.restore();
    }

    // 5. Center Marker
    if (config.centerMarker) {
      final c = framingState == FramingState.aligned
          ? const Color(0xFF22C55E)
          : Colors.white.withValues(alpha: 0.45);
      final p = Paint()
        ..color = c
        ..strokeWidth = 1.2;
      canvas.drawLine(Offset(center.dx - 7, center.dy), Offset(center.dx + 7, center.dy), p);
      canvas.drawLine(Offset(center.dx, center.dy - 7), Offset(center.dx, center.dy + 7), p);
    }

    // 6. Auto-Frame Bounding Box (Yellow Locking / Green Aligned)
    if (targetBox != null &&
        (framingState == FramingState.locked ||
            framingState == FramingState.aligned ||
            framingState == FramingState.capturing)) {
      final isAligned = framingState == FramingState.aligned;
      final accent = isAligned
          ? const Color(0xFF22C55E)
          : const Color(0xFFFACC15);

      final scrimPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Rect.fromLTWH(0, 0, size.width, size.height))
        ..addRRect(RRect.fromRectAndRadius(targetBox!, const Radius.circular(10)));
      canvas.drawPath(
        scrimPath,
        Paint()..color = Colors.black.withValues(alpha: 0.28),
      );

      final b = targetBox!;
      canvas.drawRRect(
        RRect.fromRectAndRadius(b, const Radius.circular(10)),
        Paint()
          ..color = accent.withValues(alpha: 0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );

      const cornerLen = 22.0;
      final cp = Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.round;

      canvas.drawLine(b.topLeft, b.topLeft + const Offset(cornerLen, 0), cp);
      canvas.drawLine(b.topLeft, b.topLeft + const Offset(0, cornerLen), cp);
      canvas.drawLine(b.topRight, b.topRight + const Offset(-cornerLen, 0), cp);
      canvas.drawLine(b.topRight, b.topRight + const Offset(0, cornerLen), cp);
      canvas.drawLine(b.bottomLeft, b.bottomLeft + const Offset(cornerLen, 0), cp);
      canvas.drawLine(b.bottomLeft, b.bottomLeft + const Offset(0, -cornerLen), cp);
      canvas.drawLine(b.bottomRight, b.bottomRight + const Offset(-cornerLen, 0), cp);
      canvas.drawLine(b.bottomRight, b.bottomRight + const Offset(0, -cornerLen), cp);

      final label = isAligned ? 'LOCKED • FRAMING UP' : 'FRAME HERE';
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Color(0xFF0A0A0C),
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.7,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final badgeRect = Rect.fromLTWH(
        b.left,
        (b.top - 24).clamp(6.0, size.height - 24.0),
        tp.width + 14,
        19,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(badgeRect, const Radius.circular(4)),
        Paint()..color = accent,
      );
      tp.paint(canvas, Offset(badgeRect.left + 7, badgeRect.top + 3.5));

      if (!isAligned) {
        final dist = (b.center - center).distance;
        if (dist > 6) {
          canvas.drawLine(
            b.center,
            center,
            Paint()
              ..color = accent.withValues(alpha: 0.65)
              ..strokeWidth = 1.2,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _OverlayPainter oldDelegate) {
    return oldDelegate.config != config ||
        (oldDelegate.rollRadians - rollRadians).abs() > 0.008 ||
        oldDelegate.framingState != framingState ||
        oldDelegate.targetBox != targetBox;
  }
}
