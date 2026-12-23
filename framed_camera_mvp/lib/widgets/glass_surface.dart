import 'dart:ui';
import 'package:flutter/material.dart';

const Color kUiAccent = Color(0xFFFACC15);

/// Pure flat CSS-like Liquid Glass (NO gradients!) with crisp backdrop blur.
class GlassSurface extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final double blurSigma;
  final Color? tintColor;
  final EdgeInsetsGeometry? padding;
  final Border? border;

  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = 999,
    this.blurSigma = 18,
    this.tintColor,
    this.padding,
    this.border,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(borderRadius),
            color: tintColor ?? Colors.black.withValues(alpha: 0.42),
            border: border ??
                Border.all(
                  color: Colors.white.withValues(alpha: 0.28),
                  width: 0.9,
                ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Generous circular glass icon button (Macro, f, Filter).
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
    this.size = 46,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: ClipOval(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active
                  ? kUiAccent.withValues(alpha: 0.22)
                  : Colors.black.withValues(alpha: 0.44),
              border: Border.all(
                color: active
                    ? kUiAccent.withValues(alpha: 0.92)
                    : Colors.white.withValues(alpha: 0.26),
                width: active ? 1.2 : 0.9,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Horizontal rounded badge (LUT / HDR / LOG) — normal upright orientation!
class HorizontalBadgeButton extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const HorizontalBadgeButton({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = active ? kUiAccent : Colors.white;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          color: active ? kUiAccent.withValues(alpha: 0.16) : Colors.transparent,
          border: Border.all(
            color: color.withValues(alpha: active ? 0.98 : 0.80),
            width: 1.35,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            height: 1.0,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.4,
            color: color,
          ),
        ),
      ),
    );
  }
}

/// Circular Quick-Settings icon button (no gradients, comfy tap target).
class QuickSettingCircleTile extends StatelessWidget {
  final Widget icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const QuickSettingCircleTile({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 78,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              width: 62,
              height: 62,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: active
                    ? kUiAccent.withValues(alpha: 0.14)
                    : Colors.white.withValues(alpha: 0.08),
                border: Border.all(
                  color: active
                      ? kUiAccent.withValues(alpha: 0.92)
                      : Colors.white.withValues(alpha: 0.18),
                  width: active ? 1.35 : 0.9,
                ),
              ),
              child: icon,
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.3,
                color: active ? kUiAccent : Colors.white.withValues(alpha: 0.88),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Tactile horizontal ruler-tick scrubber (replaces yellow bar sliders in Pro & Bokeh!).
class TickRulerSlider extends StatelessWidget {
  final double value;
  final double min;
  final double max;
  final String valueText;
  final ValueChanged<double> onChanged;

  const TickRulerSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.valueText,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final safeMax = max <= min ? min + 1 : max;
    final frac = ((value - min) / (safeMax - min)).clamp(0.0, 1.0);

    return Row(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: (d) {
                  final nextFrac = (frac - d.delta.dx / (w * 1.1)).clamp(0.0, 1.0);
                  onChanged(min + nextFrac * (safeMax - min));
                },
                onTapDown: (d) {
                  final nextFrac = (d.localPosition.dx / w).clamp(0.0, 1.0);
                  onChanged(min + nextFrac * (safeMax - min));
                },
                child: SizedBox(
                  height: 36,
                  child: CustomPaint(
                    size: Size(w, 36),
                    painter: _TickRulerPainter(frac: frac),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 58,
          child: Text(
            valueText,
            textAlign: TextAlign.right,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}

class _TickRulerPainter extends CustomPainter {
  final double frac;
  _TickRulerPainter({required this.frac});

  @override
  void paint(Canvas canvas, Size size) {
    final midX = size.width / 2;
    const totalTicks = 40;
    final spacing = size.width / 22;

    for (int i = 0; i <= totalTicks; i++) {
      final t = i / totalTicks;
      final x = midX + (t - frac) * totalTicks * (spacing * 0.65);
      if (x < 0 || x > size.width) continue;

      final isMajor = i % 5 == 0;
      final h = isMajor ? 16.0 : 9.0;
      final yTop = (size.height - h) / 2;
      canvas.drawLine(
        Offset(x, yTop),
        Offset(x, yTop + h),
        Paint()
          ..color = Colors.white.withValues(alpha: isMajor ? 0.85 : 0.36)
          ..strokeWidth = isMajor ? 1.5 : 1.0
          ..strokeCap = StrokeCap.round,
      );
    }

    // Thin center pointer
    canvas.drawLine(
      Offset(midX, 4),
      Offset(midX, size.height - 4),
      Paint()
        ..color = kUiAccent
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _TickRulerPainter oldDelegate) => oldDelegate.frac != frac;
}
