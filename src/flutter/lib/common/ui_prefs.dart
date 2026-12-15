import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../consts.dart';
import '../models/platform_model.dart';

/// 跟着账号走的界面偏好。
///
/// 这些值本来只存在本机的 `1211Remote_local.toml [ui_flutter]` 里，重装客户端
/// 或换一台电脑就没了（默认回到大卡片、默认排序）。这里把它们再存一份到服务端，
/// 新客户端本地没有值时自动恢复。
///
/// 只同步「纯显示」的项，且只在本机没有值时写入，避免把用户在本机的改动冲掉。
const List<String> kSyncedUiPrefKeys = [
  kOptionPeerCardUiType,
  kOptionPeerSorting,
  kOptionPeerTabOrder,
];

Map<String, String> _authHeaders() => {
      'Authorization': 'Bearer ${bind.mainGetLocalOption(key: 'access_token')}',
    };

String _local(String k) => bind.getLocalFlutterOption(k: k);

/// 拉取服务端保存的界面偏好。未登录/离线/服务端没存过都返回 null。
Future<Map<String, String>?> pullUiPrefs() async {
  try {
    final apiServer = await bind.mainGetApiServer();
    if (apiServer.isEmpty) return null;
    final resp = await http
        .get(Uri.parse('$apiServer/api/prefs'), headers: _authHeaders())
        .timeout(const Duration(seconds: 6));
    if (resp.statusCode != 200) {
      debugPrint('pull ui prefs: ${resp.statusCode} ${resp.body}');
      return null;
    }
    final body = jsonDecode(resp.body);
    final data = body is Map ? body['data'] : null;
    if (data is! Map) return null;
    return data.map((k, v) => MapEntry('$k', '$v'));
  } catch (e) {
    debugPrint('pull ui prefs error: $e');
    return null;
  }
}

/// 把本机的界面偏好推到服务端，[override] 里给的是刚改完还没落盘的值。
/// 失败不抛异常：这只是「记住」，不该挡住用户操作。
Future<bool> pushUiPrefs([Map<String, String>? override]) async {
  try {
    final apiServer = await bind.mainGetApiServer();
    if (apiServer.isEmpty) return false;
    final data = <String, String>{
      for (final k in kSyncedUiPrefKeys)
        if (_local(k).isNotEmpty) k: _local(k),
      ...?override,
    };
    if (data.isEmpty) return true;
    final resp = await http
        .post(
          Uri.parse('$apiServer/api/prefs'),
          headers: {..._authHeaders(), 'Content-Type': 'application/json'},
          body: jsonEncode({'data': data}),
        )
        .timeout(const Duration(seconds: 6));
    if (resp.statusCode != 200) {
      debugPrint('push ui prefs: ${resp.statusCode} ${resp.body}');
      return false;
    }
    return true;
  } catch (e) {
    debugPrint('push ui prefs error: $e');
    return false;
  }
}

/// 启动时调用：本机缺哪一项就用服务端的值补上。
///
/// 返回 true 表示本机有值被改过，调用方需要重新读一遍本地配置刷新界面。
Future<bool> restoreUiPrefsFromServer() async {
  final remote = await pullUiPrefs();
  if (remote == null || remote.isEmpty) return false;
  var changed = false;
  for (final k in kSyncedUiPrefKeys) {
    final v = remote[k];
    // 本机已有值就尊重本机：可能是用户刚在这台机器上改过还没推上去
    if (v == null || v.isEmpty || _local(k).isNotEmpty) continue;
    await bind.setLocalFlutterOption(k: k, v: v);
    changed = true;
  }
  return changed;
}
