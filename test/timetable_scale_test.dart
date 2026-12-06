// Timetable screens at academy scale: the admin list must stay lazy with
// thousands of slots, and personal views must show academy-wide breaks.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:taleemplus_app/features/admin/screens/timetable_management_screen.dart';
import 'package:taleemplus_app/features/student/screens/my_timetable_screen.dart';

import 'support/fake_api.dart';

Map<String, dynamic> _slot(int i,
        {required int day,
        required int start,
        String classId = 'class-x',
        bool isBreak = false,
        String subject = 'Mathematics'}) =>
    {
      'id': 'slot-$i',
      'academy_id': 'a',
      'is_break': isBreak,
      'class_id': isBreak ? '' : classId,
      'class_name': isBreak ? '' : '9th Class',
      'section': isBreak ? '' : 'C',
      'subject': isBreak ? 'Break' : subject,
      'teacher_id': isBreak ? '' : 't-$i',
      'teacher_name': isBreak ? '' : 'Scale Teacher $i',
      'day_of_week': day,
      'start_minutes': start,
      'end_minutes': start + 40,
      'room': isBreak ? '' : 'Block A - Room 103',
      'semester': 'Winter 2026',
      'effective_from': '2026-12-01T00:00:00.000Z',
    };

void main() {
  setUpAll(loadRealFonts);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  MockClient backend(Map<String, dynamic> fx, List<dynamic> timetable) =>
      MockClient((req) async {
        final path = req.url.path.split('/api/v2').last;
        if (req.method == 'GET' && path == '/timetable') {
          return http.Response(
              jsonEncode({'success': true, 'data': timetable}), 200,
              headers: {'content-type': 'application/json'});
        }
        return fixtureResponse(fx, req);
      });

  testWidgets('admin timetable renders 2,000+ slots lazily, grouped by day',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final fx = Map<String, dynamic>.from(loadFixtures()['admin'] as Map);
    final slots = [
      for (var i = 0; i < 2160; i++)
        _slot(i, day: 1 + i % 6, start: 800 + 40 * (i % 5)),
      for (var d = 1; d <= 6; d++)
        _slot(9000 + d, day: d, start: 920, isBreak: true),
    ];
    await http.runWithClient(() async {
      final auth = await signedInAuth('admin@demo.taleemplus');
      await tester.pumpWidget(await buildApp(tester,
          home: const TimetableManagementScreen(), auth: auth));
      await settle(tester);

      expect(find.text('MONDAY  •  361'), findsOneWidget);
      final built = find.textContaining('Scale Teacher').evaluate().length;
      expect(built, greaterThan(0));
      expect(built, lessThan(60),
          reason: 'only visible slot cards should be built');

      // Scroll the (vertical) slot list until Tuesday's header is built.
      final list = find.byWidgetPredicate(
          (w) => w is ListView && w.scrollDirection == Axis.vertical);
      expect(list, findsOneWidget);
      for (var i = 0;
          i < 200 && find.text('TUESDAY  •  361').evaluate().isEmpty;
          i++) {
        await tester.drag(list, const Offset(0, -600));
        await tester.pump();
      }
      expect(find.text('TUESDAY  •  361'), findsOneWidget);
      expect(
          find.textContaining('Scale Teacher').evaluate().length, lessThan(60));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }, () => backend(fx, slots));
  });

  testWidgets('student timetable shows lessons and the academy break',
      (tester) async {
    final fx = Map<String, dynamic>.from(loadFixtures()['student'] as Map);
    final classId = ((fx['GET /classes'] as List).first as Map)['id'] as String;
    final slots = [
      _slot(1, day: 1, start: 800, classId: classId, subject: 'Physics'),
      _slot(2, day: 1, start: 920, isBreak: true),
      _slot(3, day: 1, start: 940, classId: classId, subject: 'Physics'),
    ];
    await http.runWithClient(() async {
      final auth = await signedInAuth('student@demo.taleemplus');
      await tester.pumpWidget(
          await buildApp(tester, home: const MyTimetableScreen(), auth: auth));
      await settle(tester);
      expect(find.text('MONDAY'), findsOneWidget);
      expect(find.text('Break'), findsOneWidget);
      expect(find.textContaining('Scale Teacher'), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }, () => backend(fx, slots));
  });

  testWidgets('student with no published timetable sees the empty state',
      (tester) async {
    final fx = Map<String, dynamic>.from(loadFixtures()['student'] as Map);
    await http.runWithClient(() async {
      final auth = await signedInAuth('student@demo.taleemplus');
      await tester.pumpWidget(
          await buildApp(tester, home: const MyTimetableScreen(), auth: auth));
      await settle(tester);
      expect(find.text('No timetable has been published for your classes yet.'),
          findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }, () => backend(fx, const []));
  });
}
