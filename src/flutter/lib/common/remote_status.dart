import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;

import '../models/platform_model.dart';

/// 「正在远程」状态。
///
/// 控制端的远程桌面窗口建立后，每 10s 向账号服务上报一次
/// `POST /api/remote/heartbeat {peerId, controllerId}`，窗口关闭时上报
/// `/api/remote/end`；服务端按 TTL 兜底（崩溃/断网后自动过期）。
///
/// 所有客户端在每轮心跳（`POST /api/heartbeat`）的响应里拿到当前正被远程控制
/// 的设备 peerId 列表（`remotePeers`），写进 [remoteBusyPeerIds]；
/// 卡片在 Obx 里读 [isPeerRemoteBusy]，状态一变就自动刷新「正在远程」标记。
final RxList<String> remoteBusyPeerIds = <String>[].obs;

bool isPeerRemoteBusy(String id) => remoteBusyPeerIds.contains(id);

/// 用服务端下发的列表刷新本地集合；内容没变就不触发重建。
void applyRemoteBusyPeers(dynamic raw) {
  if (raw is! List) return;
  final next = raw
      .map((e) => '$e')
      .where((e) => e.isNotEmpty)
      .toSet()
      .toList()
    ..sort();
  final cur = remoteBusyPeerIds.toList()..sort();
  if (listEquals(next, cur)) return;
  remoteBusyPeerIds.assignAll(next);
}

/// 退出登录/换账号时清空（这些状态属于上一个账号的视野）。
void clearRemoteBusyPeers() {
  if (remoteBusyPeerIds.isNotEmpty) remoteBusyPeerIds.clear();
}

/// 控制端远程窗口的生命周期上报器。
///
/// 生命周期挂在远程窗口的 RemotePage 上：首帧画面到达（真正连上）开始上报，
/// 页面销毁（断开/关窗）时取消定时器并上报结束。
/// 未登录（本机没有 access_token）或没配 api-server 时静默跳过。
class RemoteSessionReporter {
  RemoteSessionReporter(this.peerId);

  /// 被控端（远程桌面）的设备 ID。
  final String peerId;

  static const Duration interval = Duration(seconds: 10);

  Timer? _timer;
  bool _stopped = false;
  String _controllerId = '';

  Future<void> _post(String action) async {
    try {
      final apiServer = await bind.mainGetApiServer();
      final token = bind.mainGetLocalOption(key: 'access_token');
      if (apiServer.isEmpty || token.isEmpty) return;
      if (_controllerId.isEmpty) {
        _controllerId = await bind.mainGetMyId();
      }
      await http
          .post(
            Uri.parse('$apiServer/api/remote/$action'),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'peerId': peerId, 'controllerId': _controllerId}),
          )
          .timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('remote session report ($action) failed: $e');
    }
  }

  Future<void> start() async {
    if (_stopped || _timer != null) return;
    _timer = Timer.periodic(interval, (_) => _post('heartbeat'));
    await _post('heartbeat');
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    await _post('end');
  }
}
