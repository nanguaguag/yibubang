import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'ykb_encrypt.dart';

import '../db/durable_sync_queue.dart';
import '../services/auth_service.dart';
import '../services/sync_cancellation.dart';

/// 发起请求的基础函数，整合了请求头设置及全局登录状态的处理
Future<Map<String, dynamic>> basicReq(
  String url,
  Map<String, dynamic> params, {
  String channel = channelDefault,
  String method = "POST",
  String? expectedOwner,
  Duration timeout = const Duration(seconds: 20),
  bool promptRelogin = true,
}) async {
  await SyncCancellation.checkpoint();
  String timestamp = getTimestamp();
  SharedPreferences prefs = await SharedPreferences.getInstance();
  bool loggedin = prefs.getBool('loggedin') ?? false;

  if (expectedOwner != null &&
      (!loggedin || prefs.getString('user_id') != expectedOwner)) {
    throw StateError('同步账号已切换，任务保留');
  }

  // 如果已登录则附加登录信息
  final requestToken = loggedin ? prefs.getString('token') : null;
  if (loggedin) {
    params['token'] = requestToken ?? '';
    params['secret'] = prefs.getString('secret') ?? '';
    params['user_id'] = prefs.getString('user_id') ?? '';
  }
  if (!params.containsKey('app_id') ||
      params['app_id'] == null ||
      params['app_id'].toString().isEmpty) {
    params['app_id'] = '1';
  }

  Map<String, String> headers = {
    'User-Agent': 'Redmi_23078RKD5C',
    'Connection': 'Keep-Alive',
    'Content-Type': 'application/x-www-form-urlencoded',
    'timestamp': timestamp,
    'signature': getSignature(timestamp, params, loggedin),
    'client-type': 'android',
    'app-version': appVersionDefault,
    'uuid': imei,
    'channel': channel,
    'app-type': 'ykb',
  };

  Uri uri = Uri.parse(rootUrl + url);
  debugPrint('[API-REQ] >>> $method $url');

  final client = http.Client();
  final canReplay =
      method == 'GET' ||
      url == '/allquestion/question/list' ||
      url == '/allquestion/question/chapter';
  Future<http.Response> waitForResponse(Future<http.Response> pending) {
    final task = SyncCancellation.current;
    return task != null && canReplay
        ? task.read(pending, client.close)
        : pending;
  }

  http.Response response;
  try {
    if (method == "POST") {
      if (!canReplay) SyncCancellation.current?.markWriteSent();
      response = await waitForResponse(
        client.post(uri, headers: headers, body: params).timeout(timeout),
      );
    } else if (method == "GET") {
      uri = uri.replace(
        queryParameters: params.map((k, v) => MapEntry(k, v?.toString() ?? '')),
      );
      response = await waitForResponse(
        client.get(uri, headers: headers).timeout(timeout),
      );
    } else {
      debugPrint('[API-REQ] Unknown method: $method');
      return {"msg": "Unknown Method"};
    }
  } catch (e, stack) {
    debugPrint('[API-ERROR] <<< $method $url exception: $e');
    debugPrint('$stack');
    rethrow;
  } finally {
    client.close();
  }

  if (response.statusCode != 200) {
    debugPrint(
      '[API-RESP] <<< $method $url [${response.statusCode}], raw body: ${response.body.isEmpty ? "<EMPTY>" : response.body}',
    );
  } else {
    debugPrint('[API-RESP] <<< $method $url [${response.statusCode}]');
  }

  // HTTP 状态和业务码分离；传输成功不代表业务已确认落库。
  Map<String, dynamic> failure(String code, String message) => {
    'code': code,
    'http_status': response.statusCode,
    'message': message,
    'raw_response': response.body,
    'data': null,
  };
  if (response.statusCode != 200) {
    return failure(
      'http_error',
      'HTTP ${response.statusCode}: ${response.body}',
    );
  }
  if (response.body.trim().isEmpty) {
    return failure('protocol_error', 'HTTP 200: Empty response body');
  }
  Map<String, dynamic> resp;
  try {
    final value = json.decode(response.body);
    if (value is! Map<String, dynamic> ||
        (value['code'] is! String && value['code'] is! int) ||
        value['code'].toString().isEmpty) {
      return failure('protocol_error', '响应缺少有效业务码');
    }
    resp = value;
  } catch (e) {
    debugPrint('[API-RESP] JSON decode error: $e');
    return failure('protocol_error', '响应不是有效 JSON');
  }

  if (resp['code'] == '309' || resp['code'] == 309) {
    await AuthService.instance.handleExpiredSession(
      requestToken,
      promptRelogin: promptRelogin,
    );
  }

  return resp;
}

/// 登录函数，调用登录接口并将返回数据存储到 shared_preferences 中
Future<Map<String, dynamic>> login(
  String mobile,
  String password, {
  String betaVersion = '0',
  String appId = '1',
}) async {
  // 对密码进行加密
  String encryptedPassword = encryptPassword(password);

  // 调用登录接口
  Map<String, dynamic> loginResp = await basicReq('/User/Main/login', {
    'beta_version': betaVersion,
    'mobile': mobile,
    'password': encryptedPassword,
    'app_id': appId,
  });

  // 只要求鉴权必需的字段；个人资料可能为空或缺失。
  if (loginResp['code'].toString() == '200') {
    final data = loginResp['data'];
    if (data is! Map ||
        [
          'token',
          'secret',
          'user_id',
        ].any((key) => data[key] == null || data[key].toString().isEmpty)) {
      return {'code': 'login_invalid_response', 'message': '登录响应缺少必要的鉴权信息'};
    }
    final prefs = await SharedPreferences.getInstance();
    for (final key in ['token', 'secret', 'user_id']) {
      await prefs.setString(key, data[key].toString());
    }
    if (data['user_uuid'] != null && data['user_uuid'].toString().isNotEmpty) {
      await prefs.setString('user_uuid', data['user_uuid'].toString());
    }
    await prefs.setBool('loggedin', true);
    await DurableSyncQueue.wakeOnLogin(data['user_id'].toString());
  }
  return loginResp;
}
