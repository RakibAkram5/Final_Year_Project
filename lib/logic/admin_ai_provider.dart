import 'package:flutter/foundation.dart';

import '../data/remote/insights_service.dart';

/// State for the admin AI Insights dashboard.
///
/// All figures come from `GET /admin/ml/insights`, which the backend computes
/// from this academy's records (one request per load; no client-side
/// aggregation over every mark or challan). Questions are answered by
/// `POST /admin/ml/insights/ask`, which calculates numbers from the database.
class AdminAiProvider extends ChangeNotifier {
  AdminAiProvider({InsightsService? service})
      : _service = service ?? InsightsService();

  final InsightsService _service;

  InsightsDashboard? _data;
  bool _loading = false;
  String? _error;
  String? _sectionId;
  int _loadToken = 0;

  InsightsDashboard? get data => _data;
  bool get loading => _loading;
  String? get error => _error;
  String? get sectionId => _sectionId;

  InsightAnswer? _answer;
  bool _asking = false;
  String? _askError;
  InsightAnswer? get answer => _answer;
  bool get asking => _asking;
  String? get askError => _askError;

  bool _updatingModels = false;
  String? _modelMessage;
  bool get updatingModels => _updatingModels;
  String? get modelMessage => _modelMessage;

  /// Loads the dashboard. Overlapping calls are de-duplicated: only the most
  /// recent request may update the state.
  Future<void> load({String? sectionId, bool refresh = false}) async {
    final token = ++_loadToken;
    _sectionId = sectionId;
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final result =
          await _service.dashboard(sectionId: sectionId, refresh: refresh);
      if (token != _loadToken) return;
      _data = result;
    } catch (e) {
      if (token != _loadToken) return;
      _error = _message(e);
    } finally {
      if (token == _loadToken) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> ask(String question) async {
    final q = question.trim();
    if (q.length < 3 || _asking) return;
    _asking = true;
    _askError = null;
    notifyListeners();
    try {
      _answer = await _service.ask(q, sectionId: _sectionId);
    } catch (e) {
      _askError = _message(e);
    } finally {
      _asking = false;
      notifyListeners();
    }
  }

  void clearAnswer() {
    _answer = null;
    _askError = null;
    notifyListeners();
  }

  /// Requests a background model update on the ML service. Insights keep
  /// working from records while it runs.
  Future<void> updateModels() async {
    if (_updatingModels) return;
    _updatingModels = true;
    _modelMessage = null;
    notifyListeners();
    try {
      await _service.updateModels();
      _modelMessage =
          'AI models are updating in the background. Refresh in a few minutes to see the result.';
    } catch (e) {
      _modelMessage = 'Could not start the update: ${_message(e)}';
    } finally {
      _updatingModels = false;
      notifyListeners();
    }
  }

  static String _message(Object e) {
    final text = e.toString();
    return text.startsWith('Exception: ') ? text.substring(11) : text;
  }
}
