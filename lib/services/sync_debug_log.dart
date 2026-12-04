import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Local diagnostics. Callers must pass only operational context, never user data.
class SyncDebugLog extends ChangeNotifier {
  SyncDebugLog._();
  static final instance = SyncDebugLog._();
  static const enabledKey = 'sync_debug_log_enabled';
  static const _entriesKey = 'sync_debug_log_entries';
  static const maxEntries = 300;
  static const _maxEntryLength = 10000;
  static const _maxHistoryLength = 500000;

  // Keep only in-app code locations. Raw stacks may contain URLs or paths.
  static final _appFrame = RegExp(
    r'^#\d+\s+[^\r\n]* \((package:yibubang/[a-zA-Z0-9_./]+\.dart:\d+(?::\d+)?)\)$',
  );
  static final _sensitiveHeader = RegExp(
    r'(^|\n)([ \t]*(?:set-cookie|cookie|authorization):)[^\r\n]*',
    caseSensitive: false,
  );
  static final _urlCredentials = RegExp(r'(https?://)[^\s/@]+@');
  static final _bearer = RegExp(r'\bBearer\s+[^\s,;]+', caseSensitive: false);
  static final _sensitiveAssignment = RegExp(
    r'''(["']?(?:access[_-]?token|refresh[_-]?token|token|authorization|password|passwd|secret|cookie|credential|api[_-]?key)["']?\s*[:=]\s*)(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,"';&}]+)''',
    caseSensitive: false,
  );
  static final _urlSecret = RegExp(
    r'([?&](?:access_token|refresh_token|token|key|api_key|password|secret)=)[^&#\s]+',
    caseSensitive: false,
  );

  Future<void> _writes = Future<void>.value();

  List<String> entries(SharedPreferences prefs) =>
      prefs.getStringList(_entriesKey) ?? const [];

  Future<void> record(String message) => _append(message);

  /// Records the error type and in-app stack locations, not exception payloads.
  ///
  /// Callers must use constant operation labels. Exception messages can contain
  /// credentials, response bodies or SQLite parameters and are never persisted.
  Future<void> recordError({
    required String area,
    required String action,
    required Object error,
    required StackTrace stackTrace,
    int? sqliteCode,
  }) {
    final frames = stackTrace
        .toString()
        .split('\n')
        .map((line) => _appFrame.firstMatch(line.trim())?.group(1))
        .whereType<String>()
        .take(12);
    final details = StringBuffer()
      ..writeln('ERROR [$area] $action')
      ..write('Exception: ${error.runtimeType}');
    if (sqliteCode != null) details.write(' · SQLite $sqliteCode');
    for (final frame in frames) {
      details.write('\n$frame');
    }
    return _append(details.toString());
  }

  String _sanitize(String value) => value
      .replaceAllMapped(
        _sensitiveHeader,
        (match) => '${match[1]}${match[2]} [REDACTED]',
      )
      .replaceAllMapped(_urlCredentials, (match) => '${match[1]}[REDACTED]@')
      .replaceAll(_bearer, 'Bearer [REDACTED]')
      .replaceAllMapped(
        _sensitiveAssignment,
        (match) => '${match[1]}[REDACTED]',
      )
      .replaceAllMapped(_urlSecret, (match) => '${match[1]}[REDACTED]');

  Future<void> _append(String message) => _write((prefs) async {
    if (prefs.getBool(enabledKey) != true) return false;
    final history = [...entries(prefs)];
    final timestamp = DateTime.now().toIso8601String().substring(0, 19);
    final content = _sanitize(message);
    final clipped = content.length <= _maxEntryLength
        ? content
        : '${content.substring(0, _maxEntryLength)}\n[entry truncated]';
    history.add('$timestamp  $clipped');
    while (history.length > maxEntries ||
        history.fold<int>(0, (total, entry) => total + entry.length) >
            _maxHistoryLength) {
      history.removeAt(0);
    }
    return prefs.setStringList(_entriesKey, history);
  });

  Future<void> clear() => _write((prefs) => prefs.remove(_entriesKey));

  Future<void> _write(Future<bool> Function(SharedPreferences) operation) {
    _writes = _writes.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (await operation(prefs)) notifyListeners();
      } catch (error) {
        debugPrint(
          '[app-debug] Failed to save diagnostics (${error.runtimeType})',
        );
      }
    });
    return _writes;
  }
}
