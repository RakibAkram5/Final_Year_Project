import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

import '../../../data/remote/ai_text_service.dart';
import '../../../logic/text_cleaner.dart';
import '../engine/ocr_engine.dart';
import 'pdf_rasterizer.dart';

/// Text extracted from a document, with where it came from.
class ExtractedDocument {
  final String text;
  final String fileName;
  final String kind; // 'pdf' | 'docx' | 'image' | 'text'
  final int pages;
  final List<String> warnings;

  /// How the text was read: 'ai-vision' (server vision model), 'device-ocr'
  /// (ML Kit / Tesseract.js), 'mixed' (some pages each), 'docx' or 'text'.
  final String method;

  /// Pages (or the image) in which no legible text was found.
  final int unreadablePages;
  const ExtractedDocument({
    required this.text,
    required this.fileName,
    required this.kind,
    this.pages = 1,
    this.warnings = const [],
    this.method = 'device-ocr',
    this.unreadablePages = 0,
  });
  bool get isEmpty => text.trim().isEmpty;
  bool get readByAi => method == 'ai-vision' || method == 'mixed';
}

/// A picked file's name and bytes (works on web, where there is no file path).
class SourceFile {
  final String name;
  final Uint8List bytes;
  const SourceFile(this.name, this.bytes);
}

/// Cross-platform document text extraction shared by the OCR scanner, the
/// exam paper generator, the smart grader and the notes summarizer.
///
/// - Images and PDF pages → the server's AI vision model when it is enabled
///   (reads handwriting, tables and photos far better than on-device OCR),
///   otherwise — or for any page where the AI call fails — the platform OCR
///   engine (ML Kit on Android/iOS, Tesseract.js on web).
/// - PDF → pages rasterised with `printing` (scanned and digital alike).
/// - DOCX → the paragraphs of `word/document.xml`, read directly (no OCR).
///
/// All text is cleaned of scan noise ([TextCleaner]). Works from bytes only,
/// never `dart:io` paths, so it runs on Flutter web.
class DocumentTextExtractor {
  DocumentTextExtractor({OcrEngine? engine, AiTextService? ai})
      : _engine = engine,
        _ai = ai;

  OcrEngine? _engine;
  OcrEngine get engine => _engine ??= createOcrEngine();

  /// Server AI used for text recognition; null = on-device OCR only.
  final AiTextService? _ai;

  static const imageExtensions = ['jpg', 'jpeg', 'png', 'webp', 'bmp'];
  static const documentExtensions = ['pdf', 'docx', 'txt'];
  static const maxPdfPages = 20;

  static String extensionOf(String name) {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }

  /// Opens the platform file picker for PDF, DOCX, text and image files.
  static Future<SourceFile?> pickDocument({bool includeImages = true}) async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: [
        ...documentExtensions,
        if (includeImages) ...imageExtensions,
      ],
    );
    if (files.isEmpty) return null;
    final file = files.first;
    return SourceFile(file.name, await file.readAsBytes());
  }

  /// Camera or gallery image as bytes (no `dart:io` File, so web works).
  static Future<SourceFile?> pickImage(ImageSource source) async {
    final image = await ImagePicker()
        .pickImage(source: source, imageQuality: 92, maxWidth: 2400);
    if (image == null) return null;
    return SourceFile(image.name, await image.readAsBytes());
  }

  /// Reads [doc]. [onProgress] reports page progress for long PDFs.
  Future<ExtractedDocument> extract(
    SourceFile doc, {
    OcrLanguage language = OcrLanguage.english,
    void Function(String status)? onProgress,
  }) async {
    final ext = extensionOf(doc.name);
    final warnings = <String>[];
    if (language != OcrLanguage.english &&
        ext != 'docx' &&
        ext != 'txt' &&
        !engine.supports(language)) {
      warnings.add('${language.label} text recognition is not available on '
          'this device; only Latin script will be read. Use the web app for '
          'Urdu scans, or upload a DOCX.');
    }
    switch (ext) {
      case 'docx':
        return ExtractedDocument(
            text: docxToText(doc.bytes), fileName: doc.name, kind: 'docx');
      case 'txt':
        return ExtractedDocument(
            text: utf8.decode(doc.bytes, allowMalformed: true).trim(),
            fileName: doc.name,
            kind: 'text');
      case 'pdf':
        return _extractPdf(doc, language, warnings, onProgress);
      default:
        if (!imageExtensions.contains(ext) && ext.isNotEmpty) {
          throw FormatException('Unsupported file type ".$ext". '
              'Use PDF, DOCX, TXT or an image.');
        }
        if (await _aiOcrAvailable()) {
          onProgress?.call('Reading the image with AI…');
          final jpeg = compressForUpload(doc.bytes);
          final ai = jpeg == null ? null : await _ai!.ocrImage(jpeg);
          if (ai != null) {
            return ExtractedDocument(
                text: TextCleaner.clean(ai.text),
                fileName: doc.name,
                kind: 'image',
                warnings: warnings,
                method: 'ai-vision',
                unreadablePages: ai.readable ? 0 : 1);
          }
          warnings.add(_aiFallbackWarning());
        }
        onProgress?.call('Reading the image…');
        final text = await engine.recognizeImage(doc.bytes, language: language);
        final cleaned = TextCleaner.clean(text);
        return ExtractedDocument(
            text: cleaned,
            fileName: doc.name,
            kind: 'image',
            warnings: warnings,
            unreadablePages: cleaned.isEmpty ? 1 : 0);
    }
  }

  bool? _aiOcr;
  Future<bool> _aiOcrAvailable() async {
    final ai = _ai;
    if (ai == null) return false;
    return _aiOcr ??= (await ai.status()).ocr;
  }

  String _aiFallbackWarning() {
    final reason = _ai?.lastFallbackReason ?? 'AI text recognition failed.';
    // Stop calling the AI for the rest of this document if it is not enabled.
    if (_ai?.lastFailureWasNotConfigured ?? false) _aiOcr = false;
    return '$reason On-device OCR was used instead, which is less accurate.';
  }

  Future<ExtractedDocument> _extractPdf(
    SourceFile doc,
    OcrLanguage language,
    List<String> warnings,
    void Function(String status)? onProgress,
  ) async {
    final texts = <String>[];
    var pages = 0;
    var unreadable = 0;
    var aiPages = 0;
    var devicePages = 0;
    if (await _aiOcrAvailable()) {
      var aiFailed = false;
      await for (final jpeg
          in PdfRasterizer.toJpegPages(doc.bytes, maxPages: maxPdfPages)) {
        pages++;
        onProgress?.call('Reading page $pages with AI…');
        final ai = aiFailed ? null : await _ai!.ocrImage(jpeg);
        if (ai != null) {
          aiPages++;
          if (!ai.readable || ai.text.trim().isEmpty) {
            unreadable++;
          } else {
            texts.add(ai.text.trim());
          }
          continue;
        }
        if (!aiFailed) warnings.add(_aiFallbackWarning());
        aiFailed = true;
        devicePages++;
        final text =
            (await engine.recognizeImage(jpeg, language: language)).trim();
        if (text.isEmpty) unreadable++;
        texts.add(text);
      }
      if (pages >= maxPdfPages) {
        warnings.add('Only the first $maxPdfPages pages were read.');
      }
    } else {
      var images = await PdfRasterizer.toPageImages(doc.bytes);
      if (images.length > maxPdfPages) {
        warnings.add('Only the first $maxPdfPages of ${images.length} pages '
            'were read.');
        images = images.sublist(0, maxPdfPages);
      }
      for (final page in images) {
        pages++;
        onProgress?.call('Reading page $pages of ${images.length}…');
        final text =
            (await engine.recognizeImage(page, language: language)).trim();
        devicePages++;
        if (text.isEmpty) unreadable++;
        texts.add(text);
      }
    }
    if (unreadable > 0) {
      warnings.add('$unreadable of $pages page(s) had no readable text.');
    }
    return ExtractedDocument(
        text: TextCleaner.clean(texts.where((t) => t.isNotEmpty).join('\n\n')),
        fileName: doc.name,
        kind: 'pdf',
        pages: pages,
        warnings: warnings,
        method: aiPages > 0 && devicePages > 0
            ? 'mixed'
            : (aiPages > 0 ? 'ai-vision' : 'device-ocr'),
        unreadablePages: unreadable);
  }

  /// Plain text of a .docx: one line per paragraph, tabs and breaks kept.
  static String docxToText(Uint8List bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('This file is not a valid DOCX document.');
    }
    final entry = archive.findFile('word/document.xml');
    if (entry == null) {
      throw const FormatException('This DOCX file has no document body.');
    }
    final xml = utf8.decode(entry.content as List<int>, allowMalformed: true);
    final paragraphs = <String>[];
    for (final p in RegExp(r'<w:p[ >][\s\S]*?</w:p>').allMatches(xml)) {
      final buffer = StringBuffer();
      for (final m
          in RegExp(r'<w:t(?: [^>]*)?>([\s\S]*?)</w:t>|<w:tab/>|<w:br/>')
              .allMatches(p.group(0)!)) {
        final token = m.group(0)!;
        if (token == '<w:tab/>') {
          buffer.write('\t');
        } else if (token == '<w:br/>') {
          buffer.write('\n');
        } else {
          buffer.write(_decodeEntities(m.group(1) ?? ''));
        }
      }
      final line = buffer.toString().trim();
      if (line.isNotEmpty) paragraphs.add(line);
    }
    return paragraphs.join('\n');
  }

  static String _decodeEntities(String s) => s
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&quot;', '"')
          .replaceAll('&apos;', "'")
          .replaceAllMapped(RegExp(r'&#(x?)([0-9a-fA-F]+);'), (m) {
        final code = int.tryParse(m[2]!, radix: m[1] == 'x' ? 16 : 10);
        return code == null ? m[0]! : String.fromCharCode(code);
      }).replaceAll('&amp;', '&');

  void dispose() => _engine?.dispose();
}
