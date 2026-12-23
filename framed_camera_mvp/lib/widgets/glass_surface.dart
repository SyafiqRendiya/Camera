import 'dart:ui';
import 'package:flutter/material.dart';

/// Glossy Liquid Glass capsule matching the user's mockup spec.
class GlassSurface extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final double blurSigma;
  final Color? tintColor;
  final EdgeInsetsGeometry? padding;
  final Border? border;
  final bool glossy;

  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = 999,
    this.blurSigma = 20,
    this.tintColor,
    this.padding,
    this.border,
    this.glossy = true,
  });

  @override
  Widget build(BuildContext context) {
    final baseTint = tintColor ?? Colors.white.withValues(alpha: 0.14);
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(borderRadius),
            gradient: glossy
                ? LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.white.withValues(alpha: 0.24),
                      baseTint,
                      Colors.black.withValues(alpha: 0.28),
                    ],
                    stops: const [0.0, 0.45, 1.0],
                  )
                : null,
            color: glossy ? null : baseTint,
            border: border ??
                Border.all(
                  color: Colors.white.withValues(alpha: 0.42),
                  width: 0.9,
                ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.22),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Small circular dark-glass icon button (Macro, f, Filter).
class GlassCircleButton extends StatelessWidget {
  final Widget child;
  final bool active;
  final double size;
  final VoidCallback onTap;

  const GlassCircleButton({
    super.key,
    required this.child,
    required this.onTap,
    this.active = false,
    this.size = 40,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: ClipOval(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active
                  ? const Color(0xFFCCFF00).withValues(alpha: 0.24)
                  : Colors.black.withValues(alpha: 0.38),
              border: Border.all(
                color: active
                    ? const Color(0xFFCCFF00).withValues(alpha: 0.85)
                    : Colors.white.withValues(alpha: 0.28),
                width: 0.9,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Pill label with diagonal slash when inactive (LUT / HDR / LOG).
class SlashedBadge extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const SlashedBadge({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = active ? const Color(0xFFCCFF00) : Colors.white;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: color.withValues(alpha: active ? 0.95 : 0.88), width: 1.5),
          color: active ? const Color(0xFFCCFF00).withValues(alpha: 0.16) : Colors.transparent,
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 9.5,
                height: 1.0,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.3,
                color: color,
              ),
            ),
            if (!active)
              Positioned.fill(
                child: CustomPaint(
                  painter: _DiagonalSlashPainter(color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _DiagonalSlashPainter extends CustomPainter {
  final Color color;
  _DiagonalSlashPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(-2, -1),
      Offset(size.width + 2, size.height + 1),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant _DiagonalSlashPainter oldDelegate) => false;
}
