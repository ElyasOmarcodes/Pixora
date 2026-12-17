import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pixora/core/crash/crash_reporter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a run that died with the editor in front is reported once', () async {
    final started = DateTime.now().millisecondsSinceEpoch - 60000;
    SharedPreferences.setMockInitialValues({
      'crash.session': jsonEncode({
        'state': 'fg',
        'project': 'Book cover',
        'info': '58 layers',
        'started': started,
        'saved': started + 30000,
        'steps': ['12:00:01 move · 58 layers'],
      }),
      'crash.errors': [
        jsonEncode({
          't': started + 1000,
          'k': 'dart',
          'm': 'Out of memory',
          'w': null,
          's': '#0 main',
        }),
      ],
    });
    final r = CrashReporter.instance;
    await r.init(version: '9.9.9');
    final p = r.pending!;
    expect(p.project, 'Book cover');
    expect(p.lastSaved, isNotNull);
    expect(p.cause, ExitCause.crash);
    expect(p.details, contains('Out of memory'));
    expect(p.details, contains('move · 58 layers'));
    // Shown once: the marker is gone.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('crash.session'), isNull);
  });

  test('a run sent to the background is no crash', () async {
    SharedPreferences.setMockInitialValues({
      'crash.session': jsonEncode({
        'state': 'bg',
        'project': 'x',
        'info': '',
        'started': 0,
      }),
    });
    final r = CrashReporter.instance..pending = null;
    await r.init(version: '9.9.9');
    expect(r.pending, isNull);
  });
}
