import 'package:flutter/material.dart';
import '../models/camera_models.dart';

class ViewfinderOverlays extends StatelessWidget {
  final OverlayConfig config;
  final double rollRadians;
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

          if (framingState == FramingState.scanning && countdown > 0)
            Center(
              child: Container(
                width: 86,
                height: 86,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.black.withValues(alpha: 0.52),
                  border: Border.all(
                    color: const Color(0xFFFACC15),
                    width: 2.5,
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  '$countdown',
                  style: const TextStyle(
                    fontSize: 40,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFFFACC15),
                  ),
                ),
              ),
            ),

          if (guideText.isNotEmpty)
            Positioned(
              top: 22,
              left: 20,
              right: 20,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: framingState == FramingState.aligned
                          ? const Color(0xFF22C55E)
                          : const Color(0xFFFACC15).withValues(alpha: 0.85),
                      width: 1.1,
                    ),
                  ),
                  child: Text(
                    guideText,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: framingState == FramingState.aligned
                          ? const Color(0xFF22C55E)
                          : Colors.white,
                      fontSize: 12.5,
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

    if (config.ruleOfThirds) {
      final p = Paint()
        ..color = Colors.white.withValues(alpha: 0.22)
        ..strokeWidth = 0.65;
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

    if (config.goldenRatio) {
      final p = Paint()
        ..color = const Color(0xFFFACC15).withValues(alpha: 0.24)
        ..strokeWidth = 0.75;
      for (final r in [0.382, 0.618]) {
        canvas.drawLine(Offset(size.width * r, 0), Offset(size.width * r, size.height), p);
        canvas.drawLine(Offset(0, size.height * r), Offset(size.width, size.height * r), p);
      }
    }

    if (config.horizonLevel) {
      final clampedRoll = rollRadians.clamp(-0.55, 0.55);
      final isLevel = clampedRoll.abs() < 0.035;
      final color = isLevel
          ? const Color(0xFFFACC15)
          : Colors.white.withValues(alpha: 0.48);

      canvas.save();
      canvas.translate(center.dx, center.dy);
      final refPaint = Paint()
        ..color = color
        ..strokeWidth = isLevel ? 1.8 : 1.1;
      canvas.drawLine(const Offset(-46, 0), const Offset(-30, 0), refPaint);
      canvas.drawLine(const Offset(30, 0), const Offset(46, 0), refPaint);

      canvas.rotate(-clampedRoll);
      canvas.drawLine(
        const Offset(-24, 0),
        const Offset(24, 0),
        Paint()
          ..color = color
          ..strokeWidth = isLevel ? 2.2 : 1.4
          ..strokeCap = StrokeCap.round,
      );
      canvas.restore();
    }

    if (config.centerMarker) {
      final c = framingState == FramingState.aligned
          ? const Color(0xFF22C55E)
          : Colors.white.withValues(alpha: 0.38);
      final p = Paint()
        ..color = c
        ..strokeWidth = 1.1;
      canvas.drawLine(Offset(center.dx - 6, center.dy), Offset(center.dx + 6, center.dy), p);
      canvas.drawLine(Offset(center.dx, center.dy - 6), Offset(center.dx, center.dy + 6), p);
    }

    if (targetBox != null &&
        (framingState == FramingState.locked ||
            framingState == FramingState.aligned ||
            framingState == FramingState.capturing)) {
      final isAligned = framingState == FramingState.aligned;
      final accent = isAligned
          ? const Color(0xFF22C55E)
          : const Color(0xFFFACC15);

      final b = Rect.fromLTRB(
        targetBox!.left.clamp(4.0, size.width - 20.0),
        targetBox!.top.clamp(4.0, size.height - 20.0),
        targetBox!.right.clamp(20.0, size.width - 4.0),
        targetBox!.bottom.clamp(20.0, size.height - 4.0),
      );

      final scrimPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Rect.fromLTWH(0, 0, size.width, size.height))
        ..addRRect(RRect.fromRectAndRadius(b, const Radius.circular(10)));
      canvas.drawPath(scrimPath, Paint()..color = Colors.black.withValues(alpha: 0.28));

      canvas.drawRRect(
        RRect.fromRectAndRadius(b, const Radius.circular(10)),
        Paint()
          ..color = accent.withValues(alpha: 0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );

      const len = 20.0;
      final cp = Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0
        ..strokeCap = StrokeCap.round;

      canvas.drawLine(b.topLeft, b.topLeft + const Offset(len, 0), cp);
      canvas.drawLine(b.topLeft, b.topLeft + const Offset(0, len), cp);
      canvas.drawLine(b.topRight, b.topRight + const Offset(-len, 0), cp);
      canvas.drawLine(b.topRight, b.topRight + const Offset(0, len), cp);
      canvas.drawLine(b.bottomLeft, b.bottomLeft + const Offset(len, 0), cp);
      canvas.drawLine(b.bottomLeft, b.bottomLeft + const Offset(0, -len), cp);
      canvas.drawLine(b.bottomRight, b.bottomRight + const Offset(-len, 0), cp);
      canvas.drawLine(b.bottomRight, b.bottomRight + const Offset(0, -len), cp);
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
