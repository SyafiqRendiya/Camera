import 'dart:ui';
import 'package:flutter/material.dart';

const Color kLimeAccent = Color(0xFFFACC15);

/// Glossy Liquid Glass capsule with optional blur toggle.
class GlassSurface extends StatelessWidget {
  final Widget child;
  final double borderRadius;
  final double blurSigma;
  final Color? tintColor;
  final EdgeInsetsGeometry? padding;
  final Border? border;
  final bool glossy;
  final bool enableBlur;

  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = 999,
    this.blurSigma = 18,
    this.tintColor,
    this.padding,
    this.border,
    this.glossy = true,
    this.enableBlur = true,
  });

  @override
  Widget build(BuildContext context) {
    final baseTint = tintColor ?? Colors.white.withValues(alpha: 0.12);
    final inner = Container(
      padding: padding,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        gradient: glossy
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.white.withValues(alpha: 0.22),
                  baseTint,
                  Colors.black.withValues(alpha: 0.30),
                ],
                stops: const [0.0, 0.45, 1.0],
              )
            : null,
        color: glossy ? null : baseTint,
        border: border ??
            Border.all(
              color: Colors.white.withValues(alpha: 0.36),
              width: 0.85,
            ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.24),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: child,
    );

    if (!enableBlur) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: inner,
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: inner,
      ),
    );
  }
}

/// Animated circular glass icon button (Macro, f, Filter).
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
    this.size = 42,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: ClipOval(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active
                  ? kLimeAccent.withValues(alpha: 0.22)
                  : Colors.black.withValues(alpha: 0.40),
              border: Border.all(
                color: active
                    ? kLimeAccent.withValues(alpha: 0.90)
                    : Colors.white.withValues(alpha: 0.26),
                width: active ? 1.15 : 0.85,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Crisp vertical pill badge matching `image_179956.jpg` (LUT / HDR / LOG).
class VerticalBadgeButton extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const VerticalBadgeButton({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = active ? kLimeAccent : Colors.white;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        width: 22,
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
          color: active ? kLimeAccent.withValues(alpha: 0.16) : Colors.transparent,
          border: Border.all(
            color: color.withValues(alpha: active ? 0.98 : 0.82),
            width: 1.4,
          ),
        ),
        child: RotatedBox(
          quarterTurns: 3,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 7.5,
              height: 1.0,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
              color: color,
            ),
          ),
        ),
      ),
    );
  }
}

/// Circular Quick-Settings grid tile matching `image_179956.jpg`.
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            width: 58,
            height: 58,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active
                  ? kLimeAccent.withValues(alpha: 0.12)
                  : Colors.white.withValues(alpha: 0.08),
              border: Border.all(
                color: active
                    ? kLimeAccent.withValues(alpha: 0.92)
                    : Colors.white.withValues(alpha: 0.16),
                width: active ? 1.35 : 0.85,
              ),
            ),
            child: icon,
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: active ? kLimeAccent : Colors.white.withValues(alpha: 0.88),
            ),
          ),
        ],
      ),
    );
  }
}
