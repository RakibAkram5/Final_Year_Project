import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

import '../engine/ocr_engine.dart';
import 'pdf_rasterizer.dart';

/// Text extracted from a document, with where it came from.
class ExtractedDocument {
  final String text;
  final String fileName;
  final String kind; // 'pdf' | 'docx' | 'image' | 'text'
  final int pages;
  final List<String> warnings;
  const ExtractedDocument({
    required this.text,
    required this.fileName,
    required this.kind,
    this.pages = 1,
    this.warnings = const [],
  });
  bool get isEmpty => text.trim().isEmpty;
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
/// - Images → the platform OCR engine (ML Kit on Android/iOS, Tesseract.js on
///   web — the only engine that reads Urdu).
/// - PDF → pages rasterised with `printing`, then OCR (handles scanned and
///   digital PDFs alike).
/// - DOCX → the paragraphs of `word/document.xml`, read directly (no OCR).
///
/// Works from bytes only, never `dart:io` paths, so it runs on Flutter web.
class DocumentTextExtractor {
  DocumentTextExtractor({OcrEngine? engine}) : _engine = engine;

  OcrEngine? _engine;
  OcrEngine get engine => _engine ??= createOcrEngine();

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

  Future<ExtractedDocument> extract(
    SourceFile doc, {
    OcrLanguage language = OcrLanguage.english,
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
        var pages = await PdfRasterizer.toPageImages(doc.bytes);
        if (pages.length > maxPdfPages) {
          warnings.add('Only the first $maxPdfPages of ${pages.length} pages '
              'were read.');
          pages = pages.sublist(0, maxPdfPages);
        }
        final texts = <String>[];
        for (final page in pages) {
          texts.add(
              (await engine.recognizeImage(page, language: language)).trim());
        }
        return ExtractedDocument(
            text: texts.where((t) => t.isNotEmpty).join('\n\n'),
            fileName: doc.name,
            kind: 'pdf',
            pages: pages.length,
            warnings: warnings);
      default:
        if (!imageExtensions.contains(ext) && ext.isNotEmpty) {
          throw FormatException('Unsupported file type ".$ext". '
              'Use PDF, DOCX, TXT or an image.');
        }
        final text = await engine.recognizeImage(doc.bytes, language: language);
        return ExtractedDocument(
            text: text.trim(),
            fileName: doc.name,
            kind: 'image',
            warnings: warnings);
    }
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
