import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/web/web_breakpoints.dart';
import '../../../logic/auth_provider.dart';
import '../../../widgets/gradient_background.dart';
import '../../../widgets/web/web_nav_items.dart';
import '../../../widgets/web/web_shell.dart';

/// Web shell (sidebar) on wide web, a plain Scaffold elsewhere — matching the
/// AI Insights dashboard so drill-down screens feel like part of it.
Widget insightsScaffold(BuildContext context,
    {required String title, required Widget body, List<Widget>? actions}) {
  if (kIsWeb && !WebBreakpoints.isCompact(context)) {
    return WebAppShell(
      title: title,
      titleIcon: Icons.auto_awesome_rounded,
      navSections: buildAdminNavSections(context,
          onDashboard: () => Navigator.of(context).popUntil((r) => r.isFirst)),
      activeNavId: 'ai_prediction',
      user: context.watch<AuthProvider>().currentUser,
      onLogout: () => performWebLogout(context),
      body: body,
    );
  }
  return Scaffold(
    appBar: AppBar(
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      backgroundColor: Colors.transparent,
      elevation: 0,
      actions: actions,
    ),
    body: GradientBackground(child: SafeArea(child: body)),
  );
}
