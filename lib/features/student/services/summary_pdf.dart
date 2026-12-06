import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../data/remote/ai_text_service.dart';
import '../../../data/remote/pdf_generator_service.dart';

/// PDF export of a study summary (headings, bullets, definitions, dates and
/// questions), using the app's bundled Latin + Urdu fonts.
class SummaryPdf {
  const SummaryPdf._();

  static final _urdu = RegExp(r'[؀-ۿ]');

  static Future<Uint8List> build(StudySummary s,
      {required String fileName, DateTime? generatedAt}) async {
    final theme = await PdfGeneratorService.sharedTheme();
    final rtl = _urdu.allMatches('${s.title} ${s.summary}').length > 10;
    const teal = PdfColor.fromInt(0xFF0F766E);
    final doc = pw.Document(title: s.title.isEmpty ? fileName : s.title);
    final when = DateFormat('d MMM yyyy, h:mm a')
        .format((generatedAt ?? DateTime.now()).toLocal());

    pw.Widget heading(String text) => pw.Padding(
          padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
          child: pw.Text(text,
              style: const pw.TextStyle(
                  fontSize: 12.5, fontWeight: pw.FontWeight.bold, color: teal)),
        );
    pw.Widget bullet(String text) => pw.Bullet(
        text: text,
        style: const pw.TextStyle(fontSize: 10.5, lineSpacing: 2),
        bulletColor: teal);

    doc.addPage(pw.MultiPage(
      theme: theme,
      textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(40, 36, 40, 36),
      footer: (ctx) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text(
            'TaleemPlus AI Notes Summarizer · page ${ctx.pageNumber} of ${ctx.pagesCount}',
            style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
      ),
      build: (ctx) => [
        pw.Text(s.title.isEmpty ? 'Study summary' : s.title,
            style: const pw.TextStyle(
                fontSize: 18, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.Text(
            'Source: $fileName · $when · '
            '${s.isAi ? 'AI summary (checked against the document)' : 'Offline extractive summary'}',
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
        pw.Divider(color: teal, thickness: 0.8),
        heading('Short summary'),
        pw.Text(s.summary, style: const pw.TextStyle(fontSize: 11)),
        if (s.detailedSummary.isNotEmpty) ...[
          heading('Detailed summary'),
          for (final p in s.detailedSummary)
            pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 6),
                child: pw.Text(p,
                    style: const pw.TextStyle(fontSize: 10.5, lineSpacing: 2))),
        ],
        if (s.keyPoints.isNotEmpty) ...[
          heading('Important points'),
          for (final p in s.keyPoints) bullet(p),
        ],
        if (s.examNotes.isNotEmpty) ...[
          heading('Exam preparation notes'),
          for (final p in s.examNotes) bullet(p),
        ],
        if (s.definitions.isNotEmpty) ...[
          heading('Definitions and key terms'),
          pw.TableHelper.fromTextArray(
            headers: ['Term', 'Definition'],
            data: [
              for (final d in s.definitions) [d.term, d.definition]
            ],
            headerStyle: const pw.TextStyle(
                fontWeight: pw.FontWeight.bold, fontSize: 10),
            cellStyle: const pw.TextStyle(fontSize: 10),
            columnWidths: {
              0: const pw.FlexColumnWidth(1),
              1: const pw.FlexColumnWidth(3)
            },
          ),
        ],
        if (s.dates.isNotEmpty) ...[
          heading('Important dates and facts'),
          pw.TableHelper.fromTextArray(
            headers: ['Date', 'Detail'],
            data: [
              for (final d in s.dates) [d.date, d.detail]
            ],
            headerStyle: const pw.TextStyle(
                fontWeight: pw.FontWeight.bold, fontSize: 10),
            cellStyle: const pw.TextStyle(fontSize: 10),
            columnWidths: {
              0: const pw.FlexColumnWidth(1.2),
              1: const pw.FlexColumnWidth(3)
            },
          ),
        ],
        if (s.revisionQuestions.isNotEmpty) ...[
          heading('Important questions'),
          for (var i = 0; i < s.revisionQuestions.length; i++)
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 6),
              child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text('${i + 1}. ${s.revisionQuestions[i].question}',
                        style: const pw.TextStyle(
                            fontSize: 10.5, fontWeight: pw.FontWeight.bold)),
                    pw.Text(s.revisionQuestions[i].answer,
                        style: const pw.TextStyle(fontSize: 10)),
                  ]),
            ),
        ],
      ],
    ));
    return doc.save();
  }

  /// Downloads (web) or shares (mobile) the summary PDF.
  static Future<void> share(StudySummary s, {required String fileName}) async {
    final bytes = await build(s, fileName: fileName);
    final base = fileName.contains('.')
        ? fileName.substring(0, fileName.lastIndexOf('.'))
        : fileName;
    await Printing.sharePdf(bytes: bytes, filename: '${base}_summary.pdf');
  }
}
