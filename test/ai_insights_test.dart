import 'dart:convert';
import 'dart:io';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:taleemplus_app/data/remote/insights_service.dart';
import 'package:taleemplus_app/features/admin/admin_ai_prediction_screen.dart';
import 'package:taleemplus_app/features/admin/insights/student_risk_detail_screen.dart';
import 'package:taleemplus_app/features/admin/insights/student_risk_screen.dart';

import 'support/fake_api.dart';

/// Insights fixtures are produced by running the real backend service
/// (`taleemplus_backend/src/services/insightsService.js`) on synthetic
/// records — see the generator noted in the PR. They are API-shaped data,
/// not hand-written values.
final Map<String, dynamic> _ins =
    jsonDecode(File('test/fixtures/insights_fixtures.json').readAsStringSync())
        as Map<String, dynamic>;

http.Response _json(dynamic data, [int status = 200]) => http.Response(
      jsonEncode(status < 400
          ? {'success': true, 'data': data}
          : {'success': false, 'message': data}),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

/// Admin fixtures plus the insights endpoints; records every request.
MockClient _backend(Map<String, dynamic> admin, List<http.BaseRequest> log,
    {dynamic dashboard, int dashboardStatus = 200}) {
  return MockClient((request) async {
    log.add(request);
    final path = request.url.path.split('/api/v2').last;
    if (path == '/admin/ml/insights') {
      return _json(dashboard ?? _ins['dashboard'], dashboardStatus);
    }
    if (path == '/admin/ml/insights/students') return _json(_ins['students']);
    if (path.startsWith('/admin/ml/insights/students/')) {
      return _json(_ins['detail']);
    }
    if (path == '/admin/ml/insights/ask') return _json(_ins['answer']);
    return fixtureResponse(admin, request);
  });
}

const _technical = [
  'ROC',
  'AUC',
  'F1',
  'MAE',
  'RMSE',
  'R²',
  'Precision',
  'Recall',
  'Confusion',
  'probabilit',
  'Version',
];

void main() {
  final fixtures = loadFixtures();
  final admin = Map<String, dynamic>.from(fixtures['admin'] as Map);

  group('insights models parse real API payloads', () {
    test('dashboard', () {
      final d = InsightsDashboard.fromJson(
          Map<String, dynamic>.from(_ins['dashboard'] as Map));
      expect(d.overview.totalStudents, 24);
      expect(
          d.overview.excellent +
              d.overview.average +
              d.overview.needsImprovement +
              d.overview.notAssessed,
          d.overview.totalStudents);
      expect(d.risk.high + d.risk.medium + d.risk.low + d.risk.insufficientData,
          24);
      expect(d.monthly, isNotEmpty);
      expect(d.examComparison, isNotEmpty);
      expect(d.subjects.strongest, isNotNull);
      expect(d.subjects.weakest, isNotNull);
      expect(d.fees.collectionRate, isNotNull);
      expect(d.fees.monthly.length, 4);
      expect(d.recommendations, isNotEmpty);
      for (final r in d.recommendations) {
        expect(r.students, isNotEmpty, reason: r.title);
      }
      expect(d.academicForecast.active, isTrue);
      expect(d.feeForecast.reliability, 'limited');
      expect(d.suggestedQuestions, isNotEmpty);
    });

    test('missing numbers stay null instead of becoming zero', () {
      final d = InsightsDashboard.fromJson(const {});
      expect(d.overview.academyAverage, isNull);
      expect(d.fees.collectionRate, isNull);
      expect(d.monthly, isEmpty);
      final s = StudentRiskSummary.fromJson(const {'studentId': 'x'});
      expect(s.average, isNull);
      expect(s.attendancePct, isNull);
    });

    test('student page, details and answers', () {
      final page = StudentRiskPage.fromJson(
          Map<String, dynamic>.from(_ins['students'] as Map));
      expect(page.items.length, 20);
      expect(page.hasMore, isTrue);
      expect(page.items.first.primaryAction, isNotEmpty);
      final detail = StudentRiskDetail.fromJson(
          Map<String, dynamic>.from(_ins['detail'] as Map));
      expect(detail.actions, isNotEmpty);
      expect(detail.history, isNotEmpty);
      expect(detail.challans, isNotEmpty);
      final answer = InsightAnswer.fromJson(
          Map<String, dynamic>.from(_ins['answer'] as Map));
      expect(answer.available, isTrue);
      expect(answer.figures, isNotEmpty);
      expect(answer.chart, isNotEmpty);
    });
  });

  group('AI Insights dashboard', () {
    setUpAll(loadRealFonts);

    Future<List<http.BaseRequest>> pumpDashboard(WidgetTester tester,
        {dynamic dashboard,
        int status = 200,
        Size size = const Size(1366, 2400)}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final log = <http.BaseRequest>[];
      await http.runWithClient(() async {
        final auth = await signedInAuth('admin@demo.taleemplus');
        await tester.pumpWidget(await buildApp(tester,
            home: const AdminAiPredictionScreen(), auth: auth));
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      },
          () => _backend(admin, log,
              dashboard: dashboard, dashboardStatus: status));
      return log;
    }

    testWidgets('renders every analytics section with real-data charts',
        (tester) async {
      final log = await pumpDashboard(tester);
      // Exactly one dashboard request per open — no duplicate calls.
      final loads =
          log.where((r) => r.url.path.endsWith('/admin/ml/insights')).toList();
      expect(loads.length, 1);
      expect(loads.single.url.queryParameters['refresh'], '1');
      for (final title in [
        'Student performance overview',
        'Student risk analysis',
        'Recommended actions',
        'Ask about your academy',
        'Monthly academic progress',
        'Previous vs latest assessment',
        'Class-wise performance',
        'Subject strength analysis',
        'Fee collection',
        'AI forecasting',
      ]) {
        expect(find.text(title), findsOneWidget, reason: title);
      }
      expect(find.byType(PieChart), findsNWidgets(2));
      expect(find.byType(LineChart), findsOneWidget);
      expect(find.byType(BarChart), findsNWidgets(2));
      expect(find.text('Excellent'), findsOneWidget);
      expect(find.text('High risk'), findsOneWidget);
      expect(find.textContaining('Rs '), findsWidgets);
    });

    testWidgets('shows no technical ML metrics or raw model data',
        (tester) async {
      await pumpDashboard(tester);
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
          .join('\n');
      for (final word in _technical) {
        expect(texts.contains(word), isFalse, reason: 'found "$word"');
      }
      expect(texts.contains('{'), isFalse, reason: 'raw JSON/map rendered');
    });

    testWidgets('shows a retryable error state when the API fails',
        (tester) async {
      await pumpDashboard(tester, dashboard: 'Server error', status: 500);
      expect(find.text('Insights could not be loaded'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.byType(PieChart), findsNothing);
    });

    testWidgets('shows honest empty states for an academy with no records',
        (tester) async {
      await pumpDashboard(tester, dashboard: {
        'overview': {'total_students': 0},
        'risk': {},
        'trends': {'monthly': [], 'classes': [], 'exam_comparison': []},
        'subjects': {'list': []},
        'fees': {'challans': 0, 'monthly': []},
        'recommendations': [],
        'notes': ['No assessment results are recorded for these students yet.'],
      });
      expect(find.text('No enrolled students yet.'), findsNWidgets(2));
      expect(find.text('No dated assessment results yet.'), findsOneWidget);
      expect(find.text('No fee challans are recorded yet.'), findsOneWidget);
      expect(find.textContaining('No action needed right now'), findsOneWidget);
      expect(
          find.text(
              'No assessment results are recorded for these students yet.'),
          findsOneWidget);
      expect(find.byType(PieChart), findsNothing);
    });

    testWidgets('answers a suggested question from the API', (tester) async {
      final log = await pumpDashboard(tester);
      final chip = find.widgetWithText(
          ActionChip, 'Which subject needs the most attention?');
      await tester.ensureVisible(chip);
      await http.runWithClient(() async {
        await tester.tap(chip);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }, () => _backend(admin, log));
      final ask = log
          .whereType<http.Request>()
          .where((r) => r.url.path.endsWith('/admin/ml/insights/ask'));
      expect(ask.length, 1);
      expect(jsonDecode(ask.single.body)['question'],
          'Which subject needs the most attention?');
      expect(find.text((_ins['answer'] as Map)['answer'] as String),
          findsOneWidget);
      expect(find.text('Source: academy database records'), findsOneWidget);
    });

    testWidgets('lays out on a 320px phone without overflow', (tester) async {
      final errors = <String>[];
      final previous = FlutterError.onError;
      FlutterError.onError = (d) => errors.add(d.exceptionAsString());
      try {
        await pumpDashboard(tester, size: const Size(320, 4000));
      } finally {
        FlutterError.onError = previous;
      }
      expect(errors, isEmpty);
    }, skip: !realFontsAvailable);
  });

  group('student risk screens', () {
    testWidgets('list filters by risk and opens details', (tester) async {
      tester.view.physicalSize = const Size(1000, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final log = <http.BaseRequest>[];
      await http.runWithClient(() async {
        final auth = await signedInAuth('admin@demo.taleemplus');
        await tester.pumpWidget(await buildApp(tester,
            home: const StudentRiskScreen(initialRisk: 'attention'),
            auth: auth));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final first = log.lastWhere(
            (r) => r.url.path.endsWith('/admin/ml/insights/students'));
        expect(first.url.queryParameters['risk'], 'attention');
        expect(first.url.queryParameters['page'], '1');
        final items = (_ins['students'] as Map)['items'] as List;
        expect(find.byType(StudentRiskCard), findsWidgets);
        expect(
            find.text((items.first as Map)['name'] as String), findsOneWidget);
        expect(find.text('24 students'), findsOneWidget);

        await tester.tap(find.widgetWithText(ChoiceChip, 'High (3)'));
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final filtered = log.lastWhere(
            (r) => r.url.path.endsWith('/admin/ml/insights/students'));
        expect(filtered.url.queryParameters['risk'], 'high');

        await tester.tap(find.byType(StudentRiskCard).first);
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.byType(StudentRiskDetailScreen), findsOneWidget);
        expect(find.text('Why this student is flagged'), findsOneWidget);
        expect(find.text('Recommended intervention'), findsOneWidget);
      }, () => _backend(admin, log));
    });

    testWidgets('detail screen shows history, attendance and fees',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final log = <http.BaseRequest>[];
      final detail = _ins['detail'] as Map;
      final profile = detail['profile'] as Map;
      await http.runWithClient(() async {
        final auth = await signedInAuth('admin@demo.taleemplus');
        await tester.pumpWidget(await buildApp(tester,
            home: StudentRiskDetailScreen(
                studentId: profile['studentId'] as String,
                studentName: profile['name'] as String),
            auth: auth));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }, () => _backend(admin, log));
      expect(
          log
              .where((r) => r.url.path.contains('/admin/ml/insights'))
              .single
              .url
              .path,
          endsWith('/admin/ml/insights/students/${profile['studentId']}'));
      for (final title in [
        'Academic history',
        'Subjects',
        'Attendance history',
        'Fee record',
        'Recent results',
      ]) {
        expect(find.text(title), findsOneWidget, reason: title);
      }
      for (final action in (profile['actions'] as List).cast<String>()) {
        expect(find.text(action), findsOneWidget);
      }
      expect(find.byType(LineChart), findsOneWidget);
    });
  });
}
