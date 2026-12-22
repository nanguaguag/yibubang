import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class SyncCancelled implements Exception {
  final bool requestSent;
  const SyncCancelled({this.requestSent = false});
  @override
  String toString() => '同步已暂停，未完成任务已保留';
}

/// 每次运行独立持有取消状态。取消只在事务边界生效，不提前释放数据库锁。
class SyncCancellation {
  static final _zoneKey = Object();
  static final _active = <SyncCancellation>{};
  static final _settingsChanged =
      StreamController<({String key, bool enabled})>.broadcast(sync: true);
  static Stream<({String key, bool enabled})> get settingsChanged =>
      _settingsChanged.stream;
  static bool _foreground = true;
  static bool get foreground => _foreground;
  static SyncCancellation? get current =>
      Zone.current[_zoneKey] as SyncCancellation?;

  final Set<String> settings;
  final bool automatic;
  final String? owner;
  final bool? loggedIn;
  final bool Function()? stillValid;
  bool _cancelled = false;
  final _waiters = <void Function()>{};
  // 每个任务按来源保留一个空闲连接。并发读取各用独立连接，超时只关闭自己的连接。
  final _idle = <String, http.Client>{};

  static Future<http.Response> withClient(
    Uri uri,
    Future<http.Response> Function(http.Client) send, {
    required bool replayable,
  }) async {
    final task = replayable ? current : null;
    final client = task?._idle.remove(uri.origin) ?? http.Client();
    var retained = false;
    try {
      final pending = send(client);
      if (task == null) return await pending;
      final result = await task.read(pending);
      if (_active.contains(task) && !task._idle.containsKey(uri.origin)) {
        task._idle[uri.origin] = client;
        retained = true;
      }
      return result;
    } finally {
      if (!retained) client.close();
    }
  }

  bool _writeSent = false;
  void markWriteSent() => _writeSent = true;

  SyncCancellation({
    this.settings = const {},
    this.automatic = true,
    this.owner,
    this.loggedIn,
    this.stillValid,
  });

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final stop in _waiters.toList()) {
      stop();
    }
  }

  static void settingDisabled(String key) {
    _settingsChanged.add((key: key, enabled: false));
    for (final task in _active) {
      if (task.settings.contains(key)) task.cancel();
    }
  }

  /// 必须在设置持久化后通知，恢复任务才能读到新开关值。
  static void settingEnabled(String key) {
    _settingsChanged.add((key: key, enabled: true));
  }

  static void setForeground(bool value) {
    _foreground = value;
    if (!value) {
      for (final task in _active) {
        if (task.automatic) task.cancel();
      }
    }
  }

  Future<void> check() async {
    final prefs = await SharedPreferences.getInstance();
    if ((stillValid != null && !stillValid!()) ||
        (automatic && !_foreground) ||
        (owner != null && prefs.getString('user_id') != owner) ||
        (loggedIn != null && prefs.getBool('loggedin') != loggedIn) ||
        settings.any((key) => prefs.getBool(key) == false)) {
      cancel();
    }
    if (_cancelled) throw SyncCancelled(requestSent: _writeSent);
  }

  Future<T> run<T>(Future<T> Function() work) async {
    _active.add(this);
    try {
      await check();
      return await runZoned(work, zoneValues: {_zoneKey: this});
    } finally {
      _active.remove(this);
      for (final client in _idle.values) {
        client.close();
      }
      _idle.clear();
    }
  }

  /// 仅用于可安全重放的网络读取。发出的非幂等写请求继续等待 ACK。
  Future<T> read<T>(Future<T> pending) async {
    final stopped = Completer<T>();
    void stop() =>
        stopped.completeError(SyncCancelled(requestSent: _writeSent));
    _waiters.add(stop);
    try {
      final race = Future.any([pending, stopped.future]);
      if (_cancelled) stop();
      final result = await race;
      await check();
      return result;
    } finally {
      _waiters.remove(stop);
    }
  }

  Future<void> delay(Duration duration) async {
    final done = Completer<void>();
    final timer = Timer(duration, done.complete);
    try {
      await read(done.future);
    } finally {
      timer.cancel();
    }
  }

  static Future<void> checkpoint() async => current?.check();
}
