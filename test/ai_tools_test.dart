import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';

import 'package:taleemplus_app/data/exam/curriculum_bank.dart';
import 'package:taleemplus_app/data/models/quiz_model.dart';
import 'package:taleemplus_app/data/remote/quiz_service.dart';
import 'package:taleemplus_app/data/remote/ai_text_service.dart';
import 'package:taleemplus_app/features/ocr/engine/ocr_engine.dart';
import 'package:taleemplus_app/features/ocr/services/document_text_extractor.dart';
import 'package:taleemplus_app/features/quiz/screens/ai_paper_grader_screen.dart';
import 'package:taleemplus_app/features/student/screens/ai_summarizer_screen.dart';
import 'package:taleemplus_app/logic/class_provider.dart';
import 'package:taleemplus_app/logic/exam_paper_generator.dart';
import 'package:taleemplus_app/logic/offline_study_tools.dart';
import 'package:taleemplus_app/logic/text_cleaner.dart';
import 'package:taleemplus_app/logic/text_rank_summarizer.dart';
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

http.Response _json(dynamic data, [int status = 200, String? code]) =>
    http.Response(
        jsonEncode(status < 400
            ? {'success': true, 'data': data}
            : {
                'success': false,
                'code': code ?? 'AI_NOT_CONFIGURED',
                'message': data
              }),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'});

/// A real (decodable) PNG, so the upload re-encoder can process it.
Uint8List _png() =>
    Uint8List.fromList(img.encodePng(img.Image(width: 40, height: 20)));

const _calendar = 'ANNUAL ACADEMIC CALENDAR 2026\n'
    'Admissions open 5 January 2026\n'
    'Classes begin 2 February 2026\n'
    'Mid-term examinations 16 March 2026 to 21 March 2026\n'
    'Spring vacation 30 March 2026 to 5 April 2026\n'
    'Final examinations begin 1 June 2026';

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
      final r = OfflineStudyTools.summarize(_notes)!;
      expect(r.method, 'offline');
      expect(r.isAi, isFalse);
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

    test('unreadable scans produce no summary at all', () {
      expect(OfflineStudyTools.summarize('xq zzk ### 0O0 l1l ||| ~~~ ._.'),
          isNull);
      expect(OfflineStudyTools.summarize('Photosynthesis.'), isNull);
    });

    test('calendar and table lines are never glued into one sentence', () {
      final sentences =
          TextRankSummarizer.summarize(_calendar, maxSentences: 10);
      expect(sentences, contains('Classes begin 2 February 2026'));
      expect(sentences.every((x) => !x.contains('2026 Classes')), isTrue);
      // A wrapped paragraph line is still joined.
      final wrapped = TextRankSummarizer.summarize(
          'Photosynthesis is the process by which green plants\n'
          'make their food using sunlight and water.',
          maxSentences: 3);
      expect(wrapped.single, contains('plants make their food'));
    });

    test('text cleaner removes scan noise and repeated headers only', () {
      final cleaned = TextCleaner.clean(
          'Page Header\nThe exami-\nnation is on 2 March.\n|| ~~ ._ ,,\n'
          'Page Header\nPage Header\nResults on 30 March.');
      expect(cleaned, contains('The examination is on 2 March.'));
      expect(cleaned, isNot(contains('~~')));
      expect(cleaned, contains('Results on 30 March.'));
      expect(TextCleaner.isReadable(_notes), isTrue);
      expect(TextCleaner.isReadable('xq zzk ### 0O0 l1l'), isFalse);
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
      expect(g.manualRequired, isTrue);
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

    test('parses a structured AI summary and passes error codes through',
        () async {
      final admin = Map<String, dynamic>.from(fixtures['admin'] as Map);
      var status = 200;
      await http.runWithClient(() async {
        await signedInAuth('admin@demo.taleemplus');
        final ai = AiTextService();
        final s = await ai.summarize(_notes, fileName: 'bio.pdf');
        expect(s!.isAi, isTrue);
        expect(s.title, 'Photosynthesis');
        expect(s.detailedSummary, hasLength(1));
        expect(s.definitions.single.term, 'Chlorophyll');
        expect(s.dates.single.date, '21 June');
        expect(s.examNotes, ['Chlorophyll absorbs light.']);
        expect(s.revisionQuestions.single.answer, 'In chloroplasts.');
        status = 429;
        expect(await ai.summarize(_notes), isNull);
        expect(ai.lastErrorCode, 'AI_RATE_LIMITED');
        expect(ai.lastFailureWasNotConfigured, isFalse);
        expect(ai.lastFallbackReason, contains('busy'));
        status = 422;
        expect(await ai.summarize(_notes), isNull);
        expect(ai.lastErrorCode, 'UNREADABLE');
      },
          () => MockClient((r) async {
                if (r.url.path.endsWith('/auth/login')) {
                  return fixtureResponse(admin, r);
                }
                if (status == 429) {
                  return _json('busy', 429, 'AI_RATE_LIMITED');
                }
                if (status == 422) {
                  return _json('Too little readable text.', 422, 'UNREADABLE');
                }
                expect((jsonDecode(r.body) as Map)['fileName'], 'bio.pdf');
                return _json({
                  'title': 'Photosynthesis',
                  'short_summary': 'Plants make food.',
                  'detailed_summary': ['Plants make food in chloroplasts.'],
                  'key_points': ['Oxygen is released.'],
                  'exam_notes': ['Chlorophyll absorbs light.'],
                  'definitions': [
                    {'term': 'Chlorophyll', 'definition': 'Green pigment.'}
                  ],
                  'dates': [
                    {'date': '21 June', 'detail': 'Experiment day.'}
                  ],
                  'questions': [
                    {
                      'question': 'Where does it happen?',
                      'answer': 'In chloroplasts.'
                    }
                  ],
                  'provider': 'huggingface',
                  'model': 'Qwen/Qwen3-30B-A3B-Instruct-2507',
                });
              }));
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
        expect(g.verdict, 'partially_correct');
        expect(g.correctConcepts, ['uses sunlight']);
        expect(g.missingConcepts, ['releases oxygen']);
        expect(g.manualRequired, isFalse);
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
                  'verdict': 'partially_correct',
                  'correct_concepts': ['uses sunlight'],
                  'missing_concepts': ['releases oxygen'],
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
      expect(find.text('Semantic AI evaluation'), findsOneWidget);
      expect(find.text('Mentions sunlight but not oxygen.'), findsOneWidget);
      expect(find.text('EXPECTED ANSWER'), findsOneWidget);
      expect(find.text('Confidence: low · single AI model, not cross-checked'), findsOneWidget);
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

  group('AI text recognition in the extractor', () {
    Map<String, dynamic> student() =>
        Map<String, dynamic>.from(fixtures['student'] as Map);

    test('uses the server vision model for images when it is enabled',
        () async {
      final engine = FakeOcrEngine('device text');
      final log = <http.BaseRequest>[];
      late ExtractedDocument doc;
      await http.runWithClient(() async {
        await signedInAuth('student@demo.taleemplus');
        AiTextService.resetStatusCache();
        doc = await DocumentTextExtractor(engine: engine, ai: AiTextService())
            .extract(SourceFile('calendar.png', _png()));
      },
          () => MockClient((r) async {
                log.add(r);
                if (r.url.path.endsWith('/ai/status')) {
                  return _json({'ocr': true, 'summarize': true});
                }
                if (r.url.path.endsWith('/ai/ocr')) {
                  final image = (jsonDecode(r.body) as Map)['image'] as String;
                  expect(image, startsWith('data:image/jpeg;base64,'));
                  return _json(
                      {'text': _calendar, 'readable': true, 'model': 'vl'});
                }
                return fixtureResponse(student(), r);
              }));
      expect(doc.method, 'ai-vision');
      expect(doc.text, contains('Classes begin 2 February 2026'));
      expect(engine.calls, isEmpty);
    });

    test('falls back to on-device OCR, with a warning, when the AI fails',
        () async {
      final engine = FakeOcrEngine(_notes);
      late ExtractedDocument doc;
      await http.runWithClient(() async {
        await signedInAuth('student@demo.taleemplus');
        AiTextService.resetStatusCache();
        doc = await DocumentTextExtractor(engine: engine, ai: AiTextService())
            .extract(SourceFile('notes.png', _png()));
      },
          () => MockClient((r) async {
                if (r.url.path.endsWith('/ai/status')) {
                  return _json({'ocr': true});
                }
                if (r.url.path.endsWith('/ai/ocr')) {
                  return _json('quota', 503, 'AI_QUOTA');
                }
                return fixtureResponse(student(), r);
              }));
      expect(doc.method, 'device-ocr');
      expect(engine.calls, hasLength(1));
      expect(doc.warnings.single, contains('usage limit'));
      expect(doc.warnings.single, contains('On-device OCR was used instead'));
    });
  });

  group('AI exam paper items', () {
    test('rejects MCQs without a valid answer key and keeps explanations', () {
      expect(
          QuizService.bankItemFromJson({
            'type': 'mcq',
            'text': 'Unit of force?',
            'options': ['N', 'J', 'W', 'Pa'],
          }),
          isNull);
      expect(
          QuizService.bankItemFromJson({
            'type': 'mcq',
            'text': 'Unit of force?',
            'options': ['N', 'J', 'W', 'Pa'],
            'correctIndex': 9,
          }),
          isNull);
      final mcq = QuizService.bankItemFromJson({
        'type': 'mcq',
        'text': 'Unit of force?',
        'options': ['newton', 'joule', 'watt', 'pascal'],
        'correctIndex': 0,
        'explanation': 'Force is measured in newtons.',
      })!;
      expect(
          mcq.answer, 'A) newton\nExplanation: Force is measured in newtons.');
      final long = QuizService.bankItemFromJson({
        'type': 'long',
        'text': 'Explain Newton\'s laws.',
        'answer': 'Three laws ...',
        'markingScheme': [
          {'point': 'First law', 'marks': 4},
          {'point': 'Second law', 'marks': 4},
        ],
      })!;
      expect(long.answer, contains('Marking scheme:'));
      expect(long.answer, contains('• First law (4 marks)'));
    });

    test('an AI paper is built only from AI items (no bank top-up)', () {
      const config = ExamConfig(
        title: 'T',
        subject: 'Computer Science',
        classLabel: '9th',
        mcqCount: 2,
        shortGroups: [],
        longCount: 0,
        longAttempt: 0,
      );
      const item = BankItem(
          type: QuestionType.mcq,
          chapter: 'c',
          text: 'What is RAM?',
          options: ['Memory', 'CPU', 'Disk', 'Mouse'],
          correctIndex: 0,
          answer: 'A) Memory');
      final ai = ExamPaperGenerator().generate(config,
          academyId: 'a',
          classId: 'c',
          createdByUid: 'u',
          createdByName: 'n',
          remoteItems: const [item],
          aiOnly: true);
      expect(ai.quiz!.questions.map((q) => q.text), ['What is RAM?']);
      final mixed = ExamPaperGenerator().generate(config,
          academyId: 'a',
          classId: 'c',
          createdByUid: 'u',
          createdByName: 'n',
          remoteItems: const [item]);
      expect(mixed.quiz!.questions, hasLength(2));
    });
  });

  test('timeouts and oversized documents get friendly messages', () {
    expect(AiTextService.friendlyError('AI_TIMEOUT', 'x'),
        'Request timed out, please try again.');
    expect(AiTextService.friendlyError('TIMEOUT', 'x'),
        'Request timed out, please try again.');
    expect(AiTextService.friendlyError('DOCUMENT_TOO_LARGE', 'x'),
        startsWith('Document too large'));
  });
}
