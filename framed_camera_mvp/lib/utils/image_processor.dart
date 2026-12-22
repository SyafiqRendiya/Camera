import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import '../models/framing_state.dart';

class ProcessParams {
  final String inputPath;
  final double targetAspectRatio; // width / height
  final FilmLook look;
  final double warmth; // -1.0 .. 1.0
  final double contrast; // 0.5 .. 1.5
  final double grain; // 0.0 .. 1.0
  final double vignette; // 0.0 .. 1.0
  final FrameStyle frameStyle;

  const ProcessParams({
    required this.inputPath,
    required this.targetAspectRatio,
    required this.look,
    this.warmth = 0.0,
    this.contrast = 1.0,
    this.grain = 0.0,
    this.vignette = 0.0,
    this.frameStyle = FrameStyle.none,
  });
}

class ImageProcessor {
  /// Jalankan crop & film develop di isolate terpisah agar UI tetap 60fps
  static Future<Uint8List> processInIsolate(ProcessParams params) {
    return compute(_processSync, params);
  }

  static Uint8List _processSync(ProcessParams params) {
    final rawBytes = File(params.inputPath).readAsBytesSync();
    img.Image? decoded = img.decodeImage(rawBytes);
    if (decoded == null) {
      throw Exception('Gagal decode foto');
    }

    // Normalisasi orientasi EXIF
    decoded = img.bakeOrientation(decoded);

    // 1. Center crop sesuai target aspect ratio
    final srcRatio = decoded.width / decoded.height;
    int cropW = decoded.width;
    int cropH = decoded.height;
    if (srcRatio > params.targetAspectRatio) {
      cropW = (decoded.height * params.targetAspectRatio).round();
    } else {
      cropH = (decoded.width / params.targetAspectRatio).round();
    }
    final offsetX = ((decoded.width - cropW) / 2).round();
    final offsetY = ((decoded.height - cropH) / 2).round();
    img.Image result = img.copyCrop(
      decoded,
      x: offsetX,
      y: offsetY,
      width: cropW,
      height: cropH,
    );

    // Perkecil sedikit saat preview jika terlalu besar (>1600px) agar cepat
    if (result.width > 1600) {
      result = img.copyResize(result, width: 1600);
    }

    // 2. Terapkan Film Look
    switch (params.look) {
      case FilmLook.clean:
        break;
      case FilmLook.gold:
        result = _applyColorMatrix(
          result,
          rMul: 1.08,
          gMul: 1.02,
          bMul: 0.88,
          contrast: 1.06,
          saturation: 1.12,
        );
        break;
      case FilmLook.portra:
        result = _applyColorMatrix(
          result,
          rMul: 1.05,
          gMul: 1.01,
          bMul: 0.96,
          contrast: 0.96,
          saturation: 0.92,
        );
        break;
      case FilmLook.cinestill:
        result = _applyColorMatrix(
          result,
          rMul: 0.96,
          gMul: 1.02,
          bMul: 1.12,
          contrast: 1.10,
          saturation: 1.05,
        );
        break;
      case FilmLook.trix:
        result = img.grayscale(result);
        result = img.adjustColor(result, contrast: 1.22);
        break;
    }

    // 3. Adjustments manual (Warmth & Contrast)
    if (params.warmth.abs() > 0.01) {
      final w = params.warmth;
      result = _applyColorMatrix(
        result,
        rMul: 1.0 + (w * 0.14),
        gMul: 1.0 + (w * 0.03),
        bMul: 1.0 - (w * 0.14),
        contrast: 1.0,
        saturation: 1.0,
      );
    }

    if ((params.contrast - 1.0).abs() > 0.01) {
      result = img.adjustColor(result, contrast: params.contrast);
    }

    // 4. Vignette halus
    if (params.vignette > 0.01) {
      result = _applyVignette(result, params.vignette);
    }

    // 5. Film Grain organik
    if (params.grain > 0.01) {
      result = _applyGrain(result, params.grain);
    }

    // 6. Optional Frame Style
    if (params.frameStyle != FrameStyle.none) {
      result = _applyFrame(result, params.frameStyle);
    }

    return Uint8List.fromList(img.encodeJpg(result, quality: 92));
  }

  static img.Image _applyColorMatrix(
    img.Image src, {
    required double rMul,
    required double gMul,
    required double bMul,
    required double contrast,
    required double saturation,
  }) {
    final out = img.adjustColor(
      src,
      contrast: contrast,
      saturation: saturation,
    );
    for (final pixel in out) {
      pixel.r = (pixel.r * rMul).clamp(0, 255);
      pixel.g = (pixel.g * gMul).clamp(0, 255);
      pixel.b = (pixel.b * bMul).clamp(0, 255);
    }
    return out;
  }

  static img.Image _applyVignette(img.Image src, double amount) {
    final cx = src.width / 2;
    final cy = src.height / 2;
    final maxDist = sqrt(cx * cx + cy * cy);
    for (int y = 0; y < src.height; y++) {
      for (int x = 0; x < src.width; x++) {
        final dx = x - cx;
        final dy = y - cy;
        final normDist = sqrt(dx * dx + dy * dy) / maxDist;
        final factor = (1.0 - (normDist * normDist * amount * 0.72)).clamp(0.25, 1.0);
        final p = src.getPixel(x, y);
        p.r = (p.r * factor).clamp(0, 255);
        p.g = (p.g * factor).clamp(0, 255);
        p.b = (p.b * factor).clamp(0, 255);
      }
    }
    return src;
  }

  static img.Image _applyGrain(img.Image src, double amount) {
    final rand = Random(42);
    final strength = (amount * 34).round();
    for (final pixel in src) {
      final noise = rand.nextInt(strength * 2 + 1) - strength;
      pixel.r = (pixel.r + noise).clamp(0, 255);
      pixel.g = (pixel.g + noise).clamp(0, 255);
      pixel.b = (pixel.b + noise).clamp(0, 255);
    }
    return src;
  }

  static img.Image _applyFrame(img.Image src, FrameStyle style) {
    final pad = (src.width * 0.045).round();
    final bottomExtra = style == FrameStyle.polaroid
        ? (src.height * 0.14).round()
        : (style == FrameStyle.filmStrip ? pad * 2 : pad);
    final bgColor = style == FrameStyle.filmStrip
        ? img.ColorRgb8(18, 18, 20)
        : img.ColorRgb8(248, 248, 246);

    final canvas = img.Image(
      width: src.width + pad * 2,
      height: src.height + pad + bottomExtra,
    );
    img.fill(canvas, color: bgColor);
    img.compositeImage(canvas, src, dstX: pad, dstY: pad);
    return canvas;
  }
}
