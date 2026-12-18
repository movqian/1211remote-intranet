// OTA 在线升级（服务端推送 → 客户端自动下载/校验/替换/重启）
//
// 流程：
//   1. 心跳响应里带 otaVersion（服务端当前推送的版本），比本机新就调
//      /api/ota/latest 拿下载地址 + sha256 + 说明；
//   2. 流式下载升级包（zip，内容 = 客户端 app 目录）到临时目录，边下边算 sha256；
//   3. 校验通过后解压到 payload/，生成 apply.ps1：停服务 → 结束进程 → robocopy
//      覆盖安装目录 → 起服务 → 拉起程序；脚本由 PowerShell 以管理员权限执行
//      （当前进程已是管理员就直接隐藏执行，否则弹一次 UAC 确认）；
//   4. 结果写入 result.json，升级后的新进程启动时读它并向 /api/ota/report 上报。
//
// 注意：升级会重启客户端进程（含主窗口/托盘与服务），正在进行的远程会话会断开，
// 所以收到连入会话时默认推迟到会话结束（force 版本除外）。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:bot_toast/bot_toast.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;

import '../models/platform_model.dart';

enum OtaPhase { idle, checking, downloading, applying, failed }

/// 版本号比较（按数字逐段比，1.5.10 > 1.5.9）。a>b 返回 1，a<b 返回 -1，相等 0。
int otaVerCmp(String a, String b) {
  final x = a.replaceFirst(RegExp(r'^[vV]'), '').split('.');
  final y = b.replaceFirst(RegExp(r'^[vV]'), '').split('.');
  final n = x.length > y.length ? x.length : y.length;
  for (var i = 0; i < n; i++) {
    final xi = i < x.length ? (int.tryParse(x[i].trim()) ?? 0) : 0;
    final yi = i < y.length ? (int.tryParse(y[i].trim()) ?? 0) : 0;
    if (xi != yi) return xi > yi ? 1 : -1;
  }
  return 0;
}

class _DigestSink implements Sink<Digest> {
  Digest? _value;
  Digest get value => _value!;
  @override
  void add(Digest data) => _value = data;
  @override
  void close() {}
}

class OtaService {
  OtaService._();
  static final OtaService instance = OtaService._();

  static String get _sep => Platform.pathSeparator;

  /// 由 user_model 注入：有连入的远程会话时返回 true，自动升级会让路
  bool Function()? busyChecker;

  final Rx<OtaPhase> phase = OtaPhase.idle.obs;
  final RxString statusText = ''.obs;
  final RxString latestVersion = ''.obs;
  final RxString latestNotes = ''.obs;
  final RxDouble progress = 0.0.obs;
  final RxBool autoUpgrade = true.obs;

  Timer? _periodic;
  Timer? _retryTimer;
  bool _checking = false;
  String _triedVersion = '';
  DateTime? _triedAt;
  int _applyEpoch = 0;

  // 自动升级防循环（持久化到本地选项，重启后仍生效）：
  // 记录「目标版本 + 升级前的当前版本 + 截止时间」。当一次自动升级执行过安装脚本，
  // 重启后版本却没有变化（升级包内容与发布版本不一致、或替换失败），继续自动重试
  // 只会反复停服务、关掉主窗口。相同 target/base 在截止时间前不再自动升级，
  // 手动检查更新不受限制。
  String _blockTarget = '';
  String _blockBase = '';
  int _blockUntil = 0;

  void _loadBlock() {
    try {
      _blockTarget = bind.mainGetLocalOption(key: 'ota_block_target');
      _blockBase = bind.mainGetLocalOption(key: 'ota_block_base');
      _blockUntil =
          int.tryParse(bind.mainGetLocalOption(key: 'ota_block_until')) ?? 0;
    } catch (_) {}
  }

  Future<void> _setBlock(String target, String base, Duration ttl) async {
    _blockTarget = target;
    _blockBase = base;
    _blockUntil = DateTime.now().millisecondsSinceEpoch + ttl.inMilliseconds;
    try {
      await bind.mainSetLocalOption(key: 'ota_block_target', value: target);
      await bind.mainSetLocalOption(key: 'ota_block_base', value: base);
      await bind.mainSetLocalOption(
          key: 'ota_block_until', value: '$_blockUntil');
    } catch (_) {}
  }

  Future<void> _clearBlock() async {
    if (_blockTarget.isEmpty && _blockBase.isEmpty && _blockUntil == 0) return;
    _blockTarget = '';
    _blockBase = '';
    _blockUntil = 0;
    try {
      await bind.mainSetLocalOption(key: 'ota_block_target', value: '');
      await bind.mainSetLocalOption(key: 'ota_block_base', value: '');
      await bind.mainSetLocalOption(key: 'ota_block_until', value: '0');
    } catch (_) {}
  }

  bool _autoBlocked(String target, String cur) {
    return _blockTarget.isNotEmpty &&
        _blockTarget == target &&
        _blockBase == cur &&
        DateTime.now().millisecondsSinceEpoch < _blockUntil;
  }

  Directory get _workDir =>
      Directory('${Directory.systemTemp.path}${_sep}1211remote_ota');

  // ---------------------------------------------------------------- 生命周期

  /// 登录成功后调用：启动周期检查 + 上报上次升级结果 + 延迟首次检查
  Future<void> onLoggedIn() async {
    autoUpgrade.value = bind.mainGetLocalOption(key: 'ota_auto') != '0';
    _loadBlock();
    _periodic?.cancel();
    _periodic = Timer.periodic(const Duration(minutes: 30), (_) => checkNow());
    await reportPendingResult();
    Timer(const Duration(seconds: 15), () => checkNow());
  }

  /// 退出登录/切账号时调用
  void onLoggedOut() {
    _periodic?.cancel();
    _periodic = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _applyEpoch++;
    latestVersion.value = '';
    latestNotes.value = '';
    statusText.value = '';
    progress.value = 0;
    phase.value = OtaPhase.idle;
    _triedVersion = '';
    _triedAt = null;
  }

  // ---------------------------------------------------------------- 入口

  /// 心跳里拿到服务端推送的版本号时调用（每 10s 一次，内部有节流）
  Future<void> onServerVersionHint(String serverVersion) async {
    if (serverVersion.isEmpty) return;
    if (phase.value == OtaPhase.downloading || phase.value == OtaPhase.applying) {
      return;
    }
    if (!autoUpgrade.value) return;
    if (serverVersion == _triedVersion &&
        _triedAt != null &&
        DateTime.now().difference(_triedAt!) < const Duration(minutes: 30)) {
      return;
    }
    String cur = '';
    try {
      cur = await bind.mainGetVersion();
    } catch (_) {
      return;
    }
    if (otaVerCmp(serverVersion, cur) <= 0) return;
    if (_autoBlocked(serverVersion, cur)) {
      // 该版本刚升级过但版本没变：先按节流记下，等待手动检查或截止时间到期
      _triedVersion = serverVersion;
      _triedAt = DateTime.now();
      return;
    }
    _triedVersion = serverVersion;
    _triedAt = DateTime.now();
    // 各客户端错开几秒再开始下载，避免整批机器同时拉升级包
    var jitter = 5;
    try {
      final id = await bind.mainGetMyId();
      jitter = 5 + (id.hashCode.abs() % 25);
    } catch (_) {}
    _retryTimer?.cancel();
    _retryTimer = Timer(Duration(seconds: jitter), () => checkNow(auto: true));
  }

  /// 检查更新。manual=true：设置页手动点「检查更新」，有更新直接开始升级并不做节流
  Future<void> checkNow({bool manual = false, bool auto = false}) async {
    if (_checking) return;
    if (phase.value == OtaPhase.downloading || phase.value == OtaPhase.applying) {
      return;
    }
    final token = bind.mainGetLocalOption(key: 'access_token');
    if (token.isEmpty) {
      if (manual) _toast('请先登录账号后再检查更新');
      return;
    }
    final url = (await bind.mainGetApiServer()).trim();
    if (url.isEmpty) {
      if (manual) _toast('尚未配置服务器地址');
      return;
    }
    _checking = true;
    if (manual) {
      phase.value = OtaPhase.checking;
      statusText.value = '正在检查更新…';
    }
    try {
      final cur = await bind.mainGetVersion();
      final uri = Uri.parse('$url/api/ota/latest').replace(queryParameters: {
        'version': cur,
        'platform': 'windows',
        'arch': 'x64',
      });
      final resp = await http.get(uri, headers: {
        'Authorization': 'Bearer $token',
      }).timeout(const Duration(seconds: 10));
      if (resp.statusCode == 404) {
        // 旧版服务端没有 OTA 端点
        if (manual) {
          phase.value = OtaPhase.idle;
          statusText.value = '当前服务端不支持在线升级';
          _toast('当前服务端不支持在线升级');
        }
        return;
      }
      if (resp.statusCode != 200) {
        throw '服务器返回 HTTP ${resp.statusCode}';
      }
      final body = jsonDecode(resp.body);
      if (body is! Map) throw '服务端响应格式不对';
      final has = body['hasUpdate'] == true && body['latest'] is Map;
      if (!has) {
        latestVersion.value = '';
        latestNotes.value = '';
        phase.value = OtaPhase.idle;
        statusText.value = '已是最新版本（$cur）';
        if (manual) _toast('已是最新版本');
        return;
      }
      final latest = Map<String, dynamic>.from(body['latest'] as Map);
      final ver = '${latest['version'] ?? ''}';
      latestVersion.value = ver;
      latestNotes.value = '${latest['notes'] ?? ''}';
      phase.value = OtaPhase.idle;
      if (!manual && _autoBlocked(ver, cur)) {
        // 上次自动升级后版本没有变化：不再自动下载/重启，避免反复关掉主窗口
        statusText.value = '发现版本 $ver，自动升级已暂停（上次升级后版本未变化）';
        return;
      }
      statusText.value = '发现新版本 $ver';
      if (manual) {
        await _downloadAndApply(latest, currentVersion: cur, manual: true);
      } else if (auto && autoUpgrade.value) {
        await _downloadAndApply(latest, currentVersion: cur, manual: false);
      }
    } catch (e) {
      debugPrint('ota check failed: $e');
      if (manual) {
        phase.value = OtaPhase.failed;
        statusText.value = '检查更新失败：$e';
        _toast('检查更新失败');
      }
    } finally {
      _checking = false;
    }
  }

  void setAutoUpgrade(bool enabled) {
    autoUpgrade.value = enabled;
    bind.mainSetLocalOption(key: 'ota_auto', value: enabled ? '1' : '0');
    if (enabled && phase.value != OtaPhase.downloading && phase.value != OtaPhase.applying) {
      Timer(const Duration(seconds: 2), () => checkNow(auto: true));
    }
  }

  // ---------------------------------------------------------------- 下载/解压/安装

  Future<void> _downloadAndApply(
    Map<String, dynamic> latest, {
    required String currentVersion,
    required bool manual,
  }) async {
    final ver = '${latest['version'] ?? ''}';
    final sha = '${latest['sha256'] ?? ''}'.toLowerCase();
    final rel = '${latest['download'] ?? ''}';
    final notes = '${latest['notes'] ?? ''}';
    final force = latest['force'] == true;
    if (ver.isEmpty || rel.isEmpty) return;
    final token = bind.mainGetLocalOption(key: 'access_token');
    if (token.isEmpty) return;
    final url = (await bind.mainGetApiServer()).trim();
    if (url.isEmpty) return;

    // 有连入的远程会话时先不升级，过 5 分钟再看（强制版本除外）
    if (!force && (busyChecker?.call() ?? false)) {
      statusText.value = '发现新版本 $ver，当前有远程会话，会话结束后自动升级';
      _retryTimer?.cancel();
      _retryTimer = Timer(const Duration(minutes: 5), () => checkNow(auto: true));
      if (manual) _toast('当前有远程会话进行中，稍后会自动升级');
      return;
    }

    final exePath = Platform.resolvedExecutable;
    final installDir = File(exePath).parent.path;
    final exeName = File(exePath).uri.pathSegments.isNotEmpty
        ? File(exePath).uri.pathSegments.last
        : '1211Remote.exe';
    if (!File('$installDir${_sep}1211Remote.exe').existsSync()) {
      phase.value = OtaPhase.failed;
      statusText.value = '升级失败：找不到安装目录（$installDir）';
      if (manual) _toast(statusText.value);
      return;
    }

    // 记下本次自动升级尝试：脚本执行后若 30 分钟内没有再进入（例如被杀/失败），
    // 同一 target+base 不再自动重试；真正执行完但版本未变时会在重启后延长到 7 天。
    await _setBlock(ver, currentVersion, const Duration(minutes: 30));

    final epoch = ++_applyEpoch;
    phase.value = OtaPhase.downloading;
    progress.value = 0;
    statusText.value = '正在下载 $ver…';
    await _report(
        status: 'downloading',
        version: currentVersion,
        target: ver,
        message: '开始下载');

    final work = _workDir;
    try {
      if (await work.exists()) await work.delete(recursive: true);
      await work.create(recursive: true);
      final pkgFile = File('${work.path}${_sep}pkg.zip');
      final dlUrl = rel.startsWith('http') ? rel : '$url$rel';

      // 1) 流式下载 + 进度 + sha256
      final client = http.Client();
      try {
        final req = http.Request('GET', Uri.parse(dlUrl));
        req.headers['Authorization'] = 'Bearer $token';
        final resp =
            await client.send(req).timeout(const Duration(seconds: 30));
        if (resp.statusCode != 200) {
          throw '下载失败 HTTP ${resp.statusCode}';
        }
        final total = resp.contentLength ??
            (latest['size'] is int ? latest['size'] as int : 0);
        final sink = pkgFile.openWrite();
        final digestSink = _DigestSink();
        final hashSink = sha256.startChunkedConversion(digestSink);
        var received = 0;
        try {
          await for (final chunk
              in resp.stream.timeout(const Duration(seconds: 90))) {
            sink.add(chunk);
            hashSink.add(chunk);
            received += chunk.length;
            progress.value =
                total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : 0.0;
            statusText.value = total > 0
                ? '正在下载 $ver ${(progress.value * 100).toStringAsFixed(0)}%'
                : '正在下载 $ver…';
          }
        } finally {
          await sink.flush();
          await sink.close();
        }
        hashSink.close();
        final got = digestSink.value.toString().toLowerCase();
        if (sha.isNotEmpty && got != sha) {
          throw '升级包校验失败（sha256 不一致）';
        }
      } finally {
        client.close();
      }
      if (epoch != _applyEpoch) return;

      // 2) 解压到 payload/
      statusText.value = '正在解压升级包…';
      final bytes = await pkgFile.readAsBytes();
      final Archive archive;
      try {
        archive = ZipDecoder().decodeBytes(bytes);
      } catch (_) {
        throw '升级包损坏，无法解压';
      }
      final payload = Directory('${work.path}${_sep}payload');
      await payload.create(recursive: true);
      var count = 0;
      for (final f in archive.files) {
        if (!f.isFile) continue;
        final rawName = f.name.replaceAll('\\', '/');
        // 防目录穿越：拒绝 ..、绝对路径、盘符
        if (rawName.isEmpty ||
            rawName.contains('..') ||
            rawName.startsWith('/') ||
            rawName.contains(':')) {
          continue;
        }
        final out = File('${payload.path}$_sep${rawName.replaceAll('/', _sep)}');
        await out.parent.create(recursive: true);
        final dynamic content = f.content;
        final data = content is Uint8List
            ? content
            : Uint8List.fromList(content as List<int>);
        await out.writeAsBytes(data, flush: false);
        count++;
      }
      if (count == 0 ||
          !File('${payload.path}${_sep}1211Remote.exe').existsSync()) {
        throw '升级包内容不完整（缺少 1211Remote.exe）';
      }
      // 安装脚本只需要 payload，包本身可以删掉省空间
      try {
        await pkgFile.delete();
      } catch (_) {}

      // 3) 写脚本 + 元信息
      final scriptFile = File('${work.path}${_sep}apply.ps1');
      await scriptFile.writeAsBytes([
        0xEF, 0xBB, 0xBF, // UTF-8 BOM：PowerShell 5.1 靠它识别中文
        ...utf8.encode(_applyScript),
      ], flush: true);
      final metaFile = File('${work.path}${_sep}meta.json');
      await metaFile.writeAsString(jsonEncode({
        'version': ver,
        'notes': notes,
        'fromVersion': currentVersion,
        'installDir': installDir,
        'startedAt': DateTime.now().toIso8601String(),
      }));

      // 4) 判断当前是否管理员：是则直接隐藏执行；否则脚本自己弹 UAC 提权
      final elevated = await _isElevated();
      statusText.value =
          elevated ? '正在升级到 $ver，程序即将重启…' : '等待管理员确认（弹出提示请点“是”）…';
      phase.value = OtaPhase.applying;
      await _report(
          status: 'applying',
          version: currentVersion,
          target: ver,
          message: elevated ? '开始替换文件' : '等待管理员授权');

      final args = <String>[
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-File',
        scriptFile.path,
        '-InstallDir',
        installDir,
        '-PayloadDir',
        payload.path,
        '-ExeName',
        exeName,
        '-ServiceName',
        '1211Remote',
        '-Version',
        ver,
        '-StagingDir',
        work.path,
      ];
      // 注意：不能用 ProcessStartMode.detached 直接启动它 —— Windows 上该模式
      // （DETACHED_PROCESS）拉起的控制台进程会立即退出、脚本根本不执行，
      // 表现为永远停在「升级中」。用 cmd.exe /c 包一层即可可靠执行（实测 1.5.6 的 bug）。
      await Process.start('cmd.exe', ['/c', 'powershell.exe', ...args],
          mode: ProcessStartMode.detached,
          workingDirectory: work.path);
      // 成功的话本进程很快会被脚本结束，新版本起来后上报结果；
      // 这里只负责发现「进程没被杀掉但脚本已失败」的情况（例如 UAC 被拒绝）。
      _pollApplyResult(epoch, work, ver, currentVersion);
    } catch (e) {
      if (epoch != _applyEpoch) return;
      debugPrint('ota apply failed: $e');
      final msg = '$e';
      phase.value = OtaPhase.failed;
      statusText.value = '升级失败：$msg';
      if (manual) _toast('升级失败：$msg');
      await _report(
          status: 'failed', version: currentVersion, target: ver, message: msg);
    }
  }

  void _pollApplyResult(
      int epoch, Directory work, String ver, String curVer) {
    () async {
      final resFile = File('${work.path}${_sep}result.json');
      for (var i = 0; i < 60; i++) {
        await Future.delayed(const Duration(seconds: 2));
        if (epoch != _applyEpoch) return;
        if (phase.value != OtaPhase.applying) return;
        if (!await resFile.exists()) continue;
        try {
          final m = jsonDecode(await resFile.readAsString());
          if (m is Map && m['ok'] == false) {
            final msg = '${m['message'] ?? '安装脚本执行失败'}';
            phase.value = OtaPhase.failed;
            statusText.value = '升级失败：$msg';
            _toast('升级失败：$msg');
            await _report(
                status: 'failed',
                version: curVer,
                target: ver,
                message: msg);
            return;
          }
        } catch (_) {}
        // ok=true 时脚本马上会重启程序，本循环无需继续
        if (await resFile.exists()) return;
      }
      // 120 秒内脚本既没写 result.json、也没结束本进程：判定脚本没有启动成功，
      // 标记失败并上报，避免界面和服务端永久停在「升级中」。
      if (epoch != _applyEpoch) return;
      if (phase.value != OtaPhase.applying) return;
      if (await resFile.exists()) return;
      const timeoutMsg = '安装脚本未能启动（可能缺少管理员权限或被安全软件拦截），请重试或手动更新';
      phase.value = OtaPhase.failed;
      statusText.value = '升级失败：$timeoutMsg';
      _toast('升级失败：$timeoutMsg');
      await _report(
          status: 'failed',
          version: curVer,
          target: ver,
          message: timeoutMsg);
    }();
  }

  /// 新版本进程启动时调用：读取上次安装脚本写下的 result.json，上报成功/失败并清理
  Future<void> reportPendingResult() async {
    try {
      final work = _workDir;
      final resFile = File('${work.path}${_sep}result.json');
      final metaFile = File('${work.path}${_sep}meta.json');
      if (!await resFile.exists()) return;
      Map meta = {};
      Map res = {};
      try {
        final m = jsonDecode(await metaFile.readAsString());
        if (m is Map) meta = m;
      } catch (_) {}
      try {
        final m = jsonDecode(await resFile.readAsString());
        if (m is Map) res = m;
      } catch (_) {}
      final ok = res['ok'] == true;
      final target = '${meta['version'] ?? res['version'] ?? ''}';
      String cur = '';
      try {
        cur = await bind.mainGetVersion();
      } catch (_) {}
      final versionApplied = target.isNotEmpty && otaVerCmp(cur, target) >= 0;
      if (ok && target.isNotEmpty && !versionApplied) {
        // 脚本报成功但重启后版本仍低于发布版本：升级包内容与发布版本不一致
        // （或覆盖没生效）。继续自动重试只会反复停服务、关主窗口，这里按失败
        // 上报并暂停该目标的自动升级 7 天，直到用户手动检查或版本变化。
        await _setBlock(target, cur, const Duration(days: 7));
        await _report(
          status: 'failed',
          version: cur,
          target: target,
          message: '升级后版本仍为 $cur（发布版本 $target），可能升级包版本与发布版本不一致',
        );
      } else {
        if (ok && versionApplied) {
          await _clearBlock();
        } else if (!ok && target.isNotEmpty) {
          await _setBlock(target, cur, const Duration(minutes: 30));
        }
        await _report(
          status: ok ? 'success' : 'failed',
          version: cur,
          target: target,
          message: ok ? '升级完成，当前版本 $cur' : '${res['message'] ?? '安装脚本执行失败'}',
        );
      }
      try {
        await resFile.delete();
      } catch (_) {}
      try {
        await metaFile.delete();
      } catch (_) {}
      // payload 目录留着也没用，顺手删掉（不影响正在运行的程序）
      try {
        final payload = Directory('${work.path}${_sep}payload');
        if (await payload.exists()) await payload.delete(recursive: true);
      } catch (_) {}
    } catch (e) {
      debugPrint('ota report pending result failed: $e');
    }
  }

  // ---------------------------------------------------------------- 工具

  Future<bool> _isElevated() async {
    try {
      final r = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          "([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)",
        ],
      ).timeout(const Duration(seconds: 15));
      return '${r.stdout}'.toLowerCase().contains('true');
    } catch (_) {
      return false;
    }
  }

  Future<void> _report({
    required String status,
    String version = '',
    String target = '',
    String message = '',
  }) async {
    try {
      final token = bind.mainGetLocalOption(key: 'access_token');
      if (token.isEmpty) return;
      final url = (await bind.mainGetApiServer()).trim();
      if (url.isEmpty) return;
      final id = await bind.mainGetMyId();
      if (id.isEmpty) return;
      await http
          .post(
            Uri.parse('$url/api/ota/report'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'peerId': id,
              'version': version,
              'targetVersion': target,
              'status': status,
              'message': message,
            }),
          )
          .timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('ota report failed: $e');
    }
  }

  void _toast(String msg) {
    try {
      BotToast.showText(text: msg);
    } catch (_) {}
  }
}

/// 安装脚本：停服务 → 结束进程 → robocopy 覆盖安装目录 → 起服务 → 拉起程序。
/// 文件以 UTF-8 BOM 落盘（PowerShell 5.1 依赖 BOM 正确解析中文）。
const String _applyScript = r'''
param(
  [string]$InstallDir = '',
  [string]$PayloadDir = '',
  [string]$ExeName = '1211Remote.exe',
  [string]$ServiceName = '1211Remote',
  [string]$Version = '',
  [string]$StagingDir = ''
)
$ErrorActionPreference = 'Stop'
$log = Join-Path $StagingDir 'apply.log'
function Log([string]$m) {
  try { Add-Content -Path $log -Value ("[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8 } catch {}
}
function Write-Result([bool]$ok, [string]$msg) {
  try {
    $obj = @{ ok = $ok; message = $msg; version = $Version; time = (Get-Date).ToString('s') }
    ($obj | ConvertTo-Json -Compress) | Set-Content -Path (Join-Path $StagingDir 'result.json') -Encoding UTF8
  } catch {}
}
$procName = [IO.Path]::GetFileNameWithoutExtension($ExeName)
try {
  Log "start version=$Version install=$InstallDir payload=$PayloadDir"
  $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  if (-not $isAdmin) {
    Log 'not elevated, relaunch with UAC'
    $argLine = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -InstallDir "{1}" -PayloadDir "{2}" -ExeName "{3}" -ServiceName "{4}" -Version "{5}" -StagingDir "{6}"' -f $PSCommandPath, $InstallDir, $PayloadDir, $ExeName, $ServiceName, $Version, $StagingDir
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argLine -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop
    if ($null -eq $p) { throw '管理员授权被取消' }
    exit 0
  }
  # 1) 停服务
  $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
  if ($svc) {
    Log "stopping service $ServiceName"
    try {
      Stop-Service -Name $ServiceName -Force -ErrorAction Stop
      $svc.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Stopped, [TimeSpan]::FromSeconds(20))
    } catch { Log "stop service warn: $($_.Exception.Message)" }
  }
  # 2) 结束本程序的所有进程（主窗口/托盘/被控端）
  Log 'killing processes'
  Get-Process -Name $procName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 2
  # 3) 覆盖安装目录（/E 不删除安装目录里多出来的文件，如卸载脚本）
  $rc = 1
  for ($i = 1; $i -le 4; $i++) {
    Log "robocopy attempt $i"
    & robocopy $PayloadDir $InstallDir /E /COPY:DAT /DCOPY:DAT /R:3 /W:2 /NFL /NDL /NJH /NJS /NP | Out-Null
    $rc = $LASTEXITCODE
    Log "robocopy exit=$rc"
    if ($rc -lt 8) { break }
    Start-Sleep -Seconds 2
    Get-Process -Name $procName -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  }
  if ($rc -ge 8) { throw "替换文件失败（robocopy exit=$rc）" }
  # 4) 起服务
  $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
  if ($svc) {
    Log 'starting service'
    try { Start-Service -Name $ServiceName -ErrorAction Stop } catch { Log "start service warn: $($_.Exception.Message)" }
  } else {
    Log 'service missing, register'
    try { Start-Process -FilePath (Join-Path $InstallDir $ExeName) -ArgumentList '--install-service' -WindowStyle Hidden } catch { Log "install-service warn: $($_.Exception.Message)" }
  }
  Write-Result $true 'ok'
  Log 'applied ok'
  Start-Sleep -Milliseconds 800
  # 5) 拉起托盘（与脚本同一登录会话，界面直接出现在当前桌面）
  Start-Process -FilePath (Join-Path $InstallDir $ExeName) -ArgumentList '--tray' -WorkingDirectory $InstallDir
  Log 'relaunched'
} catch {
  $emsg = $_.Exception.Message
  Log "FAILED: $emsg"
  Write-Result $false $emsg
  # 失败也要把程序拉起来，别让机器失联
  try {
    $svc = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -ne 'Running') { Start-Service -Name $ServiceName -ErrorAction SilentlyContinue }
  } catch {}
  try {
    $exe = Join-Path $InstallDir $ExeName
    if (Test-Path $exe) { Start-Process -FilePath $exe -ArgumentList '--tray' -WorkingDirectory $InstallDir }
  } catch {}
  exit 1
}
''';
