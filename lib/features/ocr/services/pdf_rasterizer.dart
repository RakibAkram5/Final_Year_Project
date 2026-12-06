import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:printing/printing.dart';

/// Rasterises PDF pages to images so OCR (which only reads images) can
/// process multi-page and scanned PDFs. Uses the `printing` package, which
/// works on both web and mobile.
class PdfRasterizer {
  /// Returns one PNG per page of [pdfBytes]. [dpi] trades accuracy for speed
  /// and memory; 200 is a good default for on-device document OCR.
  static Future<List<Uint8List>> toPageImages(
    Uint8List pdfBytes, {
    double dpi = 200,
  }) async {
    final images = <Uint8List>[];
    await for (final page in Printing.raster(pdfBytes, dpi: dpi)) {
      images.add(await page.toPng());
    }
    return images;
  }

  /// One compact JPEG per page (for AI text recognition, which needs a small
  /// upload): encoded straight from the raster pixels, no PNG round trip.
  static Stream<Uint8List> toJpegPages(
    Uint8List pdfBytes, {
    double dpi = 150,
    int quality = 80,
    int maxPages = 20,
  }) async* {
    var index = 0;
    await for (final page in Printing.raster(pdfBytes, dpi: dpi)) {
      if (index++ >= maxPages) break;
      final image = img.Image.fromBytes(
          width: page.width,
          height: page.height,
          bytes: page.pixels.buffer,
          numChannels: 4);
      yield img.encodeJpg(image, quality: quality);
    }
  }
}

/// Re-encodes a photo or scan as a JPEG of at most [maxSide] pixels and about
/// [maxBytes], so it fits the AI text-recognition upload limit. Returns null
/// when the bytes are not a decodable image.
Uint8List? compressForUpload(Uint8List bytes,
    {int maxSide = 2000, int maxBytes = 950000}) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) return null;
  var image = img.bakeOrientation(decoded);
  final side = image.width > image.height ? image.width : image.height;
  if (side > maxSide) {
    image = image.width >= image.height
        ? img.copyResize(image, width: maxSide)
        : img.copyResize(image, height: maxSide);
  }
  for (final quality in const [85, 72, 60]) {
    final jpg = img.encodeJpg(image, quality: quality);
    if (jpg.length <= maxBytes) return jpg;
  }
  final smaller = image.width >= image.height
      ? img.copyResize(image, width: (image.width * 0.7).round())
      : img.copyResize(image, height: (image.height * 0.7).round());
  return img.encodeJpg(smaller, quality: 60);
}
