import 'dart:async';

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
  final _cancelled = Completer<void>();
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
    if (!_cancelled.isCompleted) _cancelled.complete();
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
    if (_cancelled.isCompleted) throw SyncCancelled(requestSent: _writeSent);
  }

  Future<T> run<T>(Future<T> Function() work) async {
    _active.add(this);
    try {
      await check();
      return await runZoned(work, zoneValues: {_zoneKey: this});
    } finally {
      _active.remove(this);
    }
  }

  /// 仅用于可安全重放的网络读取。发出的非幂等写请求继续等待 ACK。
  Future<T> read<T>(Future<T> pending, void Function() abort) async {
    final stopped = _cancelled.future.then<T>((_) {
      abort();
      throw SyncCancelled(requestSent: _writeSent);
    });
    final result = await Future.any([pending, stopped]);
    await check();
    return result;
  }

  Future<void> delay(Duration duration) async {
    final done = Completer<void>();
    final timer = Timer(duration, done.complete);
    try {
      await read(done.future, timer.cancel);
    } finally {
      timer.cancel();
    }
  }

  static Future<void> checkpoint() async => current?.check();
}
