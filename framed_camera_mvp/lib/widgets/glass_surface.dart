import 'dart:ui';
import 'package:flutter/material.dart';

/// Reusable Apple/ColorOS-style Liquid Glass container (frosted blur + crisp subtle border).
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
            color: tintColor ?? Colors.white.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(borderRadius),
            border: border ??
                Border.all(
                  color: Colors.white.withValues(alpha: 0.22),
                  width: 0.85,
                ),
          ),
          child: child,
        ),
      ),
    );
  }
}
