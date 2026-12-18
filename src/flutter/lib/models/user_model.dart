import 'dart:async';
import 'dart:convert';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/hbbs/hbbs.dart';
import 'package:flutter_hbb/models/ab_model.dart';
import 'package:get/get.dart';

import '../common.dart';
import '../utils/http_service.dart' as http;
import '../common/remote_status.dart';
import '../common/ota_service.dart';
import 'model.dart';
import 'platform_model.dart';

bool refreshingUser = false;

class UserModel {
  final RxString userName = ''.obs;
  final RxString displayName = ''.obs;
  final RxString avatar = ''.obs;
  final RxBool isAdmin = false.obs;
  final RxString networkError = ''.obs;
  // True when networkError carries a server-reported error rather than a
  // connectivity failure; netWorkErrorWidget hides the network tip then.
  final RxBool networkErrorFromServer = false.obs;
  bool get isLogin => userName.isNotEmpty;
  String get displayNameOrUserName =>
      displayName.value.trim().isEmpty ? userName.value : displayName.value;
  String get accountLabelWithHandle {
    final username = userName.value.trim();
    if (username.isEmpty) {
      return '';
    }
    final preferred = displayName.value.trim();
    if (preferred.isEmpty || preferred == username) {
      return username;
    }
    return '$preferred (@$username)';
  }

  WeakReference<FFI> parent;

  UserModel(this.parent) {
    userName.listen((p0) {
      // When user name becomes empty, show login button
      // When user name becomes non-empty:
      //  For _updateLocalUserInfo, network error will be set later
      //  For login success, should clear network error
      networkError.value = '';
    });
  }

  void refreshCurrentUser() async {
    if (bind.isDisableAccount()) return;
    networkError.value = '';
    networkErrorFromServer.value = false;
    final token = bind.mainGetLocalOption(key: 'access_token');
    if (token == '') {
      await updateOtherModels();
      return;
    }
    _updateLocalUserInfo();
    final url = await bind.mainGetApiServer();
    final body = {
      'id': await bind.mainGetMyId(),
      'uuid': await bind.mainGetUuid()
    };
    if (refreshingUser) return;
    try {
      refreshingUser = true;
      final http.Response response;
      try {
        response = await http.post(Uri.parse('$url/api/currentUser'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token'
            },
            body: json.encode(body));
      } catch (e) {
        networkError.value = e.toString();
        rethrow;
      }
      refreshingUser = false;
      final status = response.statusCode;
      if (status == 401 || status == 400) {
        reset(resetOther: status == 401);
        return;
      }
      final data = json.decode(decode_http_response(response));
      final error = data['error'];
      if (error != null) {
        // The only failure known to come from the server itself, so the
        // check-your-network tip does not apply. Flag before the message is
        // set in the catch below so rebuilds read a consistent pair.
        networkErrorFromServer.value = true;
        throw error;
      }

      final user = UserPayload.fromJson(data);
      _parseAndUpdateUser(user);
    } catch (e) {
      debugPrint('Failed to refreshCurrentUser: $e');
      // Surface failures in the address book / group tabs, which offer a
      // retry. Anything not flagged above -- transport errors, non-JSON or
      // unexpected-schema bodies (e.g. a filter's block page) -- keeps the
      // check-your-network tip.
      if (networkError.value.isEmpty) {
        networkError.value = e.toString();
      }
    } finally {
      refreshingUser = false;
      await updateOtherModels();
    }
  }

  static Map<String, dynamic>? getLocalUserInfo() {
    final userInfo = bind.mainGetLocalOption(key: 'user_info');
    if (userInfo == '') {
      return null;
    }
    try {
      return json.decode(userInfo);
    } catch (e) {
      debugPrint('Failed to get local user info "$userInfo": $e');
    }
    return null;
  }

  _updateLocalUserInfo() {
    final userInfo = getLocalUserInfo();
    if (userInfo != null) {
      userName.value = (userInfo['name'] ?? '').toString();
      displayName.value = (userInfo['display_name'] ?? '').toString();
      avatar.value = (userInfo['avatar'] ?? '').toString();
    }
  }

  Future<void> reset({bool resetOther = false}) async {
    _stopHeartbeat();
    clearRemoteBusyPeers();
    OtaService.instance.onLoggedOut();
    await bind.mainSetLocalOption(key: 'access_token', value: '');
    await bind.mainSetLocalOption(key: 'user_info', value: '');
    // 换账号/换服务器后地址簿版本号要清掉，否则拿旧号一比以为没变化，不重拉
    await bind.mainSetLocalOption(key: 'ab_version', value: '');
    if (resetOther) {
      await gFFI.abModel.reset();
      await gFFI.groupModel.reset();
    }
    userName.value = '';
    displayName.value = '';
    avatar.value = '';
  }

  _parseAndUpdateUser(UserPayload user) {
    userName.value = user.name;
    displayName.value = user.displayName;
    avatar.value = user.avatar;
    isAdmin.value = user.isAdmin;
    bind.mainSetLocalOption(key: 'user_info', value: jsonEncode(user));
    if (isWeb) {
      // ugly here, tmp solution
      bind.mainSetLocalOption(key: 'verifier', value: user.verifier ?? '');
    }
    _startHeartbeat();
  }

  // ---------------------------------------------------------------- 心跳
  //
  // 账号服务靠 last_seen 判断设备在线（60s 无心跳即离线）。官方客户端只会在
  // 登录时上报一次，之后列表里的「在线」状态就不准了；这里登录后每 10s 补一次。
  // 端点是 /api/heartbeat，属于本服务端的扩展，官方 Pro 没有。
  //
  // 响应里带回：
  //   abVersion：地址簿版本号。后台改了设备名/分组/备注/免密密码，服务端就把它 +1；
  //     这里发现比自己记的新，就地重拉一次地址簿，于是「后台改名 → 列表和窗口标题
  //     自动跟着变」，不用手动刷新或重开窗口。
  //   remotePeers：当前正被远程控制的设备 ID 列表，喂给 remote_status 的
  //     remoteBusyPeerIds，地址簿卡片据此显示「正在远程」标记。
  Timer? _heartbeatTimer;
  bool _abRepulling = false;

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer =
        Timer.periodic(const Duration(seconds: 10), (_) => _sendHeartbeat());
    _sendHeartbeat();
    // OTA：有连入的远程会话时自动升级让路；登录后启动周期检查并上报上次升级结果
    OtaService.instance.busyChecker = () => gFFI.serverModel.clients.isNotEmpty;
    OtaService.instance.onLoggedIn();
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  Future<void> _sendHeartbeat() async {
    if (!isLogin) {
      _stopHeartbeat();
      return;
    }
    try {
      final url = await bind.mainGetApiServer();
      if (url.trim().isEmpty) return;
      final id = await bind.mainGetMyId();
      if (id.isEmpty) return;
      final resp = await http
          .post(
            Uri.parse('$url/api/heartbeat'),
            body: jsonEncode({'id': id}),
            headers: {
              ...getHttpHeaders(),
              'Content-Type': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200) return;
      final body = jsonDecode(resp.body);
      if (body is Map) {
        // 「正在远程」设备集合：每轮心跳都以服务端为准整体覆盖
        applyRemoteBusyPeers(body['remotePeers']);
        final version = body['abVersion'];
        if (version is int) {
          await _maybeRepullAb(version);
        }
        // OTA：服务端当前推送的版本号，比本机新就择机自动升级
        final otaVersion = body['otaVersion'];
        if (otaVersion is String && otaVersion.isNotEmpty) {
          OtaService.instance.onServerVersionHint(otaVersion);
        }
      }
    } catch (e) {
      debugPrint('heartbeat failed: $e');
    }
  }

  /// 服务端地址簿版本号变了就重拉一次。记在本地 option 里，重启客户端也认。
  Future<void> _maybeRepullAb(int version) async {
    if (_abRepulling) return;
    final applied =
        int.tryParse(bind.mainGetLocalOption(key: 'ab_version')) ?? -1;
    if (version == applied) return;
    _abRepulling = true;
    try {
      await gFFI.abModel.pullAb(force: ForcePullAb.listAndCurrent, quiet: true);
      // 只有拉成功才记账：拉失败（断网、服务重启）留旧版本号，下一轮心跳会重试。
      // 先拉后记而不是先记后拉，是为了「拉的过程中后台又改一次」也能被发现。
      if (gFFI.abModel.abPullError.value.isEmpty) {
        await bind.mainSetLocalOption(key: 'ab_version', value: '$version');
      }
    } catch (e) {
      debugPrint('repull ab failed: $e');
    } finally {
      _abRepulling = false;
    }
  }

  // update ab and group status
  static Future<void> updateOtherModels() async {
    await Future.wait([
      gFFI.abModel.pullAb(force: ForcePullAb.listAndCurrent, quiet: false),
      gFFI.groupModel.pull()
    ]);
  }

  /// 启动时恢复登录态（记住登录）。
  ///
  /// 登录成功会把 access_token + user_info 写进本机配置，下次启动直接用它们
  /// 恢复账号，不用再输一遍密码；只有点「退出登录」才会清掉（顺带清最近会话）。
  ///
  /// 这里只做一件事：token 和 user_info 必须成对存在，缺一个就整体清掉。
  /// 于是「全新安装/从没登录过的机器」两个键都是空的 → 什么都不做，界面停在
  /// Login，绝不会一打开就是某个账号；而登录过的机器则原样记住。
  /// 跑在 runApp 之前，弹窗管理器还没准备好，所以不弹任何 loading。
  Future<void> restoreLoginOnStartup() async {
    final token = bind.mainGetLocalOption(key: 'access_token');
    final userInfo = getLocalUserInfo();
    if (token.isEmpty && userInfo == null) return; // 全新机器：停在登录界面
    if (token.isEmpty || userInfo == null) {
      // 半截状态（只剩一半）：清干净，避免界面显示一个登不进去的幽灵账号
      await reset();
      return;
    }
    // 有 token 但服务端已经作废（换服务器、后台踢下线等）时，
    // refreshCurrentUser 收到 401 会自动 reset，不需要在这里额外处理。
    _updateLocalUserInfo();
  }

  Future<void> logOut({String? apiServer}) async {
    final tag = gFFI.dialogManager.showLoading(translate('Waiting'));
    try {
      final url = apiServer ?? await bind.mainGetApiServer();
      final authHeaders = getHttpHeaders();
      authHeaders['Content-Type'] = "application/json";
      await http
          .post(Uri.parse('$url/api/logout'),
              body: jsonEncode({
                'id': await bind.mainGetMyId(),
                'uuid': await bind.mainGetUuid(),
              }),
              headers: authHeaders)
          .timeout(Duration(seconds: 2));
    } catch (e) {
      debugPrint("request /api/logout failed: err=$e");
    } finally {
      await reset(resetOther: true);
      await clearRecentPeers();
      gFFI.dialogManager.dismissByTag(tag);
    }
  }

  /// 退出登录后本机不保留任何设备记录：
  /// 「最近会话」里的连接记录带有别名、密码等本地信息，退出后应当一并清空；
  /// 收藏的设备同样来自本地 peer 配置，去掉后收藏列表也不会残留空条目。
  Future<void> clearRecentPeers() async {
    try {
      final ids = <String>{
        ...gFFI.recentPeersModel.peers.map((p) => p.id),
        ...gFFI.recentPeersModel.restPeerIds,
        ...gFFI.favoritePeersModel.peers.map((p) => p.id),
      };
      for (final id in ids) {
        if (id.isEmpty) continue;
        await bind.mainRemovePeer(id: id);
      }
      await bind.mainStoreFav(favs: []);
      await bind.mainLoadRecentPeers();
      await bind.mainLoadFavPeers();
    } catch (e) {
      debugPrint("clear recent peers failed: err=$e");
    }
  }

  /// throw [RequestException]
  Future<LoginResponse> login(LoginRequest loginRequest) async {
    final url = await bind.mainGetApiServer();
    final resp = await http.post(Uri.parse('$url/api/login'),
        body: jsonEncode(loginRequest.toJson()));

    final Map<String, dynamic> body;
    try {
      body = jsonDecode(decode_http_response(resp));
    } catch (e) {
      debugPrint("login: jsonDecode resp body failed: ${e.toString()}");
      if (resp.statusCode != 200) {
        BotToast.showText(
            contentColor: Colors.red, text: 'HTTP ${resp.statusCode}');
      }
      rethrow;
    }
    if (resp.statusCode != 200) {
      throw RequestException(resp.statusCode, body['error'] ?? '');
    }
    if (body['error'] != null) {
      throw RequestException(0, body['error']);
    }

    return getLoginResponseFromAuthBody(body);
  }

  LoginResponse getLoginResponseFromAuthBody(Map<String, dynamic> body) {
    final LoginResponse loginResponse;
    try {
      loginResponse = LoginResponse.fromJson(body);
    } catch (e) {
      debugPrint("login: jsonDecode LoginResponse failed: ${e.toString()}");
      rethrow;
    }

    final isLogInDone = loginResponse.type == HttpType.kAuthResTypeToken &&
        loginResponse.access_token != null;
    if (isLogInDone && loginResponse.user != null) {
      _parseAndUpdateUser(loginResponse.user!);
    }

    return loginResponse;
  }

  /// Throws on network failures, non-success responses, and invalid response
  /// data. Returns an empty list when no API server is configured or a
  /// successful response contains no third-party login options.
  static Future<List<dynamic>> queryOidcLoginOptions() async {
    final url = await bind.mainGetApiServer();
    if (url.trim().isEmpty) return [];
    final resp = await http.get(Uri.parse('$url/api/login-options'));
    const successStatusCodeStart = 200;
    const successStatusCodeEnd = 300;
    if (resp.statusCode < successStatusCodeStart ||
        resp.statusCode >= successStatusCodeEnd) {
      throw RequestException(
          resp.statusCode, resp.reasonPhrase ?? 'Request failed');
    }
    final List<String> ops = [];
    for (final item in jsonDecode(resp.body)) {
      ops.add(item as String);
    }
    for (final item in ops) {
      if (item.startsWith('common-oidc/')) {
        return jsonDecode(item.substring('common-oidc/'.length));
      }
    }
    return ops
        .where((item) => item.startsWith('oidc/'))
        .map((item) => {'name': item.substring('oidc/'.length)})
        .toList();
  }
}
