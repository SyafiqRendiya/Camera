import 'package:flutter/material.dart';
import '../models/framing_state.dart';

class FramingOverlay extends StatelessWidget {
  final FramingState state;
  final Rect? targetBox;
  final int countdown;
  final String guideText;
  final bool showGrid;
  final AspectRatioOption aspectRatio;

  const FramingOverlay({
    super.key,
    required this.state,
    this.targetBox,
    required this.countdown,
    required this.guideText,
    required this.showGrid,
    required this.aspectRatio,
  });

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: _FramingPainter(
              state: state,
              targetBox: targetBox,
              showGrid: showGrid,
            ),
          ),

          // Center countdown saat SCANNING (3..2..1)
          if (state == FramingState.scanning && countdown > 0)
            Center(
              child: Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF0D0D0F).withValues(alpha: 0.55),
                  border: Border.all(
                    color: const Color(0xFFFACC15),
                    width: 2.5,
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  '$countdown',
                  style: const TextStyle(
                    fontSize: 44,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFFFACC15),
                    letterSpacing: -1,
                  ),
                ),
              ),
            ),

          // Pill instruksi gerak real-time
          if (guideText.isNotEmpty)
            Positioned(
              top: 108,
              left: 24,
              right: 24,
              child: Center(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D0D0F).withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: state == FramingState.aligned
                          ? const Color(0xFF22C55E)
                          : const Color(0xFFFACC15).withValues(alpha: 0.85),
                      width: 1.2,
                    ),
                  ),
                  child: Text(
                    guideText,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: state == FramingState.aligned
                          ? const Color(0xFF22C55E)
                          : Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.2,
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

class _FramingPainter extends CustomPainter {
  final FramingState state;
  final Rect? targetBox;
  final bool showGrid;

  _FramingPainter({
    required this.state,
    required this.targetBox,
    required this.showGrid,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Grid 3x3 tipis opsional
    if (showGrid) {
      final gridPaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.16)
        ..strokeWidth = 0.8;

      for (int i = 1; i < 3; i++) {
        final dx = size.width * (i / 3);
        final dy = size.height * (i / 3);
        canvas.drawLine(Offset(dx, 0), Offset(dx, size.height), gridPaint);
        canvas.drawLine(Offset(0, dy), Offset(size.width, dy), gridPaint);
      }
    }

    // 2. Reticle titik tengah halus
    final center = Offset(size.width / 2, size.height / 2);
    final reticleColor = state == FramingState.aligned
        ? const Color(0xFF22C55E)
        : Colors.white.withValues(alpha: 0.45);
    final reticlePaint = Paint()
      ..color = reticleColor
      ..strokeWidth = 1.4;

    canvas.drawLine(
      Offset(center.dx - 10, center.dy),
      Offset(center.dx + 10, center.dy),
      reticlePaint,
    );
    canvas.drawLine(
      Offset(center.dx, center.dy - 10),
      Offset(center.dx, center.dy + 10),
      reticlePaint,
    );

    // 3. Bounding box objek aktif (Kuning = Locking/Guiding, Hijau = Aligned)
    if (targetBox != null &&
        (state == FramingState.locked ||
            state == FramingState.aligned ||
            state == FramingState.capturing)) {
      final isAligned = state == FramingState.aligned;
      final accent = isAligned
          ? const Color(0xFF22C55E)
          : const Color(0xFFFACC15);

      // Scrim gelap lembut di luar kotak
      final scrimPath = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Rect.fromLTWH(0, 0, size.width, size.height))
        ..addRRect(
          RRect.fromRectAndRadius(targetBox!, const Radius.circular(10)),
        );
      canvas.drawPath(
        scrimPath,
        Paint()..color = Colors.black.withValues(alpha: 0.32),
      );

      // Border tipis kotak
      canvas.drawRRect(
        RRect.fromRectAndRadius(targetBox!, const Radius.circular(10)),
        Paint()
          ..color = accent.withValues(alpha: 0.55)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4,
      );

      // 4 corner bracket tegas ala viewfinder
      const cornerLen = 22.0;
      final cornerPaint = Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.round;

      final b = targetBox!;
      // Top-left
      canvas.drawLine(b.topLeft, b.topLeft + const Offset(cornerLen, 0), cornerPaint);
      canvas.drawLine(b.topLeft, b.topLeft + const Offset(0, cornerLen), cornerPaint);
      // Top-right
      canvas.drawLine(b.topRight, b.topRight + const Offset(-cornerLen, 0), cornerPaint);
      canvas.drawLine(b.topRight, b.topRight + const Offset(0, cornerLen), cornerPaint);
      // Bottom-left
      canvas.drawLine(b.bottomLeft, b.bottomLeft + const Offset(cornerLen, 0), cornerPaint);
      canvas.drawLine(b.bottomLeft, b.bottomLeft + const Offset(0, -cornerLen), cornerPaint);
      // Bottom-right
      canvas.drawLine(b.bottomRight, b.bottomRight + const Offset(-cornerLen, 0), cornerPaint);
      canvas.drawLine(b.bottomRight, b.bottomRight + const Offset(0, -cornerLen), cornerPaint);

      // Label kecil "FRAME HERE" / "LOCKED"
      final labelText = isAligned ? 'LOCKED • FRAMING UP' : 'FRAME HERE';
      final tp = TextPainter(
        text: TextSpan(
          text: labelText,
          style: TextStyle(
            color: const Color(0xFF0D0D0F),
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.8,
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

      // Garis pandu tipis dari titik tengah objek ke titik tengah layar
      if (!isAligned) {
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

  @override
  bool shouldRepaint(covariant _FramingPainter oldDelegate) {
    return oldDelegate.state != state ||
        oldDelegate.targetBox != targetBox ||
        oldDelegate.showGrid != showGrid;
  }
}
