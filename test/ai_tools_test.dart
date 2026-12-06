import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:taleemplus_app/data/models/quiz_model.dart';
import 'package:taleemplus_app/data/remote/ai_text_service.dart';
import 'package:taleemplus_app/features/ocr/engine/ocr_engine.dart';
import 'package:taleemplus_app/features/ocr/services/document_text_extractor.dart';
import 'package:taleemplus_app/features/quiz/screens/ai_paper_grader_screen.dart';
import 'package:taleemplus_app/features/student/screens/ai_summarizer_screen.dart';
import 'package:taleemplus_app/logic/class_provider.dart';
import 'package:taleemplus_app/logic/offline_study_tools.dart';
import 'package:taleemplus_app/widgets/app_widgets.dart';

import 'support/fake_api.dart';

/// Stands in for ML Kit / Tesseract: returns fixed text and records calls.
class FakeOcrEngine implements OcrEngine {
  FakeOcrEngine(this.text, {this.urdu = true});
  final String text;
  final bool urdu;
  final calls = <OcrLanguage>[];
  @override
  Future<String> recognizeImage(Uint8List imageBytes,
      {OcrLanguage language = OcrLanguage.english}) async {
    calls.add(language);
    return text;
  }

  @override
  bool supports(OcrLanguage language) =>
      language == OcrLanguage.english || urdu;
  @override
  void dispose() {}
}

Uint8List _docx(String bodyXml) {
  final archive = Archive()
    ..addFile(ArchiveFile.bytes('word/document.xml', utf8.encode(bodyXml)));
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

http.Response _json(dynamic data, [int status = 200]) => http.Response(
    jsonEncode(status < 400
        ? {'success': true, 'data': data}
        : {'success': false, 'code': 'AI_NOT_CONFIGURED', 'message': data}),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'});

const _notes =
    'Photosynthesis is the process by which green plants make food using sunlight. '
    'It takes place in the chloroplasts of leaf cells. '
    'Chlorophyll is the green pigment that absorbs light energy. '
    'Plants take in carbon dioxide through small pores called stomata. '
    'Water is absorbed by the roots and carried to the leaves. '
    'Oxygen is released into the air as a by-product of photosynthesis.';

void main() {
  final fixtures = loadFixtures();

  group('DocumentTextExtractor (no dart:io, works on web)', () {
    test('reads DOCX paragraphs, tabs, entities and Urdu text without OCR',
        () async {
      final engine = FakeOcrEngine('should not be used');
      final doc = await DocumentTextExtractor(engine: engine).extract(SourceFile(
          'notes.docx',
          _docx('<w:document><w:body>'
              '<w:p><w:r><w:t>Force &amp; motion</w:t></w:r></w:p>'
              '<w:p><w:r><w:t xml:space="preserve">F = m</w:t><w:tab/><w:t>× a</w:t></w:r></w:p>'
              '<w:p><w:r><w:t>قوت اور حرکت</w:t></w:r></w:p>'
              '<w:p></w:p>'
              '</w:body></w:document>')));
      expect(doc.kind, 'docx');
      expect(doc.text, 'Force & motion\nF = m\t× a\nقوت اور حرکت');
      expect(engine.calls, isEmpty);
    });

    test('OCRs images through the platform engine with the chosen language',
        () async {
      final engine = FakeOcrEngine('  Scanned answer  ');
      final doc = await DocumentTextExtractor(engine: engine).extract(
          SourceFile('page.jpg', Uint8List.fromList([1, 2, 3])),
          language: OcrLanguage.englishAndUrdu);
      expect(doc.text, 'Scanned answer');
      expect(engine.calls, [OcrLanguage.englishAndUrdu]);
      expect(doc.warnings, isEmpty);
    });

    test('warns honestly when the device engine cannot read Urdu', () async {
      final doc = await DocumentTextExtractor(
              engine: FakeOcrEngine('text', urdu: false))
          .extract(SourceFile('page.png', Uint8List(4)),
              language: OcrLanguage.urdu);
      expect(doc.warnings.single,
          contains('Urdu text recognition is not available'));
    });

    test('reads TXT and rejects unsupported or corrupt files', () async {
      final x = DocumentTextExtractor(engine: FakeOcrEngine(''));
      expect(
          (await x.extract(SourceFile('a.txt', utf8.encode(' hello ')))).text,
          'hello');
      expect(() => x.extract(SourceFile('a.exe', Uint8List(2))),
          throwsFormatException);
      expect(() => x.extract(SourceFile('a.docx', Uint8List(8))),
          throwsFormatException);
    });
  });

  group('offline study tools never invent text', () {
    test('summary, key points and revision answers are copied from the notes',
        () {
      final r = OfflineStudyTools.summarize(_notes);
      expect(r.method, 'offline');
      expect(r.keyPoints, isNotEmpty);
      final source = _notes.replaceAll(RegExp(r'\s+'), ' ');
      for (final p in r.keyPoints) {
        expect(source.contains(p.replaceAll(RegExp(r'[.]$'), '')), isTrue,
            reason: p);
      }
      expect(r.revisionQuestions, isNotEmpty);
      for (final q in r.revisionQuestions) {
        expect(
            source.contains(q.answer.replaceAll(RegExp(r'[.]$'), '')), isTrue,
            reason: q.answer);
      }
      expect(r.revisionQuestions.map((q) => q.question),
          contains('What is chlorophyll?'));
    });

    test('offline grading is labelled, flagged for review and lists gaps', () {
      final g = OfflineStudyTools.grade(
        keywords: ['sunlight', 'glucose', 'oxygen'],
        answerKey: 'Plants use sunlight to make glucose and release oxygen.',
        maxMarks: 4,
        studentAnswer: 'Plants use sunlight to make their food.',
        corpusKeywordSets: const [
          ['sunlight', 'glucose', 'oxygen']
        ],
      );
      expect(g.method, 'offline-keyword');
      expect(g.needsReview, isTrue);
      expect(g.missingKeywords, ['glucose', 'oxygen']);
      expect(g.suggestedMarks, inInclusiveRange(0, 4));
    });
  });

  group('AiTextService (server AI with offline fallback)', () {
    test('returns null with a reason when the server has no AI (501)',
        () async {
      await http.runWithClient(() async {
        await signedInAuth('admin@demo.taleemplus');
        final ai = AiTextService();
        expect(await ai.summarize(_notes), isNull);
        expect(ai.lastFallbackReason, contains('not enabled'));
      },
          () => MockClient((r) async => r.url.path.endsWith('/auth/login')
              ? fixtureResponse(
                  Map<String, dynamic>.from(fixtures['admin'] as Map), r)
              : _json('AI processing is not enabled on this server.', 501)));
    });

    test('parses a semantic grade suggestion', () async {
      await http.runWithClient(() async {
        await signedInAuth('admin@demo.taleemplus');
        final g = await AiTextService().grade(
            question: 'q',
            answerKey: 'k',
            keywords: const ['x'],
            maxMarks: 5,
            studentAnswer: 'a');
        expect(g!.method, 'semantic');
        expect(g.suggestedMarks, 3.5);
        expect(g.needsReview, isTrue);
        expect(g.reviewReasons,
            ['The answer only partly matches the answer key.']);
      },
          () => MockClient((r) async => r.url.path.endsWith('/auth/login')
              ? fixtureResponse(
                  Map<String, dynamic>.from(fixtures['admin'] as Map), r)
              : _json({
                  'suggested_marks': 3.5,
                  'max_marks': 5,
                  'similarity': 0.62,
                  'confidence': 'low',
                  'needs_review': true,
                  'review_reasons': [
                    'The answer only partly matches the answer key.'
                  ],
                  'feedback': 'Mentions sunlight; misses oxygen.',
                  'matched_keywords': ['x'],
                  'missing_keywords': [],
                })));
    });
  });

  group('screens', () {
    setUpAll(loadRealFonts);

    testWidgets('summarizer shows an offline summary when the server AI is off',
        (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      final student = Map<String, dynamic>.from(fixtures['student'] as Map);
      final key = GlobalKey<AiSummarizerScreenState>();
      await http.runWithClient(() async {
        final auth = await signedInAuth('student@demo.taleemplus');
        await tester.pumpWidget(await buildApp(tester,
            home: AiSummarizerScreen(
                key: key,
                extractor:
                    DocumentTextExtractor(engine: FakeOcrEngine(_notes))),
            auth: auth));
        await tester.pump();
        await key.currentState!
            .process(SourceFile('notes.jpg', Uint8List.fromList([1])));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      },
          () => MockClient((r) async => r.url.path.endsWith('/ai/summarize')
              ? _json('AI processing is not enabled on this server.', 501)
              : fixtureResponse(student, r)));
      expect(find.textContaining('OFFLINE SUMMARY'), findsOneWidget);
      expect(find.text('KEY POINTS'), findsOneWidget);
      expect(find.text('REVISION QUESTIONS'), findsOneWidget);
      expect(find.textContaining('not enabled on the server'), findsOneWidget);
    }, skip: !realFontsAvailable);

    testWidgets(
        'grader uses semantic AI, flags review and publishes only after approval',
        (tester) async {
      tester.view.physicalSize = const Size(900, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      final teacher = Map<String, dynamic>.from(fixtures['teacher'] as Map);
      final quizMap = Map<String, dynamic>.from(
          (teacher['GET /quizzes'] as List).first as Map);
      final quiz = QuizModel.fromMap(quizMap['id'] as String, quizMap).copyWith(
        questions: [
          QuizQuestion(
              id: 'q1',
              text: 'Describe photosynthesis.',
              type: QuestionType.short,
              marks: 5,
              gradingKeywords: const ['sunlight', 'oxygen'],
              answerText:
                  'Plants use sunlight to make food and release oxygen.'),
        ],
      );
      final log = <http.BaseRequest>[];
      final key = GlobalKey<AiPaperGraderScreenState>();
      final client = MockClient((r) async {
        log.add(r);
        if (r.url.path.endsWith('/ai/grade')) {
          return _json({
            'suggested_marks': 3,
            'max_marks': 5,
            'similarity': 0.6,
            'confidence': 'low',
            'needs_review': true,
            'review_reasons': [
              'The answer only partly matches the answer key.'
            ],
            'feedback': 'Mentions sunlight but not oxygen.',
            'matched_keywords': ['sunlight'],
            'missing_keywords': ['oxygen'],
          });
        }
        return fixtureResponse(teacher, r);
      });
      await http.runWithClient(() async {
        final auth = await signedInAuth('teacher@demo.taleemplus');
        await tester.pumpWidget(await buildApp(tester,
            home: AiPaperGraderScreen(
                key: key,
                quiz: quiz,
                extractor: DocumentTextExtractor(
                    engine: FakeOcrEngine(
                        'Plants use sunlight to make their own food.'))),
            auth: auth));
        tester
            .element(find.byType(AiPaperGraderScreen))
            .read<ClassProvider>()
            .listenAll(auth.currentUser!.academyId!);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        // Pick the first student of the class.
        await tester.tap(find.text('Choose a student'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(DropdownMenuItem<String>).last);
        await tester.pumpAndSettle();

        await key.currentState!.gradeFile(
            quiz.questions.first, SourceFile('sheet.jpg', Uint8List(3)));
        await tester.pumpAndSettle();
      }, () => client);

      final grade = log
          .whereType<http.Request>()
          .singleWhere((r) => r.url.path.endsWith('/ai/grade'));
      final body = jsonDecode(grade.body) as Map;
      expect(body['answerKey'],
          'Plants use sunlight to make food and release oxygen.');
      expect(
          body['studentAnswer'], 'Plants use sunlight to make their own food.');
      expect(find.textContaining('Semantic AI evaluation'), findsOneWidget);
      expect(find.text('Feedback: Mentions sunlight but not oxygen.'),
          findsOneWidget);
      expect(find.text('The answer only partly matches the answer key.'),
          findsOneWidget);

      // Not approved yet: publishing is blocked.
      final publish =
          find.widgetWithText(PrimaryButton, 'APPROVE EVERY SCORE TO PUBLISH');
      expect(publish, findsOneWidget);
      expect(tester.widget<PrimaryButton>(publish).onPressed, isNull);

      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      final ready =
          find.widgetWithText(PrimaryButton, 'PUBLISH APPROVED MARKS');
      expect(tester.widget<PrimaryButton>(ready).onPressed, isNotNull);

      await http.runWithClient(() async {
        await tester.tap(ready);
        await tester.pumpAndSettle();
        expect(find.text('Publish marks?'), findsOneWidget);
        await tester.tap(find.text('PUBLISH'));
        await tester.pumpAndSettle();
      }, () => client);
      final saved = log.whereType<http.Request>().where(
          (r) => r.method == 'POST' && r.url.path.endsWith('/quizzes/marks'));
      expect(saved, hasLength(1));
      expect((jsonDecode(saved.single.body) as Map)['marksObtained'], 3);
    }, skip: !realFontsAvailable);
  });
}
