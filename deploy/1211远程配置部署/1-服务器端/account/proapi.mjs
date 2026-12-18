// RustDesk 客户端「Pro API」兼容层
//
// 目的：官方开源客户端自带登录框、地址簿、设备列表 UI，它们走的是 RustDesk
// Server Pro 的 HTTP 契约（flutter/lib/models/user_model.dart、ab_model.dart、
// group_model.dart）。把这几个端点按同一形状实现，客户端一行代码都不用改，
// 配置里 api-server 指向本服务就有「登录 → 设备列表 → 点击连接」。
//
// 已核对的契约（源码位置）：
//   POST /api/login                 user_model.dart:193   {username,password,id,uuid,deviceInfo,type}
//   POST /api/logout                user_model.dart:170   {id,uuid}
//   POST /api/currentUser           user_model.dart:73    {id,uuid} → UserPayload
//   GET  /api/login-options         user_model.dart:243   → JSON 数组
//   POST /api/ab/personal           ab_model.dart:262     404 表示退回 legacy 模式
//   GET  /api/ab                    ab_model.dart:1008    {data:"<json 字符串>", licensed_devices}
//   POST /api/ab                    ab_model.dart:1055    {data:"<json 字符串>"}
//   GET  /api/users                 group_model.dart:161  {total,data:[UserPayload]}
//   GET  /api/device-group/accessible group_model.dart:105 {total,data:[{name}]}
//   GET  /api/peers                 group_model.dart:226  {total,data:[PeerPayload]}
//   GET  /api/audit                 dialog.dart:1670      {total,data:[]}
//   POST /api/heartbeat             客户端在线/版本号/正在远程集合（本服务端扩展）
//   POST /api/remote/heartbeat      控制端远程桌面窗口存活上报（本服务端扩展）
//   POST /api/remote/end            控制端远程桌面窗口关闭上报（本服务端扩展）
//
// 地址簿选 legacy 模式：只需一个 GET 和一个 POST，读写都在 /api/ab 上，
// 比非 legacy 的 /api/ab/peers + tags + peer/add + peer/update 一套少一半工作。
//
// 已知限制（V0.1）：
//   - legacy 地址簿会丢掉 password 字段（ab_model.dart:1105 主动 remove），
//     所以点击设备时仍需输入一次密码；免密要等非 legacy 地址簿或客户端改动。
//   - hbbs 的 peer 表不存设备名（RegisterPeer 只发 id+serial），设备名只能
//     来自「某台机器登录过一次」时上报的 hostname，未登录过的设备只能显示 ID。

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';

const PLATFORM = { win: 'Windows', windows: 'Windows', macos: 'Mac OS', linux: 'Linux', android: 'Android', ios: 'iOS' };

function platformOf(os) {
  return PLATFORM[String(os || '').toLowerCase()] || 'Windows';
}

export function installProApi(ctx) {
  const { route, db, readJson, str, verifyPassword, signToken, uid, nowIso, clientIp, throttled, bumpFail } = ctx;
  const ONLINE_TTL_MS = ctx.ONLINE_TTL_MS || 60_000;
  const getSetting = ctx.getSetting || (() => '');
  // 客户端「记住登录」：登录成功后 token 会存进本机配置，下次启动直接复用。
  // 官方 Pro 给的是 2 小时短期 token + refresh 续期，本客户端没有 refresh 逻辑，
  // 2 小时会让「记住登录」第二天就失效，所以这里直接发长效 token（默认 180 天），
  // 并把每一枚登记进 pro_tokens 表 —— 退出登录/改密/删号删行即立刻吊销。
  const PRO_TOKEN_TTL_S = ctx.PRO_TOKEN_TTL_S || 180 * 24 * 3600;

  // ---------------------------------------------------------------- 基础件

  // Pro API 的错误体是 {"error": "..."}，不是我们 v1 的 {ok,error:{code}}
  const proErr = (res, status, message) => {
    const body = JSON.stringify({ error: message });
    res.writeHead(status, {
      'content-type': 'application/json; charset=utf-8',
      'content-length': Buffer.byteLength(body),
      'cache-control': 'no-store',
      'access-control-allow-origin': '*',
    });
    res.end(body);
  };

  const proOk = (res, payload, status = 200) => {
    const body = JSON.stringify(payload);
    res.writeHead(status, {
      'content-type': 'application/json; charset=utf-8',
      'content-length': Buffer.byteLength(body),
      'cache-control': 'no-store',
      'access-control-allow-origin': '*',
    });
    res.end(body);
  };

  // 客户端发的鉴权头：Authorization: Bearer <access_token>（common.dart getHttpHeaders）
  const authUser = (req, res) => {
    const h = req.headers.authorization || '';
    const token = h.startsWith('Bearer ') ? h.slice(7) : '';
    const payload = token ? ctx.verifyToken(token) : null;
    if (!payload) { proErr(res, 401, 'Unauthorized'); return null; }
    // 长效 token 必须仍在 pro_tokens 里：删掉的（退出登录/改密/删号）当场失效，
    // 光靠签名没法在 180 天里撤回。
    const alive = db
      .prepare('SELECT jti FROM pro_tokens WHERE jti = ? AND expires_at > ?')
      .get(payload.jti || '', Date.now());
    if (!alive) { proErr(res, 401, 'Unauthorized'); return null; }
    const user = db.prepare('SELECT * FROM users WHERE id = ?').get(payload.sub);
    if (!user || user.disabled) { proErr(res, 401, 'Unauthorized'); return null; }
    return { ...user, tokenJti: payload.jti };
  };

  // UserPayload（hbbs.dart:26），少一个字段客户端就用默认值，不会崩
  const userPayload = (u) => ({
    name: u.username,
    display_name: u.display_name || u.username,
    avatar: '',
    email: '',
    note: '',
    status: 1,
    is_admin: u.role === 'admin',
    verifier: '',
  });

  const now = () => Date.now();

  // ---------------------------------------------------------------- 正在远程状态
  //
  // 控制端的远程桌面窗口起来后每 10s 上报一次 /api/remote/heartbeat，关闭时上报
  // /api/remote/end；超过 TTL 没心跳就自动视为已结束（控制端崩溃/断网兜底）。
  // 按 peer_id 全局共享：同一台桌面不管是谁在控，其它客户端的地址簿都能看到标记。
  const REMOTE_ACTIVE_TTL_MS = Number(process.env.REMOTE_ACTIVE_TTL_MS) || 35_000;
  db.exec(`CREATE TABLE IF NOT EXISTS remote_sessions (
    user_id    TEXT NOT NULL,
    peer_id    TEXT NOT NULL,
    controller TEXT NOT NULL,
    last_seen  INTEGER NOT NULL,
    started_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, peer_id, controller)
  )`);
  const activeRemotePeers = () => {
    const cutoff = now() - REMOTE_ACTIVE_TTL_MS;
    return db.prepare(
      'SELECT DISTINCT peer_id FROM remote_sessions WHERE last_seen >= ? ORDER BY peer_id'
    ).all(cutoff).map((r) => r.peer_id);
  };

  function deviceByPeer(userId, peerId) {
    return db.prepare('SELECT * FROM devices WHERE user_id = ? AND peer_id = ?').get(userId, peerId);
  }

  /** 同时接受两类 token：Pro API 客户端的长效 token（必须仍在 pro_tokens 里）与
   *  管理后台的 v1 短期 token（jti 不是 pro_ 前缀、由同一密钥签发）。用于 OTA
   *  这类「客户端与管理后台都要调」的端点。 */
  const authAnyUser = (req, res) => {
    const h = req.headers.authorization || '';
    const token = h.startsWith('Bearer ') ? h.slice(7) : '';
    const payload = token ? ctx.verifyToken(token) : null;
    if (!payload) { proErr(res, 401, 'Unauthorized'); return null; }
    const user = db.prepare('SELECT * FROM users WHERE id = ?').get(payload.sub);
    if (!user || user.disabled) { proErr(res, 401, 'Unauthorized'); return null; }
    if (String(payload.jti || '').startsWith('pro')) {
      const alive = db
        .prepare('SELECT jti FROM pro_tokens WHERE jti = ? AND expires_at > ?')
        .get(payload.jti, Date.now());
      if (!alive) { proErr(res, 401, 'Unauthorized'); return null; }
    }
    return { ...user, tokenJti: payload.jti };
  };

  // ---------------------------------------------------------------- OTA 升级
  //
  // 管理后台上传新版客户端整包（zip，内容 = 客户端 app 目录：exe/dll/data），发布为
  // 最新版本；所有登录本服务的客户端在心跳里拿到 otaVersion，比本机版本新就拉
  // /api/ota/latest 拿地址/校验值，流式下载并校验 sha256 后执行安装脚本（停服务 →
  // 覆盖安装目录 → 起服务 → 拉起程序），升级结果回到 /api/ota/report。
  const OTA_DIR = process.env.OTA_DIR || path.join(ctx.DATA_DIR || process.cwd(), 'ota');
  const OTA_MAX_BYTES = Number(process.env.OTA_MAX_BYTES) || 300 * 1024 * 1024;
  db.exec(`CREATE TABLE IF NOT EXISTS ota_releases (
    id         TEXT PRIMARY KEY,
    version    TEXT NOT NULL,
    notes      TEXT NOT NULL DEFAULT '',
    file_name  TEXT NOT NULL,
    size       INTEGER NOT NULL DEFAULT 0,
    sha256     TEXT NOT NULL DEFAULT '',
    force      INTEGER NOT NULL DEFAULT 0,
    active     INTEGER NOT NULL DEFAULT 1,
    created_by TEXT NOT NULL DEFAULT '',
    created_at INTEGER NOT NULL
  )`);
  db.exec(`CREATE TABLE IF NOT EXISTS ota_status (
    peer_id        TEXT PRIMARY KEY,
    user_id        TEXT NOT NULL DEFAULT '',
    version        TEXT NOT NULL DEFAULT '',
    target_version TEXT NOT NULL DEFAULT '',
    status         TEXT NOT NULL DEFAULT '',
    message        TEXT NOT NULL DEFAULT '',
    updated_at     INTEGER NOT NULL
  )`);

  const parseVer = (v) => String(v || '').replace(/^v/i, '').split('.').map((p) => parseInt(p, 10) || 0);
  const cmpVer = (a, b) => {
    const x = parseVer(a), y = parseVer(b);
    const n = Math.max(x.length, y.length);
    for (let i = 0; i < n; i++) {
      const d = (x[i] || 0) - (y[i] || 0);
      if (d !== 0) return d > 0 ? 1 : -1;
    }
    return 0;
  };
  const latestOta = () => {
    const rows = db.prepare('SELECT * FROM ota_releases WHERE active = 1').all();
    if (!rows.length) return null;
    rows.sort((a, b) => cmpVer(b.version, a.version) || b.created_at - a.created_at);
    return rows[0];
  };
  const otaPayload = (r) => ({
    id: r.id,
    version: r.version,
    notes: r.notes,
    size: r.size,
    sha256: r.sha256,
    force: !!r.force,
    active: !!r.active,
    createdAt: r.created_at,
    createdBy: r.created_by,
    download: `/api/ota/download/${r.id}`,
  });

  /**
   * 登记/更新一台设备。调用点两处，各写各的字段，互不覆盖：
   *   - 登录：写 name（机器上报的 hostname）、os、uuid
   *   - 地址簿回写：写 alias（用户起的名字）、note、grp、tags
   * 拆开的原因是客户端每次登录都上报 hostname，如果和 alias 共用一列，
   * 用户改的名字每登录一次就被冲掉一次。
   */
  function upsertDevice(userId, peerId, patch = {}) {
    if (!/^\d{6,15}$/.test(peerId)) return null;
    const pick = (k, max) => (patch[k] !== undefined ? str(patch[k], max) : undefined);
    const row = deviceByPeer(userId, peerId);
    if (row) {
      const next = {
        name: pick('name', 64) ?? row.name,
        alias: pick('alias', 64) ?? row.alias,
        os: pick('os', 32) ?? row.os,
        note: pick('note', 200) ?? row.note,
        grp: pick('grp', 32) ?? row.grp,
        uuid: pick('uuid', 64) ?? row.uuid,
        tags: patch.tags !== undefined ? patch.tags : row.tags,
      };
      db.prepare(
        'UPDATE devices SET name = ?, alias = ?, os = ?, note = ?, grp = ?, uuid = ?, tags = ?, last_seen = ? WHERE id = ?'
      ).run(next.name, next.alias, next.os, next.note, next.grp, next.uuid, next.tags, now(), row.id);
      return db.prepare('SELECT * FROM devices WHERE id = ?').get(row.id);
    }
    const id = uid('d');
    db.prepare(
      'INSERT INTO devices (id,user_id,peer_id,name,alias,os,roles,note,grp,uuid,tags,last_seen,created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)'
    ).run(
      id, userId, peerId,
      str(patch.name, 64), str(patch.alias, 64),
      str(patch.os, 32), 'host',
      str(patch.note, 200), str(patch.grp, 32),
      str(patch.uuid, 64), patch.tags || '',
      now(), nowIso()
    );
    return db.prepare('SELECT * FROM devices WHERE id = ?').get(id);
  }

  // 显示优先级：用户起的名字 > 机器上报的 hostname > 兜底的 ID
  const nameOf = (row) => row.alias || row.name || '';
  const displayName = (row) => nameOf(row) || `设备 ${row.peer_id}`;

  // 地址簿里的 peer 形状，见 peer_model.dart Peer.fromJson / toCustomJson
  function abPeer(row, owner, remoteSet) {
    const tags = row.tags ? String(row.tags).split(',').filter(Boolean) : [];
    return {
      id: row.peer_id,
      hash: '',
      // 免密：设备级密码优先，没设就用后台的统一密码。客户端 peer_card.dart
      // 拿到非空 password 后不再弹密码框（本包已放开「个人地址簿」这一限制）。
      password: row.ab_password || getSetting('default_ab_password', ''),
      username: '',
      hostname: row.name || '',
      platform: platformOf(row.os),
      // alias 仍然给「别名优先、否则主机名」：老客户端只看这一个字段，
      // 不能让它变空。新客户端会用 alias != hostname 判断是否真有别名。
      alias: nameOf(row),
      tags,
      forceAlwaysRelay: 'false',
      rdpPort: '',
      rdpUsername: '',
      loginName: owner.username,
      device_group_name: row.grp || '',
      note: row.note || '',
      same_server: true,
      // 是否正被远程控制（旧客户端忽略多余字段；新客户端以 /api/heartbeat 的实时集合为准）
      remote: remoteSet ? remoteSet.has(row.peer_id) : false,
    };
  }

  // PeerPayload（group_model.dart 用），字段名与 abPeer 不同
  function peerPayload(row, owner, remoteSet) {
    return {
      id: row.peer_id,
      info: {
        username: '',
        os: row.os || '',
        // device_name 只给设备上报的主机名，别名单独给 alias，
        // 否则「设备」页的卡片拿不到真实 PC 名。
        device_name: row.name || '',
        alias: row.alias || row.name || '',
      },
      status: 1,
      online: Date.now() - (row.last_seen || 0) < ONLINE_TTL_MS,
      user: owner.username,
      user_name: owner.display_name || owner.username,
      device_group_name: row.grp || '',
      note: row.note || '',
      remote: remoteSet ? remoteSet.has(row.peer_id) : false,
    };
  }

  const paginate = (rows, url, pageSizeDefault = 100) => {
    const current = Math.max(1, Number(url.searchParams.get('current') || 1));
    const pageSize = Math.max(1, Number(url.searchParams.get('pageSize') || pageSizeDefault));
    const start = (current - 1) * pageSize;
    return { total: rows.length, data: rows.slice(start, start + pageSize) };
  };

  // ---------------------------------------------------------------- 登录

  route('POST', '/api/login', async (req, res) => {
    const b = await readJson(req).catch(() => ({}));
    const username = str(b.username, 64).toLowerCase();
    const password = str(b.password, 200);
    const type = str(b.type, 32) || 'account';

    if (type !== 'account') {
      // 短信 / 邮箱验证码 / 2FA 不做；返回错误而不是假装成功
      return proErr(res, 400, `不支持的登录方式: ${type}`);
    }
    if (!username || !password) return proErr(res, 400, '用户名或密码为空');

    const key = `pro|${username}|${clientIp(req)}`;
    if (throttled(key)) return proErr(res, 429, '尝试次数过多，请 10 分钟后再试');

    const user = db.prepare('SELECT * FROM users WHERE username = ?').get(username);
    if (!user || user.disabled || !verifyPassword(password, user.pw_salt, user.pw_hash)) {
      bumpFail(key);
      return proErr(res, 401, '用户名或密码错误');
    }
    // 登录成功即清空失败计数，和 v1 的登录行为保持一致
    ctx.failCounter && ctx.failCounter.delete(key);

    // 关键一步：客户端会上报自己的 peerId + hostname，设备列表由此自动成形
    const peerId = str(b.id, 32);
    let deviceInfo = {};
    try { deviceInfo = typeof b.deviceInfo === 'object' && b.deviceInfo ? b.deviceInfo : JSON.parse(b.deviceInfo || '{}'); } catch {}
    if (peerId) {
      upsertDevice(user.id, peerId, {
        name: deviceInfo.name || undefined,
        os: deviceInfo.os || undefined,
        uuid: str(b.uuid, 64),
      });
    }

    const jti = 'pro' + uid('');
    const access = signToken({ sub: user.id, jti }, PRO_TOKEN_TTL_S);
    // 顺手清掉过期登记，免得表一直长
    db.prepare('DELETE FROM pro_tokens WHERE expires_at < ?').run(Date.now());
    db.prepare('INSERT INTO pro_tokens (jti, user_id, expires_at, created_at) VALUES (?,?,?,?)')
      .run(jti, user.id, Date.now() + PRO_TOKEN_TTL_S * 1000, Date.now());
    // type 必须是 access_token，否则客户端认为是 2FA/邮箱校验阶段（user_model.dart:228）
    proOk(res, { type: 'access_token', access_token: access, user: userPayload(user) });
  });

  route('POST', '/api/logout', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    // 退出登录 = 吊销这枚长效 token，否则它还能用 180 天
    if (user.tokenJti) db.prepare('DELETE FROM pro_tokens WHERE jti = ?').run(user.tokenJti);
    const b = await readJson(req).catch(() => ({}));
    const peerId = str(b.id, 32);
    // 不可信来源：只允许把「自己账号下的这台设备」标记为离线
    if (peerId) {
      db.prepare('UPDATE devices SET last_seen = 0 WHERE user_id = ? AND peer_id = ?').run(user.id, peerId);
      // 这台机器退出登录后不再有远程窗口，顺手撤掉它作为控制端上报的「正在远程」
      db.prepare('DELETE FROM remote_sessions WHERE user_id = ? AND controller = ?').run(user.id, peerId);
    }
    proOk(res, {});
  });

  route('POST', '/api/currentUser', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    proOk(res, userPayload(user));
  });

  route('GET', '/api/login-options', async (req, res) => {
    proOk(res, []);   // 第三方登录（OIDC）不做
  });

  // 客户端心跳：本机每 10s 上报一次自己还在线，地址簿的「在线」状态由此可靠。
  // 官方 Pro 协议里没有这个端点，是我们自己的扩展，客户端已按此实现。
  // 响应里带回：
  //   abVersion：后台改过这台设备（改名/分组/备注/免密密码）就会变，
  //     客户端发现比自己记的版本新就自动重拉地址簿，不用重开窗口。
  //   remotePeers：当前正被远程控制的设备 peer_id 列表，客户端据此在卡片上显示
  //     「正在远程」标记（每轮心跳都会带，状态变化最迟一个心跳周期内同步到所有客户端）。
  route('POST', '/api/heartbeat', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const abVersion = Number(user.ab_version || 0);
    const remotePeers = activeRemotePeers();
    const latest = latestOta();
    const otaVersion = latest ? latest.version : '';
    const b = await readJson(req).catch(() => ({}));
    const peerId = str(b.id || b.peerId, 32);
    if (!/^\d{6,15}$/.test(peerId)) return proErr(res, 400, 'invalid peer id');
    const row = deviceByPeer(user.id, peerId);
    if (!row) {
      // 客户端换了 ID（重装/换机）时就地登记，避免心跳因为「设备不存在」被丢
      const created = upsertDevice(user.id, peerId, {
        name: str(b.hostname, 64) || undefined,
        os: str(b.os, 32) || undefined,
      });
      return proOk(res, { ok: true, created: true, deviceId: created && created.id, abVersion, remotePeers, otaVersion });
    }
    db.prepare('UPDATE devices SET last_seen = ? WHERE id = ?').run(now(), row.id);
    proOk(res, { ok: true, deviceId: row.id, abVersion, remotePeers, otaVersion });
  });

  // ---------------------------------------------------------------- 正在远程上报

  // 控制端远程桌面窗口的存活心跳：带上被控设备 peerId + 本机 controllerId。
  // 同一台控制机对同一台被控机只存一行，重复心跳只刷新 last_seen。
  route('POST', '/api/remote/heartbeat', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const b = await readJson(req).catch(() => ({}));
    const peerId = str(b.peerId || b.id, 32);
    if (!/^\d{6,15}$/.test(peerId)) return proErr(res, 400, 'invalid peer id');
    const controller = str(b.controllerId || b.controller, 32) || `ip:${clientIp(req)}`;
    const t = now();
    // 顺手清掉早已过期的僵尸行，表不会无限长
    db.prepare('DELETE FROM remote_sessions WHERE last_seen < ?').run(t - REMOTE_ACTIVE_TTL_MS * 10);
    db.prepare(
      'INSERT INTO remote_sessions (user_id, peer_id, controller, last_seen, started_at) VALUES (?,?,?,?,?) ' +
      'ON CONFLICT(user_id, peer_id, controller) DO UPDATE SET last_seen = excluded.last_seen'
    ).run(user.id, peerId, controller, t, t);
    proOk(res, { ok: true }, 200);
  });

  route('POST', '/api/remote/end', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const b = await readJson(req).catch(() => ({}));
    const peerId = str(b.peerId || b.id, 32);
    if (!/^\d{6,15}$/.test(peerId)) return proErr(res, 400, 'invalid peer id');
    const controller = str(b.controllerId || b.controller, 32) || `ip:${clientIp(req)}`;
    db.prepare('DELETE FROM remote_sessions WHERE user_id = ? AND peer_id = ? AND controller = ?')
      .run(user.id, peerId, controller);
    proOk(res, {}, 200);
  });

  // ---------------------------------------------------------------- 设备列表

  route('GET', '/api/users', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const url = new URL(req.url, 'http://x');
    const page = paginate([user], url);
    proOk(res, { total: page.total, data: page.data.map(userPayload) });
  });

  route('GET', '/api/device-group/accessible', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const rows = db.prepare(
      "SELECT grp AS name FROM devices WHERE user_id = ? AND grp != '' GROUP BY grp ORDER BY grp"
    ).all(user.id);
    proOk(res, { total: rows.length, data: rows });
  });

  route('GET', '/api/peers', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const url = new URL(req.url, 'http://x');
    const rows = db.prepare('SELECT * FROM devices WHERE user_id = ? ORDER BY grp, name').all(user.id);
    const page = paginate(rows, url);
    const remoteSet = new Set(activeRemotePeers());
    proOk(res, { total: page.total, data: page.data.map((r) => peerPayload(r, user, remoteSet)) });
  });

  // 从账号里删除一台设备。地址簿删除、「设备」页删除都走这里：
  // 只在客户端本地删掉的话，下次 GET /api/peers 或 /api/ab 又会把它拉回来，
  // 这也是「删掉后刷新还在」的根因。
  route('DELETE', '/api/peers/:peerId', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const peerId = str(req.params.peerId, 32);
    if (!/^\d{6,15}$/.test(peerId)) return proErr(res, 400, '无效的设备 ID');
    const info = db.prepare('DELETE FROM devices WHERE user_id = ? AND peer_id = ?').run(user.id, peerId);
    if (!info.changes) return proErr(res, 404, '设备不存在');
    proOk(res, {}, 200);
  });

  // ---------------------------------------------------------------- 界面偏好
  //
  // 客户端只把「纯显示」的选项（视图类型 / 排序 / 标签顺序）存在本机，
  // 重装或换机器就丢了。这里按账号存一份，新客户端本地没值时自动恢复。
  db.exec(`CREATE TABLE IF NOT EXISTS user_prefs (
    user_id TEXT NOT NULL,
    k       TEXT NOT NULL,
    v       TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (user_id, k)
  )`);

  const UI_PREF_KEYS = new Set(['peer-card-ui-type', 'peer-sorting', 'peer-tab-order']);

  route('GET', '/api/prefs', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const rows = db.prepare('SELECT k, v FROM user_prefs WHERE user_id = ?').all(user.id);
    const data = {};
    for (const r of rows) data[r.k] = r.v;
    proOk(res, data);
  });

  route('POST', '/api/prefs', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const b = await readJson(req).catch(() => ({}));
    const data = b && typeof b.data === 'object' && b.data !== null ? b.data : b;
    if (!data || typeof data !== 'object') return proErr(res, 400, '无效的偏好数据');
    const up = db.prepare(
      'INSERT INTO user_prefs (user_id, k, v) VALUES (?, ?, ?) ' +
      'ON CONFLICT(user_id, k) DO UPDATE SET v = excluded.v'
    );
    let n = 0;
    for (const [k, v] of Object.entries(data)) {
      // 只认白名单：这个接口跟着用户的 token 走，别让它变成任意 key 的存储
      if (!UI_PREF_KEYS.has(k)) continue;
      up.run(user.id, k, str(v, 512));
      n += 1;
    }
    proOk(res, { updated: n }, 200);
  });

  // ---------------------------------------------------------------- 地址簿（legacy 模式）

  // 返回 404：客户端据此判定「老服务端」并切到 legacy 地址簿（ab_model.dart:271）
  route('POST', '/api/ab/personal', async (req, res) => {
    proErr(res, 404, 'address book v2 not supported');
  });

  route('GET', '/api/ab', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const rows = db.prepare('SELECT * FROM devices WHERE user_id = ? ORDER BY grp, name').all(user.id);
    const remoteSet = new Set(activeRemotePeers());
    const data = {
      tags: [...new Set(rows.flatMap((r) => (r.tags ? String(r.tags).split(',') : [])).filter(Boolean))],
      peers: rows.map((r) => abPeer(r, user, remoteSet)),
      tag_colors: '{}',
    };
    // licensed_devices 只用来拦住「添加数量」，给个大值即可（ab_model.dart:997）
    // ab_version 给客户端记账，重拉成功后存下来，和心跳里的版本号比对
    proOk(res, {
      data: JSON.stringify(data),
      licensed_devices: 1000,
      ab_version: Number(user.ab_version || 0),
    });
  });

  route('POST', '/api/ab', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const b = await readJson(req).catch(() => ({}));
    let data = b.data;
    if (typeof data === 'string') { try { data = JSON.parse(data); } catch { data = null; } }
    if (!data || typeof data !== 'object') return proErr(res, 400, '无效的地址簿数据');

    let updated = 0;
    for (const p of Array.isArray(data.peers) ? data.peers : []) {
      const peerId = str(p.id, 32);
      if (!/^\d{6,15}$/.test(peerId)) continue;
      const alias = str(p.alias, 64);
      const hostname = str(p.hostname, 64);
      const existing = deviceByPeer(user.id, peerId);
      // 客户端提交的是全量地址簿，清空备注/分组/标签这类操作也必须能生效，
      // 所以这里用 !== undefined 判断，而不是用 || 把空值当「未提交」。
      upsertDevice(user.id, peerId, {
        // 没改名时客户端会把 alias 填成 hostname，这种按「没起别名」存空，
        // 这样机器换主机名后标题也能跟着变
        alias: alias && alias !== hostname ? alias : '',
        // hostname 只用来补齐新设备，已有设备保留自己上报过的，不被客户端本地缓存覆盖
        name: !existing || !existing.name ? hostname || undefined : undefined,
        note: p.note !== undefined ? str(p.note, 200) : undefined,
        grp: p.device_group_name !== undefined ? str(p.device_group_name, 32) : undefined,
        tags: Array.isArray(p.tags) ? p.tags.map((t) => str(t, 32)).filter(Boolean).join(',') : undefined,
      });
      updated += 1;
    }
    // 客户端只关心 200 + 空体（ab_model.dart:1070）
    proOk(res, {}, 200);
    return updated;
  });

  // ---------------------------------------------------------------- 审计

  route('POST', '/api/audit', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    const b = await readJson(req).catch(() => ({}));
    const fromPeer = str(b.peer_id || b.id, 32);
    const toPeer = str(b.to_peer || b.conn_id, 32);
    const action = str(b.action, 32) || 'connect';
    // 只记录有意义的方向，其它（心跳类）直接忽略
    if (fromPeer && toPeer && fromPeer !== toPeer) {
      db.prepare(
        'INSERT INTO sessions (id,user_id,from_peer,to_peer,started_at,client_name,ip) VALUES (?,?,?,?,?,?,?)'
      ).run(uid('s'), user.id, fromPeer, toPeer, now(), action, clientIp(req));
    }
    proOk(res, { total: 0, data: [] });
  });

  route('GET', '/api/audit', async (req, res) => {
    const user = authUser(req, res); if (!user) return;
    proOk(res, { total: 0, data: [] });
  });

  // ---------------------------------------------------------------- OTA 端点
  //
  //   POST   /api/ota/publish?version=1.5.6&notes=...&force=0   管理员；body 为升级包 zip 原始字节
  //   GET    /api/ota/latest?version=1.5.5                      客户端检查更新
  //   GET    /api/ota/download/:id                              客户端下载升级包（鉴权）
  //   POST   /api/ota/report                                    客户端上报升级状态
  //   GET    /api/ota/releases                                  版本列表（管理后台）
  //   DELETE /api/ota/releases/:id                              管理员；删除版本（连同文件）
  //   GET    /api/ota/status                                    管理员；各设备最近一次升级结果

  route('POST', '/api/ota/publish', async (req, res) => {
    const user = authAnyUser(req, res); if (!user) return;
    if (user.role !== 'admin') return proErr(res, 403, '仅管理员可发布升级包');
    const url = new URL(req.url, 'http://x');
    const version = str(url.searchParams.get('version'), 32).replace(/^v/i, '');
    if (!/^\d+(\.\d+){1,3}$/.test(version)) return proErr(res, 400, '版本号格式应为 x.y.z（如 1.5.6）');
    const notes = str(url.searchParams.get('notes'), 1000);
    const force = /^(1|true)$/i.test(url.searchParams.get('force') || '') ? 1 : 0;

    fs.mkdirSync(OTA_DIR, { recursive: true });
    const id = uid('ota');
    const tmp = path.join(OTA_DIR, id + '.uploading');
    const finalPath = path.join(OTA_DIR, id + '.zip');
    const hash = crypto.createHash('sha256');
    let size = 0;
    let tooLarge = false;
    const meter = new Transform({
      transform(chunk, _enc, cb) {
        size += chunk.length;
        if (size > OTA_MAX_BYTES) { tooLarge = true; return cb(new Error('TOO_LARGE')); }
        hash.update(chunk);
        cb(null, chunk);
      },
    });
    try {
      await pipeline(req, meter, fs.createWriteStream(tmp));
    } catch (err) {
      try { fs.unlinkSync(tmp); } catch {}
      if (tooLarge) return proErr(res, 413, `升级包过大（上限 ${Math.round(OTA_MAX_BYTES / 1048576)} MB）`);
      return proErr(res, 400, '上传中断：' + (err && err.message ? err.message : 'unknown'));
    }
    // 基本校验：zip 魔数 + 必须是客户端整包（含 1211Remote.exe；zip 目录项名不压缩，直接搜）
    let buf;
    try { buf = fs.readFileSync(tmp); } catch { buf = null; }
    const isZip = buf && buf.length > 4 && buf[0] === 0x50 && buf[1] === 0x4b && (buf[2] === 0x03 || buf[2] === 0x05);
    if (!isZip) {
      try { fs.unlinkSync(tmp); } catch {}
      return proErr(res, 400, '升级包不是 zip 文件');
    }
    if (size < 100 * 1024 || !buf.includes('1211Remote.exe')) {
      try { fs.unlinkSync(tmp); } catch {}
      return proErr(res, 400, '升级包内容不对：应打包客户端 app 目录（含 1211Remote.exe）');
    }
    const sha256 = hash.digest('hex');
    fs.renameSync(tmp, finalPath);
    const t = now();
    db.prepare(
      'INSERT INTO ota_releases (id,version,notes,file_name,size,sha256,force,active,created_by,created_at) VALUES (?,?,?,?,?,?,?,?,?,?)'
    ).run(id, version, notes, path.basename(finalPath), size, sha256, force, 1, user.username || '', t);
    // 同一时间只保留一个「当前版本」：新发布的把旧的置为历史
    db.prepare('UPDATE ota_releases SET active = 0 WHERE id != ?').run(id);
    const row = db.prepare('SELECT * FROM ota_releases WHERE id = ?').get(id);
    proOk(res, otaPayload(row), 200);
  });

  route('GET', '/api/ota/latest', async (req, res) => {
    const user = authAnyUser(req, res); if (!user) return;
    const url = new URL(req.url, 'http://x');
    const cur = str(url.searchParams.get('version'), 32).replace(/^v/i, '') || '0.0.0';
    const rel = latestOta();
    if (!rel || cmpVer(rel.version, cur) <= 0) {
      return proOk(res, { hasUpdate: false, currentVersion: cur });
    }
    proOk(res, { hasUpdate: true, currentVersion: cur, latest: otaPayload(rel) });
  });

  route('GET', '/api/ota/download/:id', async (req, res) => {
    const user = authAnyUser(req, res); if (!user) return;
    const row = db.prepare('SELECT * FROM ota_releases WHERE id = ?').get(str(req.params.id, 64));
    const fp = row ? path.join(OTA_DIR, path.basename(row.file_name)) : '';
    if (!row || !fp || !fs.existsSync(fp)) return proErr(res, 404, '升级包不存在');
    const stat = fs.statSync(fp);
    res.writeHead(200, {
      'content-type': 'application/zip',
      'content-length': stat.size,
      'content-disposition': `attachment; filename="1211remote-${row.version}.zip"`,
      'cache-control': 'no-store',
      'access-control-allow-origin': '*',
    });
    fs.createReadStream(fp).pipe(res);
  });

  route('POST', '/api/ota/report', async (req, res) => {
    const user = authAnyUser(req, res); if (!user) return;
    const b = await readJson(req).catch(() => ({}));
    const peerId = str(b.peerId || b.id, 32);
    if (!/^\d{6,15}$/.test(peerId)) return proErr(res, 400, 'invalid peer id');
    const version = str(b.version, 32).replace(/^v/i, '');
    const target = str(b.targetVersion, 32).replace(/^v/i, '');
    const status = str(b.status, 16);
    const message = str(b.message, 300);
    db.prepare(
      'INSERT INTO ota_status (peer_id,user_id,version,target_version,status,message,updated_at) VALUES (?,?,?,?,?,?,?) ' +
      'ON CONFLICT(peer_id) DO UPDATE SET user_id=excluded.user_id, version=excluded.version, ' +
      'target_version=excluded.target_version, status=excluded.status, message=excluded.message, updated_at=excluded.updated_at'
    ).run(peerId, user.id, version, target, status, message, now());
    proOk(res, { ok: true });
  });

  route('GET', '/api/ota/releases', async (req, res) => {
    const user = authAnyUser(req, res); if (!user) return;
    const rows = db.prepare('SELECT * FROM ota_releases ORDER BY created_at DESC').all();
    proOk(res, { total: rows.length, data: rows.map(otaPayload) });
  });

  route('DELETE', '/api/ota/releases/:id', async (req, res) => {
    const user = authAnyUser(req, res); if (!user) return;
    if (user.role !== 'admin') return proErr(res, 403, '仅管理员可删除升级包');
    const row = db.prepare('SELECT * FROM ota_releases WHERE id = ?').get(str(req.params.id, 64));
    if (!row) return proErr(res, 404, '版本不存在');
    db.prepare('DELETE FROM ota_releases WHERE id = ?').run(row.id);
    try { fs.unlinkSync(path.join(OTA_DIR, path.basename(row.file_name))); } catch {}
    proOk(res, { ok: true });
  });

  route('GET', '/api/ota/status', async (req, res) => {
    const user = authAnyUser(req, res); if (!user) return;
    if (user.role !== 'admin') return proErr(res, 403, '仅管理员可查看升级状态');
    const rows = db.prepare('SELECT * FROM ota_status ORDER BY updated_at DESC').all();
    const nameStmt = db.prepare('SELECT name, alias FROM devices WHERE peer_id = ? ORDER BY last_seen DESC LIMIT 1');
    const data = rows.map((r) => {
      const d = nameStmt.get(r.peer_id);
      return {
        peerId: r.peer_id,
        name: d ? (d.alias || d.name || '') : '',
        version: r.version,
        targetVersion: r.target_version,
        status: r.status,
        message: r.message,
        updatedAt: r.updated_at,
      };
    });
    proOk(res, { total: data.length, data });
  });
}
