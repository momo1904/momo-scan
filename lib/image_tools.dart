import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// Filters that can be applied to a scanned page.
enum PageFilter { original, grayscale, blackAndWhite, enhanced }

extension PageFilterLabel on PageFilter {
  String get label {
    switch (this) {
      case PageFilter.original:
        return 'Original';
      case PageFilter.grayscale:
        return 'Grayscale';
      case PageFilter.blackAndWhite:
        return 'B & W';
      case PageFilter.enhanced:
        return 'Enhanced';
    }
  }
}

/// Compression presets for PDF export.
enum PdfQuality { high, medium, low }

extension PdfQualitySpec on PdfQuality {
  String get label {
    switch (this) {
      case PdfQuality.high:
        return 'High quality';
      case PdfQuality.medium:
        return 'Standard (WhatsApp)';
      case PdfQuality.low:
        return 'Small size';
    }
  }

  int get maxDimension {
    switch (this) {
      case PdfQuality.high:
        return 2400;
      case PdfQuality.medium:
        return 1654; // ~200 DPI A4 height
      case PdfQuality.low:
        return 1240; // ~150 DPI A4 height
    }
  }

  int get jpegQuality {
    switch (this) {
      case PdfQuality.high:
        return 88;
      case PdfQuality.medium:
        return 78;
      case PdfQuality.low:
        return 62;
    }
  }
}

/// Normalized 2D point in `[0.0, 1.0]` image space.
class QuadPoint {
  final double x;
  final double y;

  const QuadPoint(this.x, this.y);

  QuadPoint clamped() => QuadPoint(x.clamp(0.0, 1.0), y.clamp(0.0, 1.0));

  QuadPoint rotated90CW() => QuadPoint(1.0 - y, x);
}

/// Four-corner crop region in clockwise order: TL, TR, BR, BL.
class CropQuad {
  final QuadPoint topLeft;
  final QuadPoint topRight;
  final QuadPoint bottomRight;
  final QuadPoint bottomLeft;

  const CropQuad({
    required this.topLeft,
    required this.topRight,
    required this.bottomRight,
    required this.bottomLeft,
  });

  static const CropQuad full = CropQuad(
    topLeft: QuadPoint(0.0, 0.0),
    topRight: QuadPoint(1.0, 0.0),
    bottomRight: QuadPoint(1.0, 1.0),
    bottomLeft: QuadPoint(0.0, 1.0),
  );

  List<QuadPoint> get corners => [topLeft, topRight, bottomRight, bottomLeft];

  bool get isFull {
    const eps = 1e-3;
    return (topLeft.x).abs() < eps &&
        (topLeft.y).abs() < eps &&
        (topRight.x - 1.0).abs() < eps &&
        (topRight.y).abs() < eps &&
        (bottomRight.x - 1.0).abs() < eps &&
        (bottomRight.y - 1.0).abs() < eps &&
        (bottomLeft.x).abs() < eps &&
        (bottomLeft.y - 1.0).abs() < eps;
  }

  /// Rotates the quad 90 degrees clockwise while keeping corner labels aligned
  /// with visual top-left, top-right, bottom-right, bottom-left.
  CropQuad rotated90CW() {
    return CropQuad(
      topLeft: bottomLeft.rotated90CW(),
      topRight: topLeft.rotated90CW(),
      bottomRight: topRight.rotated90CW(),
      bottomLeft: bottomRight.rotated90CW(),
    );
  }
}

/// Upright original and fast preview buffers generated when importing a page.
class PreparedPage {
  final Uint8List originalBytes;
  final Uint8List previewBytes;
  final int previewWidth;
  final int previewHeight;
  final CropQuad? detectedQuad;

  const PreparedPage({
    required this.originalBytes,
    required this.previewBytes,
    required this.previewWidth,
    required this.previewHeight,
    this.detectedQuad,
  });
}

/// Image processing helpers built on the `image` package.
class ImageTools {
  /// Decodes [rawBytes], bakes EXIF orientation once, caps full-res memory
  /// safely for low-RAM devices at [originalMaxDimension], builds a fast
  /// preview buffer capped at [previewMaxDimension], and detects document quad.
  static PreparedPage? preparePage(
    Uint8List rawBytes, {
    int originalMaxDimension = 2800,
    int previewMaxDimension = 1280,
  }) {
    final decoded = img.decodeImage(rawBytes);
    if (decoded == null) return null;

    final oriented = _resizeMaxDim(
      img.bakeOrientation(decoded),
      originalMaxDimension,
    );
    final originalBytes = Uint8List.fromList(
      img.encodeJpg(oriented, quality: 92),
    );

    final previewImage = _resizeMaxDim(oriented, previewMaxDimension);
    final previewBytes = identical(previewImage, oriented)
        ? originalBytes
        : Uint8List.fromList(img.encodeJpg(previewImage, quality: 86));

    final detectedQuad = detectDocumentQuadFromImage(previewImage);

    return PreparedPage(
      originalBytes: originalBytes,
      previewBytes: previewBytes,
      previewWidth: previewImage.width,
      previewHeight: previewImage.height,
      detectedQuad: detectedQuad,
    );
  }

  /// Non-destructively renders a page from [sourceBytes] by applying rotation,
  /// perspective crop, optional downscale, and [filter].
  static Uint8List? renderPage(
    Uint8List sourceBytes, {
    int quarterTurns = 0,
    CropQuad quad = CropQuad.full,
    PageFilter filter = PageFilter.original,
    int? maxDimension,
    int jpegQuality = 88,
  }) {
    final decoded = img.decodeImage(sourceBytes);
    if (decoded == null) return null;

    // If no edits at all and no resize requested, return source directly when
    // original filter is selected to preserve exact bytes.
    final turns = quarterTurns % 4;
    if (turns == 0 &&
        quad.isFull &&
        filter == PageFilter.original &&
        maxDimension == null) {
      return sourceBytes;
    }

    var working = decoded;
    if (turns != 0) {
      working = img.copyRotate(working, angle: turns * 90);
    }

    if (!quad.isFull) {
      working = _perspectiveCropImage(
        working,
        quad,
        maxOutputDimension: maxDimension,
      );
    } else if (maxDimension != null) {
      working = _resizeMaxDim(working, maxDimension);
    }

    working = _applyFilterToImage(working, filter);
    return Uint8List.fromList(img.encodeJpg(working, quality: jpegQuality));
  }

  /// Applies [filter] to [bytes] and returns encoded JPEG bytes.
  static Uint8List? applyFilter(Uint8List bytes, PageFilter filter) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    if (filter == PageFilter.original) return bytes;
    final result = _applyFilterToImage(decoded, filter);
    return Uint8List.fromList(img.encodeJpg(result, quality: 88));
  }

  /// Rotates [bytes] 90 degrees clockwise.
  static Uint8List? rotate90(Uint8List bytes) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    return Uint8List.fromList(
      img.encodeJpg(img.copyRotate(decoded, angle: 90), quality: 88),
    );
  }

  /// Detects a document quadrilateral in [bytes], or returns null if uncertain.
  static CropQuad? detectDocumentQuad(Uint8List bytes) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    return detectDocumentQuadFromImage(decoded);
  }

  /// Pure-Dart document boundary detector operating on an already-decoded image.
  static CropQuad? detectDocumentQuadFromImage(img.Image image) {
    if (image.width < 32 || image.height < 32) return null;

    final small = _resizeMaxDim(image, 180);
    final w = small.width;
    final h = small.height;
    final n = w * h;
    if (w < 24 || h < 24) return null;

    final rArr = Float32List(n);
    final gArr = Float32List(n);
    final bArr = Float32List(n);
    final lum = Float32List(n);

    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = small.getPixel(x, y);
        final idx = y * w + x;
        final r = p.r.toDouble();
        final g = p.g.toDouble();
        final b = p.b.toDouble();
        rArr[idx] = r;
        gArr[idx] = g;
        bArr[idx] = b;
        lum[idx] = 0.299 * r + 0.587 * g + 0.114 * b;
      }
    }

    // Morphological closing (dilate then erode) erases text strokes inside the
    // page while keeping the outer paper-to-background boundary sharp.
    var closedLum = _morphFilter(lum, w, h, isMax: true, passes: 2);
    closedLum = _morphFilter(closedLum, w, h, isMax: false, passes: 2);
    var closedR = _morphFilter(rArr, w, h, isMax: true, passes: 2);
    closedR = _morphFilter(closedR, w, h, isMax: false, passes: 2);
    var closedG = _morphFilter(gArr, w, h, isMax: true, passes: 2);
    closedG = _morphFilter(closedG, w, h, isMax: false, passes: 2);
    var closedB = _morphFilter(bArr, w, h, isMax: true, passes: 2);
    closedB = _morphFilter(closedB, w, h, isMax: false, passes: 2);

    // Sobel gradient magnitude on the text-free closed luminance.
    final grad = Float32List(n);
    var maxGrad = 0.0;
    for (var y = 1; y < h - 1; y++) {
      for (var x = 1; x < w - 1; x++) {
        final tl = closedLum[(y - 1) * w + (x - 1)];
        final tc = closedLum[(y - 1) * w + x];
        final tr = closedLum[(y - 1) * w + (x + 1)];
        final ml = closedLum[y * w + (x - 1)];
        final mr = closedLum[y * w + (x + 1)];
        final bl = closedLum[(y + 1) * w + (x - 1)];
        final bc = closedLum[(y + 1) * w + x];
        final br = closedLum[(y + 1) * w + (x + 1)];
        final gx = -tl + tr - 2 * ml + 2 * mr - bl + br;
        final gy = -tl - 2 * tc - tr + bl + 2 * bc + br;
        final mag = math.sqrt(gx * gx + gy * gy);
        grad[y * w + x] = mag;
        if (mag > maxGrad) maxGrad = mag;
      }
    }
    if (maxGrad < 18.0) return null;

    // Sample the center 24% patch and take the upper-half luminance median as
    // the paper reference color.
    final cx0 = (w * 0.38).round().clamp(1, w - 2);
    final cx1 = (w * 0.62).round().clamp(cx0 + 1, w - 1);
    final cy0 = (h * 0.38).round().clamp(1, h - 2);
    final cy1 = (h * 0.62).round().clamp(cy0 + 1, h - 1);

    final samples = <int>[];
    for (var y = cy0; y <= cy1; y++) {
      for (var x = cx0; x <= cx1; x++) {
        samples.add(y * w + x);
      }
    }
    samples.sort((a, b) => closedLum[a].compareTo(closedLum[b]));
    final refIdx = samples[(samples.length * 0.72).floor()];
    final seedR = closedR[refIdx];
    final seedG = closedG[refIdx];
    final seedB = closedB[refIdx];
    final seedLum = closedLum[refIdx];

    // Flood-fill the paper region using local continuity + edge barriers.
    final visited = Uint8List(n);
    final queue = Queue<int>();
    for (final idx in samples) {
      final cDist = ((closedR[idx] - seedR).abs() +
              (closedG[idx] - seedG).abs() +
              (closedB[idx] - seedB).abs()) /
          3.0;
      if (cDist < 24.0 && visited[idx] == 0) {
        visited[idx] = 1;
        queue.add(idx);
      }
    }
    if (queue.isEmpty) {
      visited[refIdx] = 1;
      queue.add(refIdx);
    }

    final strongEdge = math.max(42.0, maxGrad * 0.24);
    const dx = [1, -1, 0, 0];
    const dy = [0, 0, 1, -1];
    var areaCount = 0;

    while (queue.isNotEmpty) {
      final curr = queue.removeFirst();
      areaCount++;
      final cx = curr % w;
      final cy = curr ~/ w;

      for (var k = 0; k < 4; k++) {
        final nx = cx + dx[k];
        final ny = cy + dy[k];
        if (nx < 0 || nx >= w || ny < 0 || ny >= h) continue;
        final nIdx = ny * w + nx;
        if (visited[nIdx] != 0) continue;

        final stepDist = ((closedR[nIdx] - closedR[curr]).abs() +
                (closedG[nIdx] - closedG[curr]).abs() +
                (closedB[nIdx] - closedB[curr]).abs()) /
            3.0;
        final globalDist = ((closedR[nIdx] - seedR).abs() +
                (closedG[nIdx] - seedG).abs() +
                (closedB[nIdx] - seedB).abs()) /
            3.0;

        final closeToSeed = globalDist < 16.0;
        final crossesBarrier = grad[nIdx] > strongEdge && !closeToSeed;
        final withinPaper = globalDist < 85.0 &&
            closedLum[nIdx] >= seedLum * 0.42 &&
            stepDist < 14.0;

        if (!crossesBarrier && withinPaper) {
          visited[nIdx] = 1;
          queue.add(nIdx);
        }
      }
    }

    final areaRatio = areaCount / n;
    if (areaRatio < 0.16 || areaRatio > 0.94) return null;

    // Collect boundary points of the filled paper region.
    final boundary = <QuadPoint>[];
    var borderTouch = 0;
    final perimeter = 2 * w + 2 * h;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final idx = y * w + x;
        if (visited[idx] == 0) continue;
        final onEdge = x == 0 || x == w - 1 || y == 0 || y == h - 1;
        if (onEdge) {
          borderTouch++;
          boundary.add(QuadPoint(x.toDouble(), y.toDouble()));
          continue;
        }
        if (visited[idx - 1] == 0 ||
            visited[idx + 1] == 0 ||
            visited[idx - w] == 0 ||
            visited[idx + w] == 0) {
          boundary.add(QuadPoint(x.toDouble(), y.toDouble()));
        }
      }
    }

    if (borderTouch > perimeter * 0.80 || boundary.length < 16) return null;

    final hull = _convexHull(boundary);
    if (hull.length < 4) return null;

    final quadPts = _reduceToQuad(hull);
    if (quadPts.length != 4) return null;

    final ordered = _orderQuadClockwise(quadPts);
    if (!_isValidDocumentQuad(ordered, w.toDouble(), h.toDouble())) {
      return null;
    }

    final invW = 1.0 / (w - 1);
    final invH = 1.0 / (h - 1);
    return CropQuad(
      topLeft: QuadPoint(ordered[0].x * invW, ordered[0].y * invH).clamped(),
      topRight: QuadPoint(ordered[1].x * invW, ordered[1].y * invH).clamped(),
      bottomRight:
          QuadPoint(ordered[2].x * invW, ordered[2].y * invH).clamped(),
      bottomLeft: QuadPoint(ordered[3].x * invW, ordered[3].y * invH).clamped(),
    );
  }

  static img.Image _resizeMaxDim(img.Image src, int maxDim) {
    final longest = math.max(src.width, src.height);
    if (longest <= maxDim) return src;
    if (src.width >= src.height) {
      return img.copyResize(
        src,
        width: maxDim,
        interpolation: img.Interpolation.linear,
      );
    }
    return img.copyResize(
      src,
      height: maxDim,
      interpolation: img.Interpolation.linear,
    );
  }

  static img.Image _applyFilterToImage(img.Image src, PageFilter filter) {
    switch (filter) {
      case PageFilter.original:
        return src;
      case PageFilter.grayscale:
        return _cleanGrayscale(src);
      case PageFilter.blackAndWhite:
        return _adaptiveBlackAndWhite(src);
      case PageFilter.enhanced:
        return _magicEnhanced(src);
    }
  }

  /// Adaptive document scan filter:
  /// 1. Estimate local paper illumination on a downscaled grid via dilation + blur.
  /// 2. Normalize luminance by local background to eliminate shadows.
  /// 3. Apply integral-image local adaptive threshold with anti-aliased ramp.
  static img.Image _adaptiveBlackAndWhite(img.Image src) {
    final w = src.width;
    final h = src.height;
    final n = w * h;
    if (w < 8 || h < 8) {
      return img.luminanceThreshold(img.grayscale(src), threshold: 0.55);
    }

    final lum = Float32List(n);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = src.getPixel(x, y);
        lum[y * w + x] = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
      }
    }

    final bg = _estimateBackground(lum, w, h);
    final norm = Float32List(n);
    for (var i = 0; i < n; i++) {
      final b = math.max(bg[i], 18.0);
      norm[i] = ((lum[i] / b) * 255.0).clamp(0.0, 255.0);
    }

    // Build summed-area table (integral image) for O(1) local block means.
    final stride = w + 1;
    final sat = Float64List((w + 1) * (h + 1));
    for (var y = 0; y < h; y++) {
      var rowSum = 0.0;
      final rowOff = (y + 1) * stride;
      final prevOff = y * stride;
      final imgOff = y * w;
      for (var x = 0; x < w; x++) {
        rowSum += norm[imgOff + x];
        sat[rowOff + x + 1] = sat[prevOff + x + 1] + rowSum;
      }
    }

    final radius = math.max(12, math.min(w, h) ~/ 28);
    final out = img.Image(width: w, height: h);

    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h - 1, y + radius);
      final r1 = (y1 + 1) * stride;
      final r0 = y0 * stride;
      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - radius);
        final x1 = math.min(w - 1, x + radius);
        final sum = sat[r1 + x1 + 1] -
            sat[r0 + x1 + 1] -
            sat[r1 + x0] +
            sat[r0 + x0];
        final count = (x1 - x0 + 1) * (y1 - y0 + 1);
        final localMean = sum / count;

        // Require pixels to be both darker than local neighborhood and below
        // bright paper white so blank margins stay completely clean.
        final thresh = math.min(localMean - 13.0, 218.0);
        final v = norm[y * w + x];

        int bw;
        if (v >= thresh + 6.0) {
          bw = 255;
        } else if (v <= thresh - 16.0) {
          bw = 0;
        } else {
          bw = (((v - (thresh - 16.0)) / 22.0) * 255.0)
              .round()
              .clamp(0, 255);
        }
        out.setPixelRgb(x, y, bw, bw, bw);
      }
    }
    return out;
  }

  /// Shadow-normalized crisp grayscale scan + subtle unsharp mask.
  static img.Image _cleanGrayscale(img.Image src) {
    final w = src.width;
    final h = src.height;
    final n = w * h;
    if (w < 8 || h < 8) return img.grayscale(src);

    final lum = Float32List(n);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = src.getPixel(x, y);
        lum[y * w + x] = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
      }
    }

    final bg = _estimateBackground(lum, w, h);
    final norm = Float32List(n);
    for (var i = 0; i < n; i++) {
      final b = math.max(bg[i], 20.0);
      final v = (lum[i] / b) * 252.0;
      // Gentle contrast stretch lifting paper to white while darkening ink.
      norm[i] = ((v - 135.0) * 1.22 + 145.0).clamp(0.0, 255.0);
    }

    final blurred = _boxBlur3x3(norm, w, h);
    final out = img.Image(width: w, height: h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final idx = y * w + x;
        final sharpened =
            (norm[idx] + 0.35 * (norm[idx] - blurred[idx])).round().clamp(0, 255);
        out.setPixelRgb(x, y, sharpened, sharpened, sharpened);
      }
    }
    return out;
  }

  /// CamScanner-style Magic Color: whitens paper background while keeping
  /// colored pens/highlights vivid and sharpening text edges.
  static img.Image _magicEnhanced(img.Image src) {
    final w = src.width;
    final h = src.height;
    final n = w * h;
    if (w < 8 || h < 8) {
      return img.adjustColor(src, contrast: 1.35, brightness: 1.05);
    }

    final rArr = Float32List(n);
    final gArr = Float32List(n);
    final bArr = Float32List(n);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = src.getPixel(x, y);
        final idx = y * w + x;
        rArr[idx] = p.r.toDouble();
        gArr[idx] = p.g.toDouble();
        bArr[idx] = p.b.toDouble();
      }
    }

    final bgR = _estimateBackground(rArr, w, h);
    final bgG = _estimateBackground(gArr, w, h);
    final bgB = _estimateBackground(bArr, w, h);

    final nr = Float32List(n);
    final ng = Float32List(n);
    final nb = Float32List(n);

    for (var i = 0; i < n; i++) {
      var r = (rArr[i] / math.max(bgR[i], 22.0)) * 252.0;
      var g = (gArr[i] / math.max(bgG[i], 22.0)) * 252.0;
      var b = (bArr[i] / math.max(bgB[i], 22.0)) * 252.0;

      // Mild contrast + saturation boost on ink, clamping paper cleanly to white.
      r = ((r - 132.0) * 1.24 + 142.0).clamp(0.0, 255.0);
      g = ((g - 132.0) * 1.24 + 142.0).clamp(0.0, 255.0);
      b = ((b - 132.0) * 1.24 + 142.0).clamp(0.0, 255.0);

      final avg = (r + g + b) / 3.0;
      if (avg > 234.0 &&
          (r - g).abs() < 12.0 &&
          (g - b).abs() < 12.0 &&
          (r - b).abs() < 12.0) {
        r = 255.0;
        g = 255.0;
        b = 255.0;
      } else {
        // Preserve/boost ink saturation slightly.
        r = (avg + (r - avg) * 1.18).clamp(0.0, 255.0);
        g = (avg + (g - avg) * 1.18).clamp(0.0, 255.0);
        b = (avg + (b - avg) * 1.18).clamp(0.0, 255.0);
      }

      nr[i] = r;
      ng[i] = g;
      nb[i] = b;
    }

    final br = _boxBlur3x3(nr, w, h);
    final bg = _boxBlur3x3(ng, w, h);
    final bb = _boxBlur3x3(nb, w, h);

    final out = img.Image(width: w, height: h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final idx = y * w + x;
        final fr = (nr[idx] + 0.45 * (nr[idx] - br[idx])).round().clamp(0, 255);
        final fg = (ng[idx] + 0.45 * (ng[idx] - bg[idx])).round().clamp(0, 255);
        final fb = (nb[idx] + 0.45 * (nb[idx] - bb[idx])).round().clamp(0, 255);
        out.setPixelRgb(x, y, fr, fg, fb);
      }
    }
    return out;
  }

  /// Estimates smooth paper background illumination by downsampling, running
  /// 3x3 morphological dilation (ignoring dark ink), smoothing, and upsampling.
  static Float32List _estimateBackground(Float32List data, int w, int h) {
    const targetMax = 96;
    final longest = math.max(w, h);
    final scale = longest > targetMax ? targetMax / longest : 1.0;
    final gw = math.max(8, (w * scale).round());
    final gh = math.max(8, (h * scale).round());

    final grid = Float32List(gw * gh);
    final sxStep = w / gw;
    final syStep = h / gh;

    for (var gy = 0; gy < gh; gy++) {
      final y0 = (gy * syStep).floor().clamp(0, h - 1);
      final y1 = (((gy + 1) * syStep).ceil() - 1).clamp(y0, h - 1);
      for (var gx = 0; gx < gw; gx++) {
        final x0 = (gx * sxStep).floor().clamp(0, w - 1);
        final x1 = (((gx + 1) * sxStep).ceil() - 1).clamp(x0, w - 1);
        var maxVal = 0.0;
        for (var y = y0; y <= y1; y++) {
          for (var x = x0; x <= x1; x++) {
            final v = data[y * w + x];
            if (v > maxVal) maxVal = v;
          }
        }
        grid[gy * gw + gx] = maxVal;
      }
    }

    var smooth = _morphFilter(grid, gw, gh, isMax: true, passes: 2);
    smooth = _boxBlur3x3(smooth, gw, gh);
    smooth = _boxBlur3x3(smooth, gw, gh);

    // Bilinear upsample back to (w, h).
    final out = Float32List(w * h);
    final rx = w > 1 ? (gw - 1) / (w - 1) : 0.0;
    final ry = h > 1 ? (gh - 1) / (h - 1) : 0.0;
    for (var y = 0; y < h; y++) {
      final fy = y * ry;
      final iy = fy.floor().clamp(0, gh - 1);
      final iy1 = math.min(gh - 1, iy + 1);
      final dy = fy - iy;
      for (var x = 0; x < w; x++) {
        final fx = x * rx;
        final ix = fx.floor().clamp(0, gw - 1);
        final ix1 = math.min(gw - 1, ix + 1);
        final dx = fx - ix;

        final v00 = smooth[iy * gw + ix];
        final v10 = smooth[iy * gw + ix1];
        final v01 = smooth[iy1 * gw + ix];
        final v11 = smooth[iy1 * gw + ix1];
        final top = v00 + (v10 - v00) * dx;
        final bot = v01 + (v11 - v01) * dx;
        out[y * w + x] = top + (bot - top) * dy;
      }
    }
    return out;
  }

  static Float32List _morphFilter(
    Float32List src,
    int w,
    int h, {
    required bool isMax,
    int passes = 1,
  }) {
    var curr = src;
    for (var p = 0; p < passes; p++) {
      final next = Float32List(w * h);
      for (var y = 0; y < h; y++) {
        final y0 = math.max(0, y - 1);
        final y1 = math.min(h - 1, y + 1);
        for (var x = 0; x < w; x++) {
          final x0 = math.max(0, x - 1);
          final x1 = math.min(w - 1, x + 1);
          var best = curr[y * w + x];
          for (var ny = y0; ny <= y1; ny++) {
            for (var nx = x0; nx <= x1; nx++) {
              final v = curr[ny * w + nx];
              if (isMax ? v > best : v < best) best = v;
            }
          }
          next[y * w + x] = best;
        }
      }
      curr = next;
    }
    return curr;
  }

  static Float32List _boxBlur3x3(Float32List src, int w, int h) {
    final out = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      final y0 = math.max(0, y - 1);
      final y1 = math.min(h - 1, y + 1);
      for (var x = 0; x < w; x++) {
        final x0 = math.max(0, x - 1);
        final x1 = math.min(w - 1, x + 1);
        var sum = 0.0;
        var count = 0;
        for (var ny = y0; ny <= y1; ny++) {
          for (var nx = x0; nx <= x1; nx++) {
            sum += src[ny * w + nx];
            count++;
          }
        }
        out[y * w + x] = sum / count;
      }
    }
    return out;
  }

  /// Warps [quad] from [src] to a straightened rectangle using projective homography.
  static img.Image _perspectiveCropImage(
    img.Image src,
    CropQuad quad, {
    int? maxOutputDimension,
  }) {
    final srcW = src.width;
    final srcH = src.height;
    final maxX = (srcW - 1).toDouble();
    final maxY = (srcH - 1).toDouble();

    final x0 = quad.topLeft.x * maxX;
    final y0 = quad.topLeft.y * maxY;
    final x1 = quad.topRight.x * maxX;
    final y1 = quad.topRight.y * maxY;
    final x2 = quad.bottomRight.x * maxX;
    final y2 = quad.bottomRight.y * maxY;
    final x3 = quad.bottomLeft.x * maxX;
    final y3 = quad.bottomLeft.y * maxY;

    final topW = _hypot(x1 - x0, y1 - y0);
    final botW = _hypot(x2 - x3, y2 - y3);
    final leftH = _hypot(x3 - x0, y3 - y0);
    final rightH = _hypot(x2 - x1, y2 - y1);

    var dstW = math.max(16, math.max(topW, botW).round());
    var dstH = math.max(16, math.max(leftH, rightH).round());

    if (maxOutputDimension != null) {
      final longest = math.max(dstW, dstH);
      if (longest > maxOutputDimension) {
        final s = maxOutputDimension / longest;
        dstW = math.max(16, (dstW * s).round());
        dstH = math.max(16, (dstH * s).round());
      }
    }

    final du = (dstW - 1).toDouble();
    final dv = (dstH - 1).toDouble();

    final h = _solveHomography(
      srcPoints: [
        QuadPoint(0, 0),
        QuadPoint(du, 0),
        QuadPoint(du, dv),
        QuadPoint(0, dv),
      ],
      dstPoints: [
        QuadPoint(x0, y0),
        QuadPoint(x1, y1),
        QuadPoint(x2, y2),
        QuadPoint(x3, y3),
      ],
    );
    if (h == null) {
      return maxOutputDimension != null
          ? _resizeMaxDim(src, maxOutputDimension)
          : src;
    }

    final h0 = h[0], h1 = h[1], h2 = h[2];
    final h3 = h[3], h4 = h[4], h5 = h[5];
    final h6 = h[6], h7 = h[7];

    final out = img.Image(width: dstW, height: dstH);
    for (var v = 0; v < dstH; v++) {
      for (var u = 0; u < dstW; u++) {
        final denom = h6 * u + h7 * v + 1.0;
        if (denom.abs() < 1e-8) continue;
        final sx = ((h0 * u + h1 * v + h2) / denom).clamp(0.0, maxX);
        final sy = ((h3 * u + h4 * v + h5) / denom).clamp(0.0, maxY);

        final ix = sx.floor();
        final iy = sy.floor();
        final ix1 = math.min(srcW - 1, ix + 1);
        final iy1 = math.min(srcH - 1, iy + 1);
        final fx = sx - ix;
        final fy = sy - iy;

        final p00 = src.getPixel(ix, iy);
        final p10 = src.getPixel(ix1, iy);
        final p01 = src.getPixel(ix, iy1);
        final p11 = src.getPixel(ix1, iy1);

        final w00 = (1.0 - fx) * (1.0 - fy);
        final w10 = fx * (1.0 - fy);
        final w01 = (1.0 - fx) * fy;
        final w11 = fx * fy;

        final r = (p00.r * w00 + p10.r * w10 + p01.r * w01 + p11.r * w11)
            .round()
            .clamp(0, 255);
        final g = (p00.g * w00 + p10.g * w10 + p01.g * w01 + p11.g * w11)
            .round()
            .clamp(0, 255);
        final b = (p00.b * w00 + p10.b * w10 + p01.b * w01 + p11.b * w11)
            .round()
            .clamp(0, 255);
        out.setPixelRgb(u, v, r, g, b);
      }
    }
    return out;
  }

  /// Solves the 8x8 linear system for projective homography mapping
  /// [srcPoints] -> [dstPoints].
  static List<double>? _solveHomography({
    required List<QuadPoint> srcPoints,
    required List<QuadPoint> dstPoints,
  }) {
    final a = List.generate(8, (_) => List<double>.filled(9, 0.0));
    for (var i = 0; i < 4; i++) {
      final u = srcPoints[i].x;
      final v = srcPoints[i].y;
      final x = dstPoints[i].x;
      final y = dstPoints[i].y;

      final r1 = a[2 * i];
      r1[0] = u;
      r1[1] = v;
      r1[2] = 1.0;
      r1[6] = -x * u;
      r1[7] = -x * v;
      r1[8] = x;

      final r2 = a[2 * i + 1];
      r2[3] = u;
      r2[4] = v;
      r2[5] = 1.0;
      r2[6] = -y * u;
      r2[7] = -y * v;
      r2[8] = y;
    }

    for (var col = 0; col < 8; col++) {
      var pivotRow = col;
      var maxVal = a[col][col].abs();
      for (var row = col + 1; row < 8; row++) {
        final v = a[row][col].abs();
        if (v > maxVal) {
          maxVal = v;
          pivotRow = row;
        }
      }
      if (maxVal < 1e-10) return null;
      if (pivotRow != col) {
        final tmp = a[col];
        a[col] = a[pivotRow];
        a[pivotRow] = tmp;
      }

      final pivot = a[col][col];
      for (var j = col; j < 9; j++) {
        a[col][j] /= pivot;
      }
      for (var row = 0; row < 8; row++) {
        if (row == col) continue;
        final factor = a[row][col];
        if (factor == 0.0) continue;
        for (var j = col; j < 9; j++) {
          a[row][j] -= factor * a[col][j];
        }
      }
    }

    return List<double>.generate(8, (i) => a[i][8]);
  }

  static List<QuadPoint> _convexHull(List<QuadPoint> pts) {
    final sorted = List<QuadPoint>.from(pts)
      ..sort((a, b) {
        final cmpX = a.x.compareTo(b.x);
        return cmpX != 0 ? cmpX : a.y.compareTo(b.y);
      });

    double cross(QuadPoint o, QuadPoint a, QuadPoint b) =>
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);

    final lower = <QuadPoint>[];
    for (final p in sorted) {
      while (lower.length >= 2 &&
          cross(lower[lower.length - 2], lower.last, p) <= 0) {
        lower.removeLast();
      }
      lower.add(p);
    }

    final upper = <QuadPoint>[];
    for (final p in sorted.reversed) {
      while (upper.length >= 2 &&
          cross(upper[upper.length - 2], upper.last, p) <= 0) {
        upper.removeLast();
      }
      upper.add(p);
    }

    lower.removeLast();
    upper.removeLast();
    return [...lower, ...upper];
  }

  /// Reduces a convex polygon to 4 corners by iteratively removing the vertex
  /// with the smallest triangle area (Visvalingam-Whyatt).
  static List<QuadPoint> _reduceToQuad(List<QuadPoint> hull) {
    final poly = List<QuadPoint>.from(hull);
    while (poly.length > 4) {
      var minArea = double.infinity;
      var removeIdx = 0;
      final m = poly.length;
      for (var i = 0; i < m; i++) {
        final prev = poly[(i - 1 + m) % m];
        final curr = poly[i];
        final next = poly[(i + 1) % m];
        final area = ((prev.x * (curr.y - next.y) +
                    curr.x * (next.y - prev.y) +
                    next.x * (prev.y - curr.y)) *
                0.5)
            .abs();
        if (area < minArea) {
          minArea = area;
          removeIdx = i;
        }
      }
      poly.removeAt(removeIdx);
    }
    return poly;
  }

  /// Orders 4 points clockwise in screen coordinates (y down): TL, TR, BR, BL.
  static List<QuadPoint> _orderQuadClockwise(List<QuadPoint> pts) {
    final cx = pts.fold<double>(0.0, (s, p) => s + p.x) / 4.0;
    final cy = pts.fold<double>(0.0, (s, p) => s + p.y) / 4.0;

    final sorted = List<QuadPoint>.from(pts)
      ..sort((a, b) {
        final angA = math.atan2(a.y - cy, a.x - cx);
        final angB = math.atan2(b.y - cy, b.x - cx);
        return angA.compareTo(angB);
      });

    // Pick vertex closest to (0, 0) as topLeft, keeping clockwise cycle.
    var tlIdx = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < 4; i++) {
      final d = sorted[i].x * sorted[i].x + sorted[i].y * sorted[i].y;
      if (d < bestDist) {
        bestDist = d;
        tlIdx = i;
      }
    }
    return [
      sorted[tlIdx],
      sorted[(tlIdx + 1) % 4],
      sorted[(tlIdx + 2) % 4],
      sorted[(tlIdx + 3) % 4],
    ];
  }

  static bool _isValidDocumentQuad(
    List<QuadPoint> q,
    double w,
    double h,
  ) {
    // Shoelace area.
    var area = 0.0;
    for (var i = 0; i < 4; i++) {
      final a = q[i];
      final b = q[(i + 1) % 4];
      area += a.x * b.y - b.x * a.y;
    }
    area = area.abs() * 0.5;
    final ratio = area / (w * h);
    if (ratio < 0.16 || ratio > 0.96) return false;

    // Validate interior angles are reasonable for a rectangular document.
    for (var i = 0; i < 4; i++) {
      final prev = q[(i + 3) % 4];
      final curr = q[i];
      final next = q[(i + 1) % 4];
      final v1x = prev.x - curr.x;
      final v1y = prev.y - curr.y;
      final v2x = next.x - curr.x;
      final v2y = next.y - curr.y;
      final len1 = _hypot(v1x, v1y);
      final len2 = _hypot(v2x, v2y);
      if (len1 < w * 0.12 && len1 < h * 0.12) return false;
      if (len2 < w * 0.12 && len2 < h * 0.12) return false;
      final cosAng = ((v1x * v2x + v1y * v2y) / (len1 * len2)).clamp(-1.0, 1.0);
      final deg = math.acos(cosAng) * 180.0 / math.pi;
      if (deg < 42.0 || deg > 138.0) return false;
    }
    return true;
  }

  static double _hypot(double dx, double dy) => math.sqrt(dx * dx + dy * dy);
}

/// Builds a multi-page PDF (A4, one page image per PDF page).
class PdfBuilder {
  static Future<Uint8List> build(
    List<File> pageFiles, {
    PdfQuality quality = PdfQuality.medium,
  }) async {
    final pagesBytes = <Uint8List>[];
    for (final file in pageFiles) {
      pagesBytes.add(await file.readAsBytes());
    }
    return buildFromBytes(pagesBytes, quality: quality);
  }

  static Future<Uint8List> buildFromBytes(
    List<Uint8List> pagesBytes, {
    PdfQuality quality = PdfQuality.medium,
  }) async {
    final doc = pw.Document();
    for (final rawBytes in pagesBytes) {
      final optimized = _optimizeForPdf(rawBytes, quality);
      final image = pw.MemoryImage(optimized);
      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: pw.EdgeInsets.zero,
          build: (context) => pw.Center(
            child: pw.Image(image, fit: pw.BoxFit.contain),
          ),
        ),
      );
    }
    return doc.save();
  }

  static Uint8List _optimizeForPdf(Uint8List bytes, PdfQuality quality) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return bytes;
    final longest = math.max(decoded.width, decoded.height);
    if (longest <= quality.maxDimension && quality == PdfQuality.high) {
      return bytes;
    }
    final resized = longest > quality.maxDimension
        ? (decoded.width >= decoded.height
            ? img.copyResize(
                decoded,
                width: quality.maxDimension,
                interpolation: img.Interpolation.linear,
              )
            : img.copyResize(
                decoded,
                height: quality.maxDimension,
                interpolation: img.Interpolation.linear,
              ))
        : decoded;
    return Uint8List.fromList(
      img.encodeJpg(resized, quality: quality.jpegQuality),
    );
  }
}
