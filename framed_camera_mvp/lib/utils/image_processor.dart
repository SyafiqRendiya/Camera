import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import '../models/camera_models.dart';

class ImageProcessor {
  static Future<File> processAndRender({
    required File inputFile,
    required AspectRatioOption aspectRatio,
    required FilmLook look,
    required FrameStyle frameStyle,
    double grain = 0.12,
    double wbKelvin = 5500,
    bool docEnhance = false,
    bool tiltShift = false,
    bool portraitBokeh = false,
    double bokehStrength = 0.65,
    List<double>? customLutMatrix,
  }) async {
    final bytes = await inputFile.readAsBytes();
    img.Image? decoded = img.decodeImage(bytes);
    if (decoded == null) return inputFile;

    decoded = img.bakeOrientation(decoded);

    if (aspectRatio.value > 0) {
      decoded = _centerCropToAspect(decoded, aspectRatio.value);
    }

    if (customLutMatrix != null && customLutMatrix.length == 20) {
      _applyMatrix(decoded, customLutMatrix);
    } else if (look != FilmLook.clean) {
      _applyFilmLook(decoded, look);
    }

    if ((wbKelvin - 5500).abs() > 150) {
      _applyWhiteBalanceShift(decoded, wbKelvin);
    }

    if (docEnhance) {
      _applyDocumentScanEnhance(decoded);
    }

    if (tiltShift) {
      _applyTiltShiftBand(decoded);
    }

    if (portraitBokeh) {
      _applyRadialBokeh(decoded, strength: bokehStrength);
    }

    if (grain > 0.01 && !docEnhance) {
      _applyGrain(decoded, grain);
    }

    if (frameStyle != FrameStyle.none) {
      decoded = _applyFrame(decoded, frameStyle);
    }

    final dir = await getTemporaryDirectory();
    final outPath =
        '${dir.path}/framed_pro_${DateTime.now().millisecondsSinceEpoch}.jpg';
    final outFile = File(outPath);
    await outFile.writeAsBytes(Uint8List.fromList(img.encodeJpg(decoded, quality: 94)));
    return outFile;
  }

  /// Multi-frame averaging for Night / Long Exposure stacking
  static Future<File> stackFrames(List<File> frames, {bool boostShadows = false}) async {
    if (frames.isEmpty) throw Exception('No frames to stack');
    if (frames.length == 1) return frames.first;

    final firstBytes = await frames.first.readAsBytes();
    img.Image? base = img.decodeImage(firstBytes);
    if (base == null) return frames.first;
    base = img.bakeOrientation(base);

    final w = base.width;
    final h = base.height;
    final accR = Float64List(w * h);
    final accG = Float64List(w * h);
    final accB = Float64List(w * h);

    int used = 0;
    for (final f in frames) {
      final b = await f.readAsBytes();
      img.Image? im = img.decodeImage(b);
      if (im == null) continue;
      im = img.bakeOrientation(im);
      if (im.width != w || im.height != h) {
        im = img.copyResize(im, width: w, height: h);
      }
      int idx = 0;
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final p = im.getPixel(x, y);
          accR[idx] += p.r;
          accG[idx] += p.g;
          accB[idx] += p.b;
          idx++;
        }
      }
      used++;
    }

    if (used == 0) return frames.first;
    final gain = boostShadows ? 1.18 : 1.0;
    int idx = 0;
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final r = ((accR[idx] / used) * gain).round().clamp(0, 255);
        final g = ((accG[idx] / used) * gain).round().clamp(0, 255);
        final bl = ((accB[idx] / used) * gain).round().clamp(0, 255);
        base.setPixelRgb(x, y, r, g, bl);
        idx++;
      }
    }

    final dir = await getTemporaryDirectory();
    final outFile = File('${dir.path}/stacked_${DateTime.now().millisecondsSinceEpoch}.jpg');
    await outFile.writeAsBytes(Uint8List.fromList(img.encodeJpg(base, quality: 94)));
    return outFile;
  }

  /// Simple horizontal panorama stitcher for sequential shots
  static Future<File> stitchPanorama(List<File> frames) async {
    if (frames.isEmpty) throw Exception('No pano frames');
    if (frames.length == 1) return frames.first;

    final decodedList = <img.Image>[];
    for (final f in frames) {
      final b = await f.readAsBytes();
      final im = img.decodeImage(b);
      if (im != null) decodedList.add(img.bakeOrientation(im));
    }
    if (decodedList.isEmpty) return frames.first;

    final targetH = math.min(decodedList.first.height, 1280);
    final resized = decodedList.map((im) {
      final aspect = im.width / im.height;
      return img.copyResize(im, width: (targetH * aspect).round(), height: targetH);
    }).toList();

    final overlapFrac = 0.22;
    int totalW = resized.first.width;
    for (int i = 1; i < resized.length; i++) {
      totalW += (resized[i].width * (1.0 - overlapFrac)).round();
    }

    final canvas = img.Image(width: totalW, height: targetH);
    int curX = 0;
    for (int i = 0; i < resized.length; i++) {
      final part = resized[i];
      if (i == 0) {
        img.compositeImage(canvas, part, dstX: 0, dstY: 0);
        curX = part.width;
      } else {
        final overlap = (part.width * overlapFrac).round();
        final startX = curX - overlap;
        for (int y = 0; y < targetH; y++) {
          for (int x = 0; x < part.width; x++) {
            final dstX = startX + x;
            if (dstX < 0 || dstX >= totalW) continue;
            final p = part.getPixel(x, y);
            if (x < overlap) {
              final alpha = x / overlap;
              final bp = canvas.getPixel(dstX, y);
              final r = (bp.r * (1 - alpha) + p.r * alpha).round().clamp(0, 255);
              final g = (bp.g * (1 - alpha) + p.g * alpha).round().clamp(0, 255);
              final bl = (bp.b * (1 - alpha) + p.b * alpha).round().clamp(0, 255);
              canvas.setPixelRgb(dstX, y, r, g, bl);
            } else {
              canvas.setPixelRgb(dstX, y, p.r.toInt(), p.g.toInt(), p.b.toInt());
            }
          }
        }
        curX = startX + part.width;
      }
    }

    final dir = await getTemporaryDirectory();
    final outFile = File('${dir.path}/pano_${DateTime.now().millisecondsSinceEpoch}.jpg');
    await outFile.writeAsBytes(Uint8List.fromList(img.encodeJpg(canvas, quality: 92)));
    return outFile;
  }

  static img.Image _centerCropToAspect(img.Image src, double targetAspect) {
    final srcAspect = src.width / src.height;
    int cropW = src.width;
    int cropH = src.height;
    if (srcAspect > targetAspect) {
      cropW = (src.height * targetAspect).round();
    } else {
      cropH = (src.width / targetAspect).round();
    }
    final x = ((src.width - cropW) / 2).round().clamp(0, src.width - 1);
    final y = ((src.height - cropH) / 2).round().clamp(0, src.height - 1);
    return img.copyCrop(src, x: x, y: y, width: cropW, height: cropH);
  }

  static void _applyFilmLook(img.Image src, FilmLook look) {
    _applyMatrix(src, look.colorMatrix);
  }

  static void _applyMatrix(img.Image src, List<double> m) {
    for (int y = 0; y < src.height; y++) {
      for (int x = 0; x < src.width; x++) {
        final p = src.getPixel(x, y);
        final r = p.r.toDouble();
        final g = p.g.toDouble();
        final b = p.b.toDouble();
        final nr = (m[0] * r + m[1] * g + m[2] * b + m[4]).round().clamp(0, 255);
        final ng = (m[5] * r + m[6] * g + m[7] * b + m[9]).round().clamp(0, 255);
        final nb = (m[10] * r + m[11] * g + m[12] * b + m[14]).round().clamp(0, 255);
        src.setPixelRgb(x, y, nr, ng, nb);
      }
    }
  }

  static void _applyWhiteBalanceShift(img.Image src, double kelvin) {
    final shift = ((kelvin - 5500.0) / 3500.0).clamp(-1.0, 1.0);
    final rMul = 1.0 + shift * 0.16;
    final bMul = 1.0 - shift * 0.16;
    for (int y = 0; y < src.height; y++) {
      for (int x = 0; x < src.width; x++) {
        final p = src.getPixel(x, y);
        src.setPixelRgb(
          x,
          y,
          (p.r * rMul).round().clamp(0, 255),
          p.g.toInt(),
          (p.b * bMul).round().clamp(0, 255),
        );
      }
    }
  }

  static void _applyDocumentScanEnhance(img.Image src) {
    img.grayscale(src);
    img.adjustColor(src, contrast: 1.55, brightness: 1.18);
  }

  static void _applyTiltShiftBand(img.Image src) {
    final blurred = img.gaussianBlur(img.Image.from(src), radius: 6);
    final cy = src.height * 0.5;
    final band = src.height * 0.22;
    for (int y = 0; y < src.height; y++) {
      final dist = (y - cy).abs();
      final mix = ((dist - band) / (src.height * 0.20)).clamp(0.0, 1.0);
      if (mix <= 0.0) continue;
      for (int x = 0; x < src.width; x++) {
        final p = src.getPixel(x, y);
        final bp = blurred.getPixel(x, y);
        src.setPixelRgb(
          x,
          y,
          (p.r * (1 - mix) + bp.r * mix).round().clamp(0, 255),
          (p.g * (1 - mix) + bp.g * mix).round().clamp(0, 255),
          (p.b * (1 - mix) + bp.b * mix).round().clamp(0, 255),
        );
      }
    }
  }

  static void _applyRadialBokeh(img.Image src, {double strength = 0.65}) {
    final r = (2 + (strength.clamp(0.0, 1.0) * 12)).round();
    final blurred = img.gaussianBlur(img.Image.from(src), radius: r);
    final cx = src.width * 0.5;
    final cy = src.height * 0.46;
    final maxR = math.min(src.width, src.height) * 0.48;
    for (int y = 0; y < src.height; y++) {
      for (int x = 0; x < src.width; x++) {
        final dx = x - cx;
        final dy = y - cy;
        final dist = math.sqrt(dx * dx + dy * dy);
        final mix = ((dist - maxR * 0.6) / (maxR * 0.65)).clamp(0.0, 1.0);
        if (mix <= 0.0) continue;
        final p = src.getPixel(x, y);
        final bp = blurred.getPixel(x, y);
        src.setPixelRgb(
          x,
          y,
          (p.r * (1 - mix) + bp.r * mix).round().clamp(0, 255),
          (p.g * (1 - mix) + bp.g * mix).round().clamp(0, 255),
          (p.b * (1 - mix) + bp.b * mix).round().clamp(0, 255),
        );
      }
    }
  }

  static void _applyGrain(img.Image src, double amount) {
    final rng = math.Random(42);
    final strength = (amount * 26).round();
    if (strength <= 0) return;
    for (int y = 0; y < src.height; y++) {
      for (int x = 0; x < src.width; x++) {
        final n = rng.nextInt(strength * 2 + 1) - strength;
        final p = src.getPixel(x, y);
        src.setPixelRgb(
          x,
          y,
          (p.r + n).round().clamp(0, 255),
          (p.g + n).round().clamp(0, 255),
          (p.b + n).round().clamp(0, 255),
        );
      }
    }
  }

  static img.Image _applyFrame(img.Image src, FrameStyle style) {
    final pad = (math.min(src.width, src.height) * 0.04).round();
    switch (style) {
      case FrameStyle.none:
        return src;
      case FrameStyle.thinWhite:
        final out = img.Image(width: src.width + pad * 2, height: src.height + pad * 2);
        img.fill(out, color: img.ColorRgb8(250, 250, 250));
        img.compositeImage(out, src, dstX: pad, dstY: pad);
        return out;
      case FrameStyle.polaroid:
        final bottom = (pad * 4.2).round();
        final out = img.Image(width: src.width + pad * 2, height: src.height + pad + bottom);
        img.fill(out, color: img.ColorRgb8(248, 246, 241));
        img.compositeImage(out, src, dstX: pad, dstY: pad);
        return out;
      case FrameStyle.filmStrip:
        final out = img.Image(width: src.width + pad * 2, height: src.height + pad * 2);
        img.fill(out, color: img.ColorRgb8(18, 18, 20));
        img.compositeImage(out, src, dstX: pad, dstY: pad);
        return out;
    }
  }
}
