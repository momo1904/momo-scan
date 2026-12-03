import 'dart:io';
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

/// Image processing helpers built on the `image` package.
class ImageTools {
  /// Applies [filter] to the JPEG/PNG [bytes] and returns encoded JPEG bytes.
  /// Returns null if the image could not be decoded.
  static Uint8List? applyFilter(Uint8List bytes, PageFilter filter) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    var result = decoded;
    switch (filter) {
      case PageFilter.original:
        break;
      case PageFilter.grayscale:
        result = img.grayscale(decoded);
        break;
      case PageFilter.blackAndWhite:
        // Grayscale + hard threshold gives a clean scan look.
        result = img.luminanceThreshold(img.grayscale(decoded), threshold: 0.55);
        break;
      case PageFilter.enhanced:
        result = img.adjustColor(decoded, contrast: 1.35, brightness: 1.05);
        break;
    }
    return img.encodeJpg(result, quality: 88);
  }

  /// Rotates the image 90 degrees clockwise.
  static Uint8List? rotate90(Uint8List bytes) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    return img.encodeJpg(img.copyRotate(decoded, angle: 90), quality: 88);
  }
}

/// Builds a multi-page PDF (A4, one page image per PDF page).
class PdfBuilder {
  static Future<Uint8List> build(List<File> pageFiles) async {
    final doc = pw.Document();
    for (final file in pageFiles) {
      final bytes = await file.readAsBytes();
      final image = pw.MemoryImage(bytes);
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
}
