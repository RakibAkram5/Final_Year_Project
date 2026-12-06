import 'api_client.dart';

/// Typed client for the admin AI Insights API (`/admin/ml/insights*`).
///
/// Every value comes from the backend, which computes it from the academy's
/// own records. Parsing is lenient: a missing number stays `null` (never 0)
/// so the UI can show "unavailable" instead of a fabricated value.
class InsightsService {
  final ApiClient _api;
  InsightsService({ApiClient? api}) : _api = api ?? ApiClient();

  static String _query(Map<String, String?> params) {
    final entries = params.entries
        .where((e) => e.value != null && e.value!.isNotEmpty)
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value!)}');
    return entries.isEmpty ? '' : '?${entries.join('&')}';
  }

  Future<InsightsDashboard> dashboard(
      {String? sectionId, bool refresh = false}) async {
    final query =
        _query({'sectionId': sectionId, 'refresh': refresh ? '1' : null});
    final res = await _api.get('/admin/ml/insights$query',
        timeout: const Duration(seconds: 60));
    if (res is! Map) {
      throw const FormatException('Unexpected insights response.');
    }
    return InsightsDashboard.fromJson(_map(res));
  }

  /// [recommendation] narrows the list to exactly the students behind one
  /// recommended action (its id from the dashboard); each item then carries
  /// the record-level facts that action is based on ([StudentRiskSummary.focus]).
  Future<StudentRiskPage> students({
    String? search,
    String? risk,
    String? recommendation,
    String? sectionId,
    String sort = 'priority',
    int page = 1,
    int pageSize = 20,
  }) async {
    final query = _query({
      'search': search,
      'risk': risk,
      'recommendation': recommendation,
      'sectionId': sectionId,
      'sort': sort,
      'page': '$page',
      'pageSize': '$pageSize',
    });
    final res = await _api.get('/admin/ml/insights/students$query',
        timeout: const Duration(seconds: 60));
    if (res is! Map) throw const FormatException('Unexpected student list.');
    return StudentRiskPage.fromJson(_map(res));
  }

  Future<StudentRiskDetail> student(String studentId) async {
    final res = await _api.get(
        '/admin/ml/insights/students/${Uri.encodeComponent(studentId)}',
        timeout: const Duration(seconds: 60));
    if (res is! Map) throw const FormatException('Unexpected student details.');
    return StudentRiskDetail.fromJson(_map(res));
  }

  Future<InsightAnswer> ask(String question, {String? sectionId}) async {
    final res = await _api.post(
        '/admin/ml/insights/ask',
        {
          'question': question,
          if (sectionId != null && sectionId.isNotEmpty) 'sectionId': sectionId,
        },
        timeout: const Duration(seconds: 60));
    if (res is! Map) throw const FormatException('Unexpected answer.');
    return InsightAnswer.fromJson(_map(res));
  }

  /// Starts the ML service's background retraining (admin action).
  Future<void> updateModels() => _api.post('/admin/ml/retrain', {});
}

// --- Dashboard -------------------------------------------------------------

class SectionOption {
  final String id;
  final String label;
  final int students;
  const SectionOption(this.id, this.label, this.students);
  factory SectionOption.fromJson(Map<String, dynamic> j) =>
      SectionOption(_str(j['id']), _str(j['label']), _int(j['students']) ?? 0);
}

class PerformanceOverview {
  final int totalStudents, assessed, excellent, average, needsImprovement;
  final int notAssessed, totalAssessments;
  final double? academyAverage;
  final Map<String, String> bands;
  const PerformanceOverview({
    this.totalStudents = 0,
    this.assessed = 0,
    this.excellent = 0,
    this.average = 0,
    this.needsImprovement = 0,
    this.notAssessed = 0,
    this.totalAssessments = 0,
    this.academyAverage,
    this.bands = const {},
  });
  factory PerformanceOverview.fromJson(Map<String, dynamic> j) =>
      PerformanceOverview(
        totalStudents: _int(j['total_students']) ?? 0,
        assessed: _int(j['assessed']) ?? 0,
        excellent: _int(j['excellent']) ?? 0,
        average: _int(j['average']) ?? 0,
        needsImprovement: _int(j['needs_improvement']) ?? 0,
        notAssessed: _int(j['not_assessed']) ?? 0,
        totalAssessments: _int(j['total_assessments']) ?? 0,
        academyAverage: _double(j['academy_average']),
        bands: _map(j['bands']).map((k, v) => MapEntry(k, _str(v))),
      );
}

class RiskSummary {
  final int high, medium, low, insufficientData;
  final String rule;
  const RiskSummary(
      {this.high = 0,
      this.medium = 0,
      this.low = 0,
      this.insufficientData = 0,
      this.rule = ''});
  int get assessed => high + medium + low;
  factory RiskSummary.fromJson(Map<String, dynamic> j) => RiskSummary(
        high: _int(j['high']) ?? 0,
        medium: _int(j['medium']) ?? 0,
        low: _int(j['low']) ?? 0,
        insufficientData: _int(j['insufficient_data']) ?? 0,
        rule: _str(j['rule']),
      );
}

class MonthPoint {
  final String month, label;
  final double? average;
  final int assessments, students;
  const MonthPoint(
      this.month, this.label, this.average, this.assessments, this.students);
  factory MonthPoint.fromJson(Map<String, dynamic> j) => MonthPoint(
      _str(j['month']),
      _str(j['label'], _str(j['month'])),
      _double(j['average']),
      _int(j['assessments']) ?? 0,
      _int(j['students']) ?? 0);
}

class ClassPerformance {
  final String label;
  final String? sectionId;
  final double? average;
  final int assessments, students;
  const ClassPerformance(this.label, this.sectionId, this.average,
      this.assessments, this.students);
  factory ClassPerformance.fromJson(Map<String, dynamic> j) => ClassPerformance(
      _str(j['label']),
      j['sectionId']?.toString(),
      _double(j['average']),
      _int(j['assessments']) ?? 0,
      _int(j['students']) ?? 0);
}

class ExamComparison {
  final String subject;
  final double? previous, current, change;
  final int students;
  const ExamComparison(
      this.subject, this.previous, this.current, this.change, this.students);
  factory ExamComparison.fromJson(Map<String, dynamic> j) => ExamComparison(
      _str(j['subject']),
      _double(j['previous']),
      _double(j['current']),
      _double(j['change']),
      _int(j['students']) ?? 0);
}

class SubjectStat {
  final String subject;
  final double? average;
  final int assessments, students, belowPass;
  final double? shareBelowPass;
  final bool needsAttention;
  const SubjectStat(this.subject, this.average, this.assessments, this.students,
      this.belowPass, this.shareBelowPass, this.needsAttention);
  factory SubjectStat.fromJson(Map<String, dynamic> j) => SubjectStat(
      _str(j['subject']),
      _double(j['average']),
      _int(j['assessments']) ?? 0,
      _int(j['students']) ?? 0,
      _int(j['below_pass']) ?? 0,
      _double(j['share_below_pass']),
      j['needs_attention'] == true);
}

class SubjectAnalysis {
  final SubjectStat? strongest, weakest;
  final List<SubjectStat> list;
  final List<String> needsAttention;
  const SubjectAnalysis(
      {this.strongest,
      this.weakest,
      this.list = const [],
      this.needsAttention = const []});
  factory SubjectAnalysis.fromJson(Map<String, dynamic> j) {
    final list =
        _list(j['list']).map((e) => SubjectStat.fromJson(_map(e))).toList();
    SubjectStat? find(dynamic ref) {
      final name = _map(ref)['subject']?.toString();
      if (name == null) return null;
      for (final s in list) {
        if (s.subject == name) return s;
      }
      return null;
    }

    return SubjectAnalysis(
      strongest: find(j['strongest']),
      weakest: find(j['weakest']),
      list: list,
      needsAttention: _list(j['needs_attention']).map((e) => '$e').toList(),
    );
  }
}

class FeeMonth {
  final String period, label;
  final double billed, collected, pending, overdue;
  final double? collectionRate;
  const FeeMonth(this.period, this.label, this.billed, this.collected,
      this.pending, this.overdue, this.collectionRate);
  factory FeeMonth.fromJson(Map<String, dynamic> j) => FeeMonth(
      _str(j['period']),
      _str(j['label'], _str(j['period'])),
      _double(j['billed']) ?? 0,
      _double(j['collected']) ?? 0,
      _double(j['pending']) ?? 0,
      _double(j['overdue']) ?? 0,
      _double(j['collection_rate']));
}

class FeeInsights {
  final String currency;
  final int challans, overdueChallans;
  final double billed, collected, pending, overdue;
  final double? collectionRate;
  final List<FeeMonth> monthly;
  const FeeInsights({
    this.currency = 'PKR',
    this.challans = 0,
    this.overdueChallans = 0,
    this.billed = 0,
    this.collected = 0,
    this.pending = 0,
    this.overdue = 0,
    this.collectionRate,
    this.monthly = const [],
  });
  factory FeeInsights.fromJson(Map<String, dynamic> j) => FeeInsights(
        currency: _str(j['currency'], 'PKR'),
        challans: _int(j['challans']) ?? 0,
        overdueChallans: _int(j['overdue_challans']) ?? 0,
        billed: _double(j['billed']) ?? 0,
        collected: _double(j['collected']) ?? 0,
        pending: _double(j['pending']) ?? 0,
        overdue: _double(j['overdue']) ?? 0,
        collectionRate: _double(j['collection_rate']),
        monthly:
            _list(j['monthly']).map((e) => FeeMonth.fromJson(_map(e))).toList(),
      );
}

class StudentRef {
  final String studentId, name, classLabel, risk, detail;
  const StudentRef(
      this.studentId, this.name, this.classLabel, this.risk, this.detail);
  factory StudentRef.fromJson(Map<String, dynamic> j) => StudentRef(
      _str(j['studentId']),
      _str(j['name'], 'Student'),
      _str(j['classLabel']),
      _str(j['risk']),
      _str(j['detail']));
}

class Recommendation {
  final String id, category, priority, title, detail;
  final int count;
  final List<StudentRef> students;
  const Recommendation(this.id, this.category, this.priority, this.title,
      this.detail, this.count, this.students);
  factory Recommendation.fromJson(Map<String, dynamic> j) => Recommendation(
        _str(j['id']),
        _str(j['category']),
        _str(j['priority'], 'medium'),
        _str(j['title']),
        _str(j['detail']),
        _int(j['count']) ?? 0,
        _list(j['students']).map((e) => StudentRef.fromJson(_map(e))).toList(),
      );
}

/// Plain-language state of one AI model (no technical metrics).
class AiModelState {
  final bool active;
  final String? reliability; // good | moderate | limited | unverified
  final String summary;
  const AiModelState(
      {this.active = false, this.reliability, this.summary = ''});
  factory AiModelState.fromJson(Map<String, dynamic> j) => AiModelState(
      active: j['active'] == true,
      reliability: j['reliability']?.toString(),
      summary: _str(j['summary']));
}

class InsightsDashboard {
  final DateTime? generatedAt;
  final String? sectionId;
  final List<SectionOption> sections;
  final PerformanceOverview overview;
  final RiskSummary risk;
  final List<MonthPoint> monthly;
  final List<ClassPerformance> classes;
  final List<ExamComparison> examComparison;
  final SubjectAnalysis subjects;
  final FeeInsights fees;
  final int attentionCount;
  final List<StudentRiskSummary> attention;
  final List<Recommendation> recommendations;
  final AiModelState academicForecast, feeForecast;
  final List<String> suggestedQuestions;
  final List<String> notes;

  const InsightsDashboard({
    this.generatedAt,
    this.sectionId,
    this.sections = const [],
    this.overview = const PerformanceOverview(),
    this.risk = const RiskSummary(),
    this.monthly = const [],
    this.classes = const [],
    this.examComparison = const [],
    this.subjects = const SubjectAnalysis(),
    this.fees = const FeeInsights(),
    this.attentionCount = 0,
    this.attention = const [],
    this.recommendations = const [],
    this.academicForecast = const AiModelState(),
    this.feeForecast = const AiModelState(),
    this.suggestedQuestions = const [],
    this.notes = const [],
  });

  factory InsightsDashboard.fromJson(Map<String, dynamic> j) {
    final scope = _map(j['scope']);
    final trends = _map(j['trends']);
    final attention = _map(j['attention']);
    final ai = _map(j['ai']);
    return InsightsDashboard(
      generatedAt: ApiClient.parseDate(j['generated_at']),
      sectionId: scope['sectionId']?.toString(),
      sections: _list(scope['sections'])
          .map((e) => SectionOption.fromJson(_map(e)))
          .toList(),
      overview: PerformanceOverview.fromJson(_map(j['overview'])),
      risk: RiskSummary.fromJson(_map(j['risk'])),
      monthly: _list(trends['monthly'])
          .map((e) => MonthPoint.fromJson(_map(e)))
          .toList(),
      classes: _list(trends['classes'])
          .map((e) => ClassPerformance.fromJson(_map(e)))
          .toList(),
      examComparison: _list(trends['exam_comparison'])
          .map((e) => ExamComparison.fromJson(_map(e)))
          .toList(),
      subjects: SubjectAnalysis.fromJson(_map(j['subjects'])),
      fees: FeeInsights.fromJson(_map(j['fees'])),
      attentionCount: _int(attention['count']) ?? 0,
      attention: _list(attention['students'])
          .map((e) => StudentRiskSummary.fromJson(_map(e)))
          .toList(),
      recommendations: _list(j['recommendations'])
          .map((e) => Recommendation.fromJson(_map(e)))
          .toList(),
      academicForecast: AiModelState.fromJson(_map(ai['academic_forecast'])),
      feeForecast: AiModelState.fromJson(_map(ai['fee_forecast'])),
      suggestedQuestions:
          _list(j['suggested_questions']).map((e) => '$e').toList(),
      notes: _list(j['notes']).map((e) => '$e').toList(),
    );
  }
}

// --- Students --------------------------------------------------------------

class StudentRiskSummary {
  final String studentId, name, classLabel, risk;
  final String? rollNumber, performanceBand, trend, feeRisk;
  final List<String> sectionIds;
  final double? average, attendancePct;
  final int assessments;
  final double overdueAmount;
  final List<String> concerns;
  final String primaryAction;
  final bool isDemo; // seeded demo/test record
  /// Only in a recommendation drill-down: why the student is on that list.
  final RecommendationFocus? focus;

  const StudentRiskSummary({
    required this.studentId,
    required this.name,
    this.classLabel = '',
    this.risk = 'low',
    this.rollNumber,
    this.performanceBand,
    this.trend,
    this.feeRisk,
    this.sectionIds = const [],
    this.average,
    this.attendancePct,
    this.assessments = 0,
    this.overdueAmount = 0,
    this.concerns = const [],
    this.primaryAction = '',
    this.isDemo = false,
    this.focus,
  });

  factory StudentRiskSummary.fromJson(Map<String, dynamic> j) =>
      StudentRiskSummary(
        studentId: _str(j['studentId']),
        name: _str(j['name'], 'Student'),
        classLabel: _str(j['classLabel']),
        risk: _str(j['risk'], 'low'),
        rollNumber: j['rollNumber']?.toString(),
        performanceBand: j['performance_band']?.toString(),
        trend: j['trend']?.toString(),
        feeRisk: j['fee_risk']?.toString(),
        sectionIds: _list(j['sectionIds']).map((e) => '$e').toList(),
        average: _double(j['average']),
        attendancePct: _double(j['attendance_pct']),
        assessments: _int(j['assessments']) ?? 0,
        overdueAmount: _double(j['overdue_amount']) ?? 0,
        concerns: _list(j['concerns']).map((e) => '$e').toList(),
        primaryAction: _str(j['primary_action']),
        isDemo: j['is_demo'] == true,
        focus: j['focus'] is Map
            ? RecommendationFocus.fromJson(_map(j['focus']))
            : null,
      );
}

/// The record-level facts a recommended action is based on, for one student.
/// Which parts are filled depends on the recommendation's category.
class RecommendationFocus {
  final String reason;
  final List<SubjectFocus> subjects;
  final SubjectFocus? subject;
  final AttendanceFacts? attendance;
  final List<ParentContact> parents;
  final double overdueAmount, outstanding;
  final int overdueChallans;
  final List<OpenChallan> challans;
  final String? feeRisk;
  final List<MarkDecline> declines;
  final List<RecentMark> recentMarks;
  final ForecastFocus? forecast;
  final List<String> teachers; // subject teacher(s), subject actions only

  const RecommendationFocus({
    this.reason = '',
    this.subjects = const [],
    this.subject,
    this.attendance,
    this.parents = const [],
    this.overdueAmount = 0,
    this.outstanding = 0,
    this.overdueChallans = 0,
    this.challans = const [],
    this.feeRisk,
    this.declines = const [],
    this.recentMarks = const [],
    this.forecast,
    this.teachers = const [],
  });

  factory RecommendationFocus.fromJson(Map<String, dynamic> j) {
    final fees = _map(j['fees']);
    return RecommendationFocus(
      reason: _str(j['reason']),
      subjects: _list(j['subjects'])
          .map((e) => SubjectFocus.fromJson(_map(e)))
          .toList(),
      subject: j['subject'] is Map
          ? SubjectFocus.fromJson(_map(j['subject']))
          : null,
      attendance: j['attendance'] is Map
          ? AttendanceFacts.fromJson(_map(j['attendance']))
          : null,
      parents: _list(j['parents'])
          .map((e) => ParentContact.fromJson(_map(e)))
          .toList(),
      overdueAmount: _double(fees['overdue_amount']) ?? 0,
      outstanding: _double(fees['outstanding']) ?? 0,
      overdueChallans: _int(fees['overdue_challans']) ?? 0,
      challans: _list(j['challans'])
          .map((e) => OpenChallan.fromJson(_map(e)))
          .toList(),
      feeRisk: j['fee_risk']?.toString(),
      declines: _list(j['declines'])
          .map((e) => MarkDecline.fromJson(_map(e)))
          .toList(),
      recentMarks: _list(j['recent_marks'])
          .map((e) => RecentMark.fromJson(_map(e)))
          .toList(),
      forecast: j['forecast'] is Map
          ? ForecastFocus.fromJson(_map(j['forecast']))
          : null,
      teachers: _list(j['teachers']).map((e) => '$e').toList(),
    );
  }
}

class SubjectFocus {
  final String subject;
  final double? average, latest;
  final int assessments;
  const SubjectFocus(this.subject, this.average, this.latest, this.assessments);
  factory SubjectFocus.fromJson(Map<String, dynamic> j) => SubjectFocus(
      _str(j['subject']),
      _double(j['average']),
      _double(j['latest']),
      _int(j['assessments']) ?? 0);
}

class AttendanceFacts {
  final double? pct;
  final int present, late, absent, total;
  const AttendanceFacts(
      this.pct, this.present, this.late, this.absent, this.total);
  factory AttendanceFacts.fromJson(Map<String, dynamic> j) => AttendanceFacts(
      _double(j['pct']),
      _int(j['present']) ?? 0,
      _int(j['late']) ?? 0,
      _int(j['absent']) ?? 0,
      _int(j['total']) ?? 0);
}

class ParentContact {
  final String name;
  final String? phone, email;
  const ParentContact(this.name, this.phone, this.email);
  factory ParentContact.fromJson(Map<String, dynamic> j) => ParentContact(
      _str(j['name'], 'Parent'),
      j['phone']?.toString(),
      j['email']?.toString());
}

class OpenChallan {
  final String label, status;
  final String? number; // challan number
  final double amount;
  final DateTime? dueDate;
  const OpenChallan(this.label, this.amount, this.dueDate, this.status,
      [this.number]);
  factory OpenChallan.fromJson(Map<String, dynamic> j) => OpenChallan(
      _str(j['label'], _str(j['period'])),
      _double(j['amount']) ?? 0,
      ApiClient.parseDate(j['dueDate']),
      _str(j['status'], 'PENDING'),
      j['number']?.toString());
}

class MarkDecline {
  final String subject;
  final List<double> values;
  const MarkDecline(this.subject, this.values);
  factory MarkDecline.fromJson(Map<String, dynamic> j) => MarkDecline(
      _str(j['subject']),
      _list(j['values']).map((e) => _double(e)).whereType<double>().toList());
}

class RecentMark {
  final DateTime? date;
  final String title, subject;
  final double? percentage;
  const RecentMark(this.date, this.title, this.subject, this.percentage);
  factory RecentMark.fromJson(Map<String, dynamic> j) => RecentMark(
      ApiClient.parseDate(j['date']),
      _str(j['title']),
      _str(j['subject']),
      _double(j['percentage']));
}

class ForecastFocus {
  final String subject;
  final double? predicted;
  final String? reliability;
  const ForecastFocus(this.subject, this.predicted, this.reliability);
  factory ForecastFocus.fromJson(Map<String, dynamic> j) => ForecastFocus(
      _str(j['subject']),
      _double(j['predicted']),
      j['reliability']?.toString());
}

class StudentRiskPage {
  final List<StudentRiskSummary> items;
  final int page, pageSize, total, totalPages;
  final Map<String, int> counts;
  final List<SectionOption> sections;

  /// Set when the list was requested for a recommendation; [recommendation]
  /// is null when that action no longer applies to any student.
  final String? recommendationId;
  final Recommendation? recommendation;
  const StudentRiskPage({
    this.items = const [],
    this.page = 1,
    this.pageSize = 20,
    this.total = 0,
    this.totalPages = 1,
    this.counts = const {},
    this.sections = const [],
    this.recommendationId,
    this.recommendation,
  });
  bool get hasMore => page < totalPages;
  factory StudentRiskPage.fromJson(Map<String, dynamic> j) => StudentRiskPage(
        items: _list(j['items'])
            .map((e) => StudentRiskSummary.fromJson(_map(e)))
            .toList(),
        page: _int(j['page']) ?? 1,
        pageSize: _int(j['pageSize']) ?? 20,
        total: _int(j['total']) ?? 0,
        totalPages: _int(j['totalPages']) ?? 1,
        counts: _map(j['counts']).map((k, v) => MapEntry(k, _int(v) ?? 0)),
        sections: _list(j['sections'])
            .map((e) => SectionOption.fromJson(_map(e)))
            .toList(),
        recommendationId: j['recommendation_id']?.toString(),
        recommendation: j['recommendation'] is Map
            ? Recommendation.fromJson(_map(j['recommendation']))
            : null,
      );
}

class Concern {
  final String type, category, severity, text;
  const Concern(this.type, this.category, this.severity, this.text);
  factory Concern.fromJson(Map<String, dynamic> j) => Concern(_str(j['type']),
      _str(j['category']), _str(j['severity'], 'medium'), _str(j['text']));
}

class SubjectHistory {
  final String subject;
  final int assessments;
  final double? average, latest, previous;
  const SubjectHistory(
      this.subject, this.assessments, this.average, this.latest, this.previous);
  factory SubjectHistory.fromJson(Map<String, dynamic> j) => SubjectHistory(
      _str(j['subject']),
      _int(j['assessments']) ?? 0,
      _double(j['average']),
      _double(j['latest']),
      _double(j['previous']));
}

class AssessmentResult {
  final DateTime? date;
  final String title, subject, marks, grade;
  final double? percentage;
  const AssessmentResult(this.date, this.title, this.subject, this.percentage,
      this.marks, this.grade);
  factory AssessmentResult.fromJson(Map<String, dynamic> j) => AssessmentResult(
      ApiClient.parseDate(j['date']),
      _str(j['title'], 'Assessment'),
      _str(j['subject']),
      _double(j['percentage']),
      _str(j['marks']),
      _str(j['grade']));
}

class AttendanceMonth {
  final String month, label;
  final int present, late, absent, total;
  final double? pct;
  const AttendanceMonth(this.month, this.label, this.present, this.late,
      this.absent, this.total, this.pct);
  factory AttendanceMonth.fromJson(Map<String, dynamic> j) => AttendanceMonth(
      _str(j['month']),
      _str(j['label'], _str(j['month'])),
      _int(j['present']) ?? 0,
      _int(j['late']) ?? 0,
      _int(j['absent']) ?? 0,
      _int(j['total']) ?? 0,
      _double(j['pct']));
}

class ChallanRow {
  final String label, status;
  final double amount;
  final DateTime? dueDate, paidAt;
  const ChallanRow(
      this.label, this.status, this.amount, this.dueDate, this.paidAt);
  factory ChallanRow.fromJson(Map<String, dynamic> j) => ChallanRow(
      _str(j['label'], _str(j['period'])),
      _str(j['status']),
      _double(j['amount']) ?? 0,
      ApiClient.parseDate(j['dueDate']),
      ApiClient.parseDate(j['paidAt']));
}

class StudentRiskDetail {
  final StudentRiskSummary summary;
  final List<Concern> concerns;
  final List<String> actions;
  final List<SubjectHistory> subjects;
  final String? forecastSubject;
  final double? forecastPredicted;
  final List<AssessmentResult> history;
  final List<MonthPoint> monthlyAverage;
  final int windowDays;
  final int attTotal, attPresent, attLate, attAbsent;
  final double? attPct;
  final List<AttendanceMonth> attendanceMonthly;
  final List<String> recentAbsences;
  final double outstanding, overdueAmount;
  final int paidChallans, paidLate;
  final double? averageDaysLate;
  final List<ChallanRow> challans;
  final AiModelState academicForecast, feeForecast;

  const StudentRiskDetail({
    required this.summary,
    this.concerns = const [],
    this.actions = const [],
    this.subjects = const [],
    this.forecastSubject,
    this.forecastPredicted,
    this.history = const [],
    this.monthlyAverage = const [],
    this.windowDays = 90,
    this.attTotal = 0,
    this.attPresent = 0,
    this.attLate = 0,
    this.attAbsent = 0,
    this.attPct,
    this.attendanceMonthly = const [],
    this.recentAbsences = const [],
    this.outstanding = 0,
    this.overdueAmount = 0,
    this.paidChallans = 0,
    this.paidLate = 0,
    this.averageDaysLate,
    this.challans = const [],
    this.academicForecast = const AiModelState(),
    this.feeForecast = const AiModelState(),
  });

  factory StudentRiskDetail.fromJson(Map<String, dynamic> j) {
    final p = _map(j['profile']);
    final att = _map(j['attendance']);
    final recent = _map(att['recent']);
    final fees = _map(j['fees']);
    final forecast = _map(p['forecast']);
    final ai = _map(j['ai']);
    final pAtt = _map(p['attendance']);
    return StudentRiskDetail(
      summary: StudentRiskSummary(
        studentId: _str(p['studentId']),
        name: _str(p['name'], 'Student'),
        classLabel: _str(p['classLabel']),
        risk: _str(p['risk'], 'low'),
        rollNumber: p['rollNumber']?.toString(),
        performanceBand: p['performance_band']?.toString(),
        trend: p['trend']?.toString(),
        feeRisk: p['fee_risk']?.toString(),
        average: _double(p['average']),
        attendancePct: pAtt['judged'] == true ? _double(pAtt['pct']) : null,
        assessments: _int(p['assessments']) ?? 0,
        overdueAmount: _double(_map(p['fees'])['overdue_amount']) ?? 0,
        isDemo: p['is_demo'] == true,
      ),
      concerns:
          _list(p['concerns']).map((e) => Concern.fromJson(_map(e))).toList(),
      actions: _list(p['actions']).map((e) => '$e').toList(),
      subjects: _list(p['subjects'])
          .map((e) => SubjectHistory.fromJson(_map(e)))
          .toList(),
      forecastSubject: forecast['subject']?.toString(),
      forecastPredicted: _double(forecast['predicted']),
      history: _list(j['academic_history'])
          .map((e) => AssessmentResult.fromJson(_map(e)))
          .toList(),
      monthlyAverage: _list(j['monthly_average'])
          .map((e) => MonthPoint.fromJson(_map(e)))
          .toList(),
      windowDays: _int(att['window_days']) ?? 90,
      attTotal: _int(recent['total']) ?? 0,
      attPresent: _int(recent['present']) ?? 0,
      attLate: _int(recent['late']) ?? 0,
      attAbsent: _int(recent['absent']) ?? 0,
      attPct: _double(recent['pct']),
      attendanceMonthly: _list(att['monthly'])
          .map((e) => AttendanceMonth.fromJson(_map(e)))
          .toList(),
      recentAbsences: _list(att['recent_absences']).map((e) => '$e').toList(),
      outstanding: _double(fees['outstanding']) ?? 0,
      overdueAmount: _double(fees['overdue_amount']) ?? 0,
      paidChallans: _int(fees['paid_challans']) ?? 0,
      paidLate: _int(fees['paid_late']) ?? 0,
      averageDaysLate: _double(fees['average_days_late']),
      challans: _list(fees['challans'])
          .map((e) => ChallanRow.fromJson(_map(e)))
          .toList(),
      academicForecast: AiModelState.fromJson(_map(ai['academic_forecast'])),
      feeForecast: AiModelState.fromJson(_map(ai['fee_forecast'])),
    );
  }
}

// --- Questions ---------------------------------------------------------------

class AnswerFigure {
  final String label, value;
  const AnswerFigure(this.label, this.value);
}

class AnswerPoint {
  final String label;
  final double value;
  const AnswerPoint(this.label, this.value);
}

class InsightAnswer {
  final String question, answer;
  final String? intent;
  final bool supported, available;
  final List<AnswerFigure> figures;
  final List<StudentRef> students;
  final String? chartUnit;
  final List<AnswerPoint> chart;
  final List<String> recommendations;
  final List<String> suggestions;

  const InsightAnswer({
    required this.question,
    required this.answer,
    this.intent,
    this.supported = false,
    this.available = false,
    this.figures = const [],
    this.students = const [],
    this.chartUnit,
    this.chart = const [],
    this.recommendations = const [],
    this.suggestions = const [],
  });

  factory InsightAnswer.fromJson(Map<String, dynamic> j) {
    final chart = _map(j['chart']);
    return InsightAnswer(
      question: _str(j['question']),
      answer: _str(j['answer']),
      intent: j['intent']?.toString(),
      supported: j['supported'] == true,
      available: j['available'] == true,
      figures: _list(j['figures']).map((e) {
        final m = _map(e);
        return AnswerFigure(_str(m['label']), _str(m['value']));
      }).toList(),
      students: _list(j['students'])
          .map((e) => StudentRef.fromJson(_map(e)))
          .toList(),
      chartUnit: chart['unit']?.toString(),
      chart: _list(chart['points'])
          .map((e) => _map(e))
          .where((m) => _double(m['value']) != null)
          .map((m) => AnswerPoint(_str(m['label']), _double(m['value'])!))
          .toList(),
      recommendations: _list(j['recommendations']).map((e) => '$e').toList(),
      suggestions: _list(j['suggestions']).map((e) => '$e').toList(),
    );
  }
}

// --- JSON helpers --------------------------------------------------------------

Map<String, dynamic> _map(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
List<dynamic> _list(dynamic v) => v is List ? v : const [];
String _str(dynamic v, [String fallback = '']) =>
    v == null ? fallback : v.toString();
double? _double(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString());
}

int? _int(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.round();
  return int.tryParse(v.toString());
}
