import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Why the last run ended, as Android reports it (ApplicationExitInfo).
enum ExitCause { lowMemory, nativeCrash, crash, freeze, killed, unknown }

/// A run that ended while the editor was in front of the user.
class CrashReport {
  CrashReport({
    required this.cause,
    required this.time,
    required this.details,
    this.project,
    this.lastSaved,
  });

  final ExitCause cause;
  final DateTime time;

  /// The project being edited, and when it was last saved.
  final String? project;
  final DateTime? lastSaved;

  /// Everything technical, as plain text to copy or send.
  final String details;
}

/// Keeps what is needed to explain a crash after the fact: the errors the
/// app caught, the last steps in the editor, memory use, and whether the
/// editor was open and in front when the app died (a run killed by the
/// system for memory never reaches Dart, so that marker is the only trace
/// it leaves). On the next launch [pending] holds the report.
class CrashReporter {
  CrashReporter._();
  static final CrashReporter instance = CrashReporter._();

  static const _channel = MethodChannel('pixora/device');
  static const _kSession = 'crash.session';
  static const _kErrors = 'crash.errors';

  SharedPreferences? _prefs;
  Map<String, Object?>? _session;
  final List<String> _steps = [];
  Timer? _flush;

  /// The report of the last run, if it crashed; shown once.
  CrashReport? pending;

  /// App version, for reports.
  String version = '';

  Future<void> init({required String version}) async {
    this.version = version;
    try {
      _prefs = await SharedPreferences.getInstance();
      pending = await _check();
    } catch (e) {
      debugPrint('Pixora: crash check failed: $e');
    }
    final flutter = FlutterError.onError;
    FlutterError.onError = (d) {
      _error('flutter', d.exceptionAsString(), d.stack, d.context?.toString());
      flutter?.call(d);
    };
    final platform = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (e, s) {
      _error('dart', '$e', s, null);
      return platform?.call(e, s) ?? false;
    };
  }

  // ------------------------------------------------------------ session

  /// The editor opened [project]: until [endEditing], dying in front of
  /// the user counts as a crash.
  void beginEditing(String project, {required String info}) {
    _steps.clear();
    _session = {
      'state': 'fg',
      'project': project,
      'info': info,
      'started': DateTime.now().millisecondsSinceEpoch,
    };
    _write(now: true);
    unawaited(_memory());
  }

  /// The app went to the background (true) or came back (false). Android
  /// may end a background app at any time: that is no crash.
  void background(bool hidden) {
    final s = _session;
    if (s == null) return;
    s['state'] = hidden ? 'bg' : 'fg';
    _write(now: true);
  }

  /// One step in the editor (an undoable change, a tool, a zoom level).
  void step(String text) {
    final t = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    _steps.add('${two(t.hour)}:${two(t.minute)}:${two(t.second)} $text');
    if (_steps.length > 30) _steps.removeAt(0);
    _write();
  }

  /// Extra facts for the report (zoom, cache sizes…), kept up to date.
  void fact(String key, String value) {
    final s = _session;
    if (s == null) return;
    final facts = (s['facts'] as Map<String, Object?>?) ?? {};
    facts[key] = value;
    s['facts'] = facts;
    _write();
  }

  void saved() {
    final s = _session;
    if (s == null) return;
    s['saved'] = DateTime.now().millisecondsSinceEpoch;
    _write(now: true);
    unawaited(_memory());
  }

  void endEditing() {
    _session = null;
    _flush?.cancel();
    unawaited(_prefs?.remove(_kSession));
  }

  Future<void> _memory() async {
    final m = await _call('memory');
    if (m is! Map) return;
    String mb(Object? v) => v is int ? '${(v / 1048576).round()} MB' : '?';
    fact(
      'memory',
      'free ${mb(m['avail'])} of ${mb(m['total'])}'
          '${m['low'] == true ? ' (LOW)' : ''}, native heap '
          '${mb(m['nativeHeap'])}, app limit ${m['largeMemoryClass']} MB, '
          'Android API ${m['sdk']}',
    );
  }

  void _write({bool now = false}) {
    final s = _session;
    if (s == null) return;
    s['steps'] = List.of(_steps);
    _flush?.cancel();
    void go() => unawaited(_prefs?.setString(_kSession, jsonEncode(s)));
    if (now) {
      go();
    } else {
      // At most every two seconds while editing.
      _flush = Timer(const Duration(seconds: 2), go);
    }
  }

  // ------------------------------------------------------------- errors

  void _error(String kind, String message, StackTrace? stack, String? where) {
    final p = _prefs;
    if (p == null) return;
    final list = p.getStringList(_kErrors) ?? [];
    final st = (stack?.toString() ?? '').split('\n').take(25).join('\n');
    list.add(
      jsonEncode({
        't': DateTime.now().millisecondsSinceEpoch,
        'k': kind,
        'm': message.length > 1500 ? message.substring(0, 1500) : message,
        'w': where,
        's': st,
      }),
    );
    while (list.length > 8) {
      list.removeAt(0);
    }
    unawaited(p.setStringList(_kErrors, list));
    step('ERROR $kind: ${message.split('\n').first}');
  }

  Future<Object?> _call(String method) async {
    if (kIsWeb) return null;
    try {
      return await _channel.invokeMethod<Object?>(method);
    } catch (_) {
      return null; // not Android, or an older build
    }
  }

  // ------------------------------------------------------------- report

  Future<CrashReport?> _check() async {
    final p = _prefs!;
    final raw = p.getString(_kSession);
    if (raw == null) return null;
    await p.remove(_kSession);
    final s = jsonDecode(raw) as Map<String, Object?>;
    if (s['state'] != 'fg') return null;
    final started = DateTime.fromMillisecondsSinceEpoch(s['started'] as int);

    final exit = await _call('lastExit');
    var cause = ExitCause.unknown;
    var when = DateTime.now();
    final out = StringBuffer();
    if (exit is Map && (exit['timestamp'] as int? ?? 0) >= started.millisecondsSinceEpoch) {
      when = DateTime.fromMillisecondsSinceEpoch(exit['timestamp'] as int);
      final reason = exit['reason'] as int? ?? 0;
      cause = switch (reason) {
        3 => ExitCause.lowMemory, // REASON_LOW_MEMORY
        9 => ExitCause.lowMemory, // REASON_EXCESSIVE_RESOURCE_USAGE
        5 => ExitCause.nativeCrash, // REASON_CRASH_NATIVE
        4 => ExitCause.crash, // REASON_CRASH
        6 => ExitCause.freeze, // REASON_ANR
        2 => ExitCause.killed, // REASON_SIGNALED
        _ => ExitCause.unknown,
      };
      // Closed by the user, an update or a settings change: no crash.
      if (const {1, 8, 10, 11, 12, 13, 14}.contains(reason)) return null;
      String mb(Object? kb) => kb is int ? '${(kb / 1024).round()} MB' : '?';
      out
        ..writeln('Android exit reason: ${_reasonName(reason)} ($reason)')
        ..writeln('Status: ${exit['status']}')
        ..writeln('Description: ${exit['description'] ?? '-'}')
        ..writeln(
          'Memory at exit: PSS ${mb(exit['pss'])}, RSS ${mb(exit['rss'])}',
        );
      final trace = exit['trace'];
      if (trace is String && trace.isNotEmpty) {
        out
          ..writeln()
          ..writeln('--- Thread dump (start) ---')
          ..writeln(trace.length > 6000 ? trace.substring(0, 6000) : trace);
      }
    } else {
      out.writeln(
        'Android exit reason: not reported (the app was in front when it '
        'stopped)',
      );
    }

    final errors = [
      for (final e in p.getStringList(_kErrors) ?? <String>[])
        jsonDecode(e) as Map<String, Object?>,
    ].where((e) => (e['t'] as int) >= started.millisecondsSinceEpoch).toList();
    await p.remove(_kErrors);
    if (cause == ExitCause.unknown && errors.isNotEmpty) cause = ExitCause.crash;

    final saved = s['saved'] is int
        ? DateTime.fromMillisecondsSinceEpoch(s['saved'] as int)
        : null;
    final head = StringBuffer()
      ..writeln('Pixora $version crash report')
      ..writeln('Time: ${when.toIso8601String()}')
      ..writeln('Editing since: ${started.toIso8601String()}')
      ..writeln('Project: ${s['project']} — ${s['info']}')
      ..writeln('Last saved: ${saved?.toIso8601String() ?? 'not this time'}');
    final facts = s['facts'];
    if (facts is Map) {
      for (final e in facts.entries) {
        head.writeln('${e.key}: ${e.value}');
      }
    }
    head
      ..writeln()
      ..write(out);
    if (errors.isNotEmpty) {
      head
        ..writeln()
        ..writeln('--- Errors caught ---');
      for (final e in errors) {
        final t = DateTime.fromMillisecondsSinceEpoch(e['t'] as int);
        head
          ..writeln('[${t.toIso8601String()}] ${e['k']}: ${e['m']}')
          ..writeln(e['w'] == null ? '' : 'While: ${e['w']}')
          ..writeln(e['s']);
      }
    }
    final steps = s['steps'];
    if (steps is List && steps.isNotEmpty) {
      head
        ..writeln()
        ..writeln('--- Last steps ---');
      for (final x in steps) {
        head.writeln(x);
      }
    }
    return CrashReport(
      cause: cause,
      time: when,
      project: s['project'] as String?,
      lastSaved: saved,
      details: head.toString().trim(),
    );
  }

  static String _reasonName(int r) => switch (r) {
    1 => 'EXIT_SELF',
    2 => 'SIGNALED',
    3 => 'LOW_MEMORY',
    4 => 'CRASH',
    5 => 'CRASH_NATIVE',
    6 => 'ANR',
    7 => 'INITIALIZATION_FAILURE',
    8 => 'PERMISSION_CHANGE',
    9 => 'EXCESSIVE_RESOURCE_USAGE',
    10 => 'USER_REQUESTED',
    11 => 'USER_STOPPED',
    12 => 'DEPENDENCY_DIED',
    13 => 'OTHER',
    14 => 'FREEZER',
    15 => 'PACKAGE_STATE_CHANGE',
    16 => 'PACKAGE_UPDATED',
    _ => 'UNKNOWN',
  };
}
