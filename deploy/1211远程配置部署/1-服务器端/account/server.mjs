// LAN remote-control account service (V0.1)
// Zero npm dependencies: node:http + node:crypto + node:sqlite (Node >= 22)
//
//   node server.mjs                      start the service
//   node server.mjs create-user <u> <p>  bootstrap an account
//
import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { installProApi } from './proapi.mjs';

const ROOT = path.dirname(fileURLToPath(import.meta.url));
const ADMIN_DIR = path.join(ROOT, 'admin');
const DATA_DIR = process.env.DATA_DIR || path.join(ROOT, 'data');
const DB_PATH = process.env.DB_PATH || path.join(DATA_DIR, 'lanrc.db');
const PORT = Number(process.env.PORT || 5180);
const HOST = process.env.HOST || '0.0.0.0';
const ONLINE_TTL_MS = 60_000;
const ACCESS_TTL_S = 2 * 3600;
const REFRESH_TTL_S = 30 * 24 * 3600;

fs.mkdirSync(DATA_DIR, { recursive: true });

function loadSecret() {
  const p = path.join(DATA_DIR, 'jwt.secret');
  if (fs.existsSync(p)) return fs.readFileSync(p, 'utf8').trim();
  const s = crypto.randomBytes(48).toString('hex');
  fs.writeFileSync(p, s, { mode: 0o600 });
  return s;
}
const JWT_SECRET = process.env.JWT_SECRET || loadSecret();

const db = new DatabaseSync(DB_PATH);
db.exec(`
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS users (
  id           TEXT PRIMARY KEY,
  username     TEXT NOT NULL UNIQUE,
  pw_hash      TEXT NOT NULL,
  pw_salt      TEXT NOT NULL,
  display_name TEXT NOT NULL DEFAULT '',
  role         TEXT NOT NULL DEFAULT 'member',
  disabled     INTEGER NOT NULL DEFAULT 0,
  -- 地址簿版本号：后台改动该账号下的设备（改名/分组/备注/免密密码）就 +1，
  -- 客户端心跳拿到新版本号后自动重拉一次地址簿，避免改名要重开窗口才生效
  ab_version   INTEGER NOT NULL DEFAULT 0,
  created_at   TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS devices (
  id               TEXT PRIMARY KEY,
  user_id          TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  peer_id          TEXT NOT NULL,
  name             TEXT NOT NULL DEFAULT '',
  alias            TEXT NOT NULL DEFAULT '',
  os               TEXT NOT NULL DEFAULT '',
  roles            TEXT NOT NULL DEFAULT 'host',
  note             TEXT NOT NULL DEFAULT '',
  grp              TEXT NOT NULL DEFAULT '',
  uuid             TEXT NOT NULL DEFAULT '',
  tags             TEXT NOT NULL DEFAULT '',
  allow_unattended INTEGER NOT NULL DEFAULT 1,
  ab_password      TEXT NOT NULL DEFAULT '',
  last_seen        INTEGER NOT NULL DEFAULT 0,
  created_at       TEXT NOT NULL,
  UNIQUE (user_id, peer_id)
);

-- 全局/单点配置。目前用到：default_ab_password（后台下发给客户端的统一免密密码）
CREATE TABLE IF NOT EXISTS settings (
  k TEXT PRIMARY KEY,
  v TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS sessions (
  id           TEXT PRIMARY KEY,
  user_id      TEXT NOT NULL,
  from_peer    TEXT NOT NULL,
  to_peer      TEXT NOT NULL,
  started_at   INTEGER NOT NULL,
  ended_at     INTEGER,
  client_name  TEXT NOT NULL DEFAULT '',
  ip           TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS refresh_tokens (
  jti        TEXT PRIMARY KEY,
  user_id    TEXT NOT NULL,
  expires_at INTEGER NOT NULL
);

-- 桌面客户端「记住登录」用的长效 token 登记表。
-- 客户端的登录走 Pro API 兼容层（/api/login），拿到的 access_token 会写进本机配置，
-- 下次启动直接复用。这种 token 不能再是 2 小时，否则「记住登录」第二天就失效；
-- 但长有效期必须能吊销，所以每一枚签发记录在册：退出登录/改密/删号时删行即可立刻作废。
CREATE TABLE IF NOT EXISTS pro_tokens (
  jti        TEXT PRIMARY KEY,
  user_id    TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_devices_user ON devices(user_id);
CREATE INDEX IF NOT EXISTS idx_sessions_user ON sessions(user_id, started_at DESC);
`);

// 老库补列（已有部署升级上来时 CREATE TABLE IF NOT EXISTS 不会加字段）
{
  const cols = db.prepare('PRAGMA table_info(devices)').all().map((c) => c.name);
  if (!cols.includes('uuid')) db.exec("ALTER TABLE devices ADD COLUMN uuid TEXT NOT NULL DEFAULT ''");
  if (!cols.includes('tags')) db.exec("ALTER TABLE devices ADD COLUMN tags TEXT NOT NULL DEFAULT ''");
  // name 存机器自己上报的 hostname，alias 存用户起的名字。
  // 拆成两列的原因：每次登录都会上报 hostname，用户改的别名不能被它冲掉。
  if (!cols.includes('alias')) db.exec("ALTER TABLE devices ADD COLUMN alias TEXT NOT NULL DEFAULT ''");
  // ab_password：后台为单台设备录入的免密密码，由 /api/ab 下发给客户端
  if (!cols.includes('ab_password')) db.exec("ALTER TABLE devices ADD COLUMN ab_password TEXT NOT NULL DEFAULT ''");
  const ucols = db.prepare('PRAGMA table_info(users)').all().map((c) => c.name);
  if (!ucols.includes('ab_version')) db.exec('ALTER TABLE users ADD COLUMN ab_version INTEGER NOT NULL DEFAULT 0');
}

// ---------------------------------------------------------------- helpers

const b64u = (buf) => Buffer.from(buf).toString('base64url');
const uid = (prefix) => prefix + '_' + crypto.randomBytes(9).toString('hex');
const nowIso = () => new Date().toISOString();

function hashPassword(password, salt = crypto.randomBytes(16).toString('hex')) {
  const hash = crypto.scryptSync(password, salt, 64, { N: 16384, r: 8, p: 1 }).toString('hex');
  return { hash, salt };
}

function verifyPassword(password, salt, expected) {
  const { hash } = hashPassword(password, salt);
  const a = Buffer.from(hash, 'hex');
  const b = Buffer.from(expected, 'hex');
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

function signToken(payload, ttlSeconds) {
  const header = b64u(JSON.stringify({ alg: 'HS256', typ: 'JWT' }));
  const body = b64u(JSON.stringify({ ...payload, iat: Math.floor(Date.now() / 1000), exp: Math.floor(Date.now() / 1000) + ttlSeconds }));
  const sig = crypto.createHmac('sha256', JWT_SECRET).update(`${header}.${body}`).digest('base64url');
  return `${header}.${body}.${sig}`;
}

function verifyToken(token) {
  if (typeof token !== 'string') return null;
  const parts = token.split('.');
  if (parts.length !== 3) return null;
  const expect = crypto.createHmac('sha256', JWT_SECRET).update(`${parts[0]}.${parts[1]}`).digest('base64url');
  if (expect.length !== parts[2].length) return null;
  if (!crypto.timingSafeEqual(Buffer.from(expect), Buffer.from(parts[2]))) return null;
  let payload;
  try { payload = JSON.parse(Buffer.from(parts[1], 'base64url').toString()); } catch { return null; }
  if (!payload.exp || payload.exp * 1000 < Date.now()) return null;
  return payload;
}

function send(res, status, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(body),
    'cache-control': 'no-store',
  });
  res.end(body);
}
const ok = (res, data, status = 200) => send(res, status, { ok: true, data });
const fail = (res, status, code, message) => send(res, status, { ok: false, error: { code, message } });

function readJson(req, limit = 256 * 1024) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (c) => {
      size += c.length;
      if (size > limit) { reject(Object.assign(new Error('payload too large'), { code: 'PAYLOAD_TOO_LARGE' })); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => {
      if (!chunks.length) return resolve({});
      try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8'))); }
      catch { reject(Object.assign(new Error('invalid json'), { code: 'BAD_JSON' })); }
    });
    req.on('error', reject);
  });
}

const str = (v, max = 200) => (typeof v === 'string' ? v.trim().slice(0, max) : '');
const clientIp = (req) => (req.headers['x-forwarded-for'] || req.socket.remoteAddress || '').toString().split(',')[0].trim();

// 记住每个账号的失败次数，简单防爆破
const failCounter = new Map();
function throttled(key) {
  const rec = failCounter.get(key);
  if (!rec) return false;
  if (Date.now() - rec.at > 10 * 60_000) { failCounter.delete(key); return false; }
  return rec.count >= 8;
}
function bumpFail(key) {
  const rec = failCounter.get(key) || { count: 0, at: Date.now() };
  rec.count += 1; rec.at = Date.now();
  failCounter.set(key, rec);
}

function requireAuth(req, res) {
  const h = req.headers.authorization || '';
  const token = h.startsWith('Bearer ') ? h.slice(7) : '';
  const payload = verifyToken(token);
  if (!payload) { fail(res, 401, 'UNAUTHORIZED', 'token 无效或已过期'); return null; }
  const user = db.prepare('SELECT id, username, display_name, role, disabled FROM users WHERE id = ?').get(payload.sub);
  if (!user || user.disabled) { fail(res, 401, 'UNAUTHORIZED', '账号不可用'); return null; }
  return { ...user, tokenJti: payload.jti };
}

function serializeDevice(row) {
  return {
    id: row.id,
    peerId: row.peer_id,
    name: row.name,
    os: row.os,
    roles: row.roles.split(',').filter(Boolean),
    note: row.note,
    group: row.grp,
    allowUnattended: !!row.allow_unattended,
    hasPassword: !!row.ab_password,
    online: Date.now() - row.last_seen < ONLINE_TTL_MS,
    lastSeen: row.last_seen ? new Date(row.last_seen).toISOString() : null,
  };
}

// ---------------------------------------------------------------- settings

function getSetting(k, fallback = '') {
  const row = db.prepare('SELECT v FROM settings WHERE k = ?').get(k);
  return row ? row.v : fallback;
}

function setSetting(k, v) {
  db.prepare(
    'INSERT INTO settings (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v'
  ).run(k, v == null ? '' : String(v));
}

// 地址簿版本号自增。只在**服务端主动改动**地址簿时调用（后台改设备、统一密码）。
// 客户端自己 POST /api/ab 回写时不加，否则自己写的自己收到新版本，来回死循环。
function bumpAbVersion(userId) {
  if (!userId) return;
  db.prepare('UPDATE users SET ab_version = ab_version + 1 WHERE id = ?').run(userId);
}

function bumpAllAbVersions() {
  db.exec('UPDATE users SET ab_version = ab_version + 1');
}

// 管理后台专用：必须是 admin 角色
function requireAdmin(req, res) {
  const auth = requireAuth(req, res);
  if (!auth) return null;
  if (auth.role !== 'admin') {
    fail(res, 403, 'FORBIDDEN', '需要管理员权限');
    return null;
  }
  return auth;
}


function serializeUser(u) {
  return { id: u.id, username: u.username, displayName: u.display_name, role: u.role };
}

function issueSession(userId) {
  const jti = crypto.randomBytes(12).toString('hex');
  const access = signToken({ sub: userId, jti }, ACCESS_TTL_S);
  const refresh = crypto.randomBytes(32).toString('hex');
  db.prepare('INSERT INTO refresh_tokens (jti, user_id, expires_at) VALUES (?,?,?)')
    .run(refresh, userId, Date.now() + REFRESH_TTL_S * 1000);
  return { access, refresh };
}

// ---------------------------------------------------------------- routes

const routes = [];
const route = (method, pattern, handler) => {
  const keys = [];
  const regex = new RegExp('^' + pattern.replace(/:([a-zA-Z]+)/g, (_, k) => { keys.push(k); return '([^/]+)'; }) + '$');
  routes.push({ method, regex, keys, handler });
};

route('GET', '/api/v1/health', async (req, res) => {
  const users = db.prepare('SELECT COUNT(*) AS n FROM users').get().n;
  ok(res, { service: 'lanrc-account', version: '0.1.0', users, time: nowIso() });
});

route('POST', '/api/v1/auth/register', async (req, res) => {
  // 默认关闭自助注册。
  //
  // 这个端口装到客户网络里就可能被任何一台机器访问；如果放开注册，
  // 陌生人不仅能给自己开账号，还因为「第一个用户自动是管理员」的规则
  // 直接拿到管理权限。装机时请用「创建管理账号.cmd」（走 server.mjs
  // create-user，不经过这个 HTTP 接口），后续加人走管理后台。
  if (process.env.ALLOW_REGISTER !== '1') {
    return fail(res, 403, 'REGISTER_DISABLED', '未开放自助注册，请让管理员在管理后台创建账号');
  }
  const body = await readJson(req);
  const username = str(body.username, 64).toLowerCase();
  const password = str(body.password, 200);
  if (!/^[a-z0-9._-]{3,64}$/.test(username)) return fail(res, 400, 'BAD_USERNAME', '用户名 3-64 位，仅限字母数字 . _ -');
  if (password.length < 8) return fail(res, 400, 'BAD_PASSWORD', '密码至少 8 位');
  if (db.prepare('SELECT 1 FROM users WHERE username = ?').get(username)) return fail(res, 409, 'USER_EXISTS', '用户名已存在');
  const { hash, salt } = hashPassword(password);
  const id = uid('u');
  const isFirst = db.prepare('SELECT COUNT(*) AS n FROM users').get().n === 0;
  db.prepare('INSERT INTO users (id,username,pw_hash,pw_salt,display_name,role,created_at) VALUES (?,?,?,?,?,?,?)')
    .run(id, username, hash, salt, str(body.displayName, 64) || username, isFirst ? 'admin' : 'member', nowIso());
  const user = db.prepare('SELECT * FROM users WHERE id = ?').get(id);
  ok(res, { user: serializeUser(user) }, 201);
});

route('POST', '/api/v1/auth/login', async (req, res) => {
  const body = await readJson(req);
  const username = str(body.username, 64).toLowerCase();
  const password = str(body.password, 200);
  const key = `${username}|${clientIp(req)}`;
  if (throttled(key)) return fail(res, 429, 'TOO_MANY_ATTEMPTS', '尝试次数过多，请 10 分钟后再试');
  const user = db.prepare('SELECT * FROM users WHERE username = ?').get(username);
  if (!user || user.disabled || !verifyPassword(password, user.pw_salt, user.pw_hash)) {
    bumpFail(key);
    return fail(res, 401, 'BAD_CREDENTIALS', '用户名或密码错误');
  }
  failCounter.delete(key);
  const { access, refresh } = issueSession(user.id);
  ok(res, {
    token: access,
    refreshToken: refresh,
    expiresIn: ACCESS_TTL_S,
    user: serializeUser(user),
  });
});

route('POST', '/api/v1/auth/refresh', async (req, res) => {
  const body = await readJson(req);
  const token = str(body.refreshToken, 128);
  const row = db.prepare('SELECT * FROM refresh_tokens WHERE jti = ?').get(token);
  if (!row || row.expires_at < Date.now()) return fail(res, 401, 'BAD_REFRESH', 'refresh token 无效');
  const user = db.prepare('SELECT * FROM users WHERE id = ?').get(row.user_id);
  if (!user || user.disabled) return fail(res, 401, 'UNAUTHORIZED', '账号不可用');
  ok(res, { token: signToken({ sub: user.id, jti: crypto.randomBytes(6).toString('hex') }, ACCESS_TTL_S), expiresIn: ACCESS_TTL_S });
});

route('POST', '/api/v1/auth/logout', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  const body = await readJson(req).catch(() => ({}));
  if (body.refreshToken) db.prepare('DELETE FROM refresh_tokens WHERE jti = ? AND user_id = ?').run(str(body.refreshToken, 128), auth.id);
  db.prepare('DELETE FROM refresh_tokens WHERE user_id = ? AND expires_at < ?').run(auth.id, Date.now());
  ok(res, { loggedOut: true });
});

route('GET', '/api/v1/auth/me', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  ok(res, { user: serializeUser(auth) });
});

// 被控端上线时调用：登记 / 刷新自己的设备记录
route('POST', '/api/v1/devices/report', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  const body = await readJson(req);
  const peerId = str(body.peerId, 64);
  if (!/^\d{6,15}$/.test(peerId)) return fail(res, 400, 'BAD_PEER_ID', 'peerId 应为 RustDesk 数字 ID');
  const roles = Array.isArray(body.roles) ? body.roles.filter((r) => r === 'host' || r === 'controller').join(',') : 'host';
  const name = str(body.name, 64) || `设备 ${peerId}`;
  const os = str(body.os, 32);
  const existing = db.prepare('SELECT * FROM devices WHERE user_id = ? AND peer_id = ?').get(auth.id, peerId);
  if (existing) {
    db.prepare('UPDATE devices SET name = ?, os = ?, roles = ?, last_seen = ? WHERE id = ?')
      .run(name, os, roles || existing.roles, Date.now(), existing.id);
    return ok(res, { device: serializeDevice(db.prepare('SELECT * FROM devices WHERE id = ?').get(existing.id)) });
  }
  const id = uid('d');
  db.prepare('INSERT INTO devices (id,user_id,peer_id,name,os,roles,last_seen,created_at) VALUES (?,?,?,?,?,?,?,?)')
    .run(id, auth.id, peerId, name, os, roles || 'host', Date.now(), nowIso());
  ok(res, { device: serializeDevice(db.prepare('SELECT * FROM devices WHERE id = ?').get(id)) }, 201);
});

route('POST', '/api/v1/devices/:id/heartbeat', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  const row = db.prepare('SELECT * FROM devices WHERE id = ? AND user_id = ?').get(req.params.id, auth.id);
  if (!row) return fail(res, 404, 'NOT_FOUND', '设备不存在');
  db.prepare('UPDATE devices SET last_seen = ? WHERE id = ?').run(Date.now(), row.id);
  ok(res, { online: true });
});

route('GET', '/api/v1/devices', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  const rows = db.prepare('SELECT * FROM devices WHERE user_id = ? ORDER BY grp, name').all(auth.id);
  ok(res, { devices: rows.map(serializeDevice) });
});

route('PATCH', '/api/v1/devices/:id', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  const row = db.prepare('SELECT * FROM devices WHERE id = ? AND user_id = ?').get(req.params.id, auth.id);
  if (!row) return fail(res, 404, 'NOT_FOUND', '设备不存在');
  const b = await readJson(req);
  const name = b.name === undefined ? row.name : str(b.name, 64);
  const note = b.note === undefined ? row.note : str(b.note, 200);
  const grp = b.group === undefined ? row.grp : str(b.group, 32);
  const allow = b.allowUnattended === undefined ? row.allow_unattended : (b.allowUnattended ? 1 : 0);
  db.prepare('UPDATE devices SET name = ?, note = ?, grp = ?, allow_unattended = ? WHERE id = ?')
    .run(name, note, grp, allow, row.id);
  ok(res, { device: serializeDevice(db.prepare('SELECT * FROM devices WHERE id = ?').get(row.id)) });
});

route('DELETE', '/api/v1/devices/:id', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  const info = db.prepare('DELETE FROM devices WHERE id = ? AND user_id = ?').run(req.params.id, auth.id);
  if (!info.changes) return fail(res, 404, 'NOT_FOUND', '设备不存在');
  ok(res, { deleted: true });
});

route('POST', '/api/v1/sessions', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  const b = await readJson(req);
  const toPeer = str(b.toPeerId, 64);
  const fromPeer = str(b.fromPeerId, 64);
  if (!toPeer) return fail(res, 400, 'BAD_REQUEST', '缺少 toPeerId');
  const target = db.prepare('SELECT * FROM devices WHERE user_id = ? AND peer_id = ?').get(auth.id, toPeer);
  if (!target) return fail(res, 404, 'NOT_FOUND', '目标设备不在当前账号下');
  const id = uid('s');
  db.prepare('INSERT INTO sessions (id,user_id,from_peer,to_peer,started_at,client_name,ip) VALUES (?,?,?,?,?,?,?)')
    .run(id, auth.id, fromPeer, toPeer, Date.now(), str(b.clientName, 64), clientIp(req));
  ok(res, { sessionId: id }, 201);
});

route('POST', '/api/v1/sessions/:id/end', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  db.prepare('UPDATE sessions SET ended_at = ? WHERE id = ? AND user_id = ? AND ended_at IS NULL').run(Date.now(), req.params.id, auth.id);
  ok(res, { ended: true });
});

route('GET', '/api/v1/sessions', async (req, res) => {
  const auth = requireAuth(req, res); if (!auth) return;
  const rows = db.prepare('SELECT * FROM sessions WHERE user_id = ? ORDER BY started_at DESC LIMIT 100').all(auth.id);
  ok(res, {
    sessions: rows.map((r) => ({
      id: r.id, fromPeer: r.from_peer, toPeer: r.to_peer,
      startedAt: new Date(r.started_at).toISOString(),
      endedAt: r.ended_at ? new Date(r.ended_at).toISOString() : null,
      clientName: r.client_name, ip: r.ip,
    })),
  });
});

// ---------------------------------------------------------------- 管理后台 API

route('GET', '/api/v1/admin/overview', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  const since = Date.now() - 24 * 3600_000;
  const users = db.prepare('SELECT COUNT(*) AS n FROM users').get().n;
  const disabledUsers = db.prepare('SELECT COUNT(*) AS n FROM users WHERE disabled = 1').get().n;
  const devices = db.prepare('SELECT COUNT(*) AS n FROM devices').get().n;
  const online = db.prepare('SELECT COUNT(*) AS n FROM devices WHERE last_seen >= ?').get(Date.now() - ONLINE_TTL_MS).n;
  const sessions24 = db.prepare('SELECT COUNT(*) AS n FROM sessions WHERE started_at >= ?').get(since).n;
  const withPw = db.prepare("SELECT COUNT(*) AS n FROM devices WHERE ab_password != ''").get().n;
  ok(res, {
    service: 'lanrc-account',
    version: '0.1.0',
    uptimeSec: Math.floor(process.uptime()),
    users, disabledUsers, devices, online, sessions24, devicesWithPassword: withPw,
    defaultAbPassword: getSetting('default_ab_password', ''),
    serverTime: nowIso(),
  });
});

route('GET', '/api/v1/admin/users', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  const rows = db.prepare(`
    SELECT u.*,
      (SELECT COUNT(*) FROM devices d WHERE d.user_id = u.id) AS device_count,
      (SELECT COUNT(*) FROM devices d WHERE d.user_id = u.id AND d.last_seen >= ?) AS online_count,
      (SELECT MAX(d.last_seen) FROM devices d WHERE d.user_id = u.id) AS last_active
    FROM users u ORDER BY u.created_at
  `).all(Date.now() - ONLINE_TTL_MS);
  ok(res, {
    users: rows.map((u) => ({
      ...serializeUser(u),
      disabled: !!u.disabled,
      createdAt: u.created_at,
      deviceCount: u.device_count,
      onlineCount: u.online_count,
      lastActive: u.last_active ? new Date(u.last_active).toISOString() : null,
    })),
  });
});

route('POST', '/api/v1/admin/users', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  const b = await readJson(req);
  const username = str(b.username, 64).toLowerCase();
  const password = str(b.password, 200);
  if (!/^[a-z0-9._-]{3,64}$/.test(username)) return fail(res, 400, 'BAD_USERNAME', '用户名 3-64 位，仅限字母数字 . _ -');
  if (password.length < 8) return fail(res, 400, 'BAD_PASSWORD', '密码至少 8 位');
  if (db.prepare('SELECT 1 FROM users WHERE username = ?').get(username)) return fail(res, 409, 'USER_EXISTS', '用户名已存在');
  const { hash, salt } = hashPassword(password);
  const id = uid('u');
  db.prepare('INSERT INTO users (id,username,pw_hash,pw_salt,display_name,role,created_at) VALUES (?,?,?,?,?,?,?)')
    .run(id, username, hash, salt, str(b.displayName, 64) || username, b.role === 'admin' ? 'admin' : 'member', nowIso());
  ok(res, { user: serializeUser(db.prepare('SELECT * FROM users WHERE id = ?').get(id)) }, 201);
});

route('PATCH', '/api/v1/admin/users/:id', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  const row = db.prepare('SELECT * FROM users WHERE id = ?').get(req.params.id);
  if (!row) return fail(res, 404, 'NOT_FOUND', '账号不存在');
  const b = await readJson(req);
  // 自己不能把自己降级/停用，避免把唯一的入口锁死
  if (row.id === auth.id && (b.disabled === true || (b.role && b.role !== 'admin'))) {
    return fail(res, 400, 'SELF_LOCK', '不能停用或降级当前登录的管理员账号');
  }
  const displayName = b.displayName === undefined ? row.display_name : str(b.displayName, 64);
  const role = b.role === undefined ? row.role : (b.role === 'admin' ? 'admin' : 'member');
  const disabled = b.disabled === undefined ? row.disabled : (b.disabled ? 1 : 0);
  if (b.password !== undefined) {
    const password = str(b.password, 200);
    if (password.length < 8) return fail(res, 400, 'BAD_PASSWORD', '密码至少 8 位');
    const { hash, salt } = hashPassword(password);
    db.prepare('UPDATE users SET pw_hash = ?, pw_salt = ? WHERE id = ?').run(hash, salt, row.id);
    // 改密后旧 token 作废（含客户端「记住登录」的长效 token）
    db.prepare('DELETE FROM refresh_tokens WHERE user_id = ?').run(row.id);
    db.prepare('DELETE FROM pro_tokens WHERE user_id = ?').run(row.id);
  }
  db.prepare('UPDATE users SET display_name = ?, role = ?, disabled = ? WHERE id = ?')
    .run(displayName, role, disabled, row.id);
  ok(res, { user: serializeUser(db.prepare('SELECT * FROM users WHERE id = ?').get(row.id)) });
});

route('DELETE', '/api/v1/admin/users/:id', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  if (req.params.id === auth.id) return fail(res, 400, 'SELF_DELETE', '不能删除当前登录的账号');
  const row = db.prepare('SELECT * FROM users WHERE id = ?').get(req.params.id);
  if (!row) return fail(res, 404, 'NOT_FOUND', '账号不存在');
  if (row.role === 'admin' && db.prepare("SELECT COUNT(*) AS n FROM users WHERE role = 'admin' AND disabled = 0").get().n <= 1) {
    return fail(res, 400, 'LAST_ADMIN', '这是最后一个可用管理员，不能删除');
  }
  db.prepare('DELETE FROM sessions WHERE user_id = ?').run(row.id);
  db.prepare('DELETE FROM refresh_tokens WHERE user_id = ?').run(row.id);
  db.prepare('DELETE FROM pro_tokens WHERE user_id = ?').run(row.id);
  db.prepare('DELETE FROM users WHERE id = ?').run(row.id);
  ok(res, { deleted: true });
});

route('GET', '/api/v1/admin/devices', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  const rows = db.prepare(`
    SELECT d.*, u.username AS owner_username, u.display_name AS owner_name
    FROM devices d JOIN users u ON u.id = d.user_id
    ORDER BY d.last_seen DESC, d.name
  `).all();
  ok(res, {
    devices: rows.map((r) => ({
      ...serializeDevice(r),
      alias: r.alias,
      uuid: r.uuid,
      tags: r.tags,
      owner: { id: r.user_id, username: r.owner_username, displayName: r.owner_name },
    })),
  });
});

route('PATCH', '/api/v1/admin/devices/:id', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  const row = db.prepare('SELECT * FROM devices WHERE id = ?').get(req.params.id);
  if (!row) return fail(res, 404, 'NOT_FOUND', '设备不存在');
  const b = await readJson(req);
  const alias = b.alias === undefined ? row.alias : str(b.alias, 64);
  const note = b.note === undefined ? row.note : str(b.note, 200);
  const grp = b.group === undefined ? row.grp : str(b.group, 32);
  const allow = b.allowUnattended === undefined ? row.allow_unattended : (b.allowUnattended ? 1 : 0);
  const pw = b.password === undefined ? row.ab_password : str(b.password, 200);
  db.prepare('UPDATE devices SET alias = ?, note = ?, grp = ?, allow_unattended = ?, ab_password = ? WHERE id = ?')
    .run(alias, note, grp, allow, pw, row.id);
  // 只有真正改了地址簿相关的字段才推版本号，避免后台随便点一下就让所有客户端重拉
  const changed =
    alias !== row.alias || note !== row.note || grp !== row.grp || pw !== row.ab_password;
  if (changed) bumpAbVersion(row.user_id);
  const next = db.prepare('SELECT * FROM devices WHERE id = ?').get(row.id);
  ok(res, { device: { ...serializeDevice(next), alias: next.alias } });
});

route('DELETE', '/api/v1/admin/devices/:id', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  const row = db.prepare('SELECT * FROM devices WHERE id = ?').get(req.params.id);
  if (!row) return fail(res, 404, 'NOT_FOUND', '设备不存在');
  db.prepare('DELETE FROM devices WHERE id = ?').run(req.params.id);
  bumpAbVersion(row.user_id);
  ok(res, { deleted: true });
});

route('GET', '/api/v1/admin/sessions', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  const rows = db.prepare(`
    SELECT s.*, u.username AS owner_username
    FROM sessions s LEFT JOIN users u ON u.id = s.user_id
    ORDER BY s.started_at DESC LIMIT 200
  `).all();
  ok(res, {
    sessions: rows.map((r) => ({
      id: r.id,
      owner: r.owner_username || '',
      fromPeer: r.from_peer,
      toPeer: r.to_peer,
      startedAt: new Date(r.started_at).toISOString(),
      endedAt: r.ended_at ? new Date(r.ended_at).toISOString() : null,
      clientName: r.client_name,
      ip: r.ip,
    })),
  });
});

route('GET', '/api/v1/admin/settings', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  ok(res, { defaultAbPassword: getSetting('default_ab_password', '') });
});

route('PATCH', '/api/v1/admin/settings', async (req, res) => {
  const auth = requireAdmin(req, res); if (!auth) return;
  const b = await readJson(req);
  if (b.defaultAbPassword !== undefined) {
    const pw = str(b.defaultAbPassword, 200);
    // 统一密码是下发给所有人的地址簿字段，变了所有人都得重拉
    if (pw !== getSetting('default_ab_password', '')) {
      setSetting('default_ab_password', pw);
      bumpAllAbVersions();
    }
  }
  ok(res, { defaultAbPassword: getSetting('default_ab_password', '') });
});

// ---------------------------------------------------------------- server

// RustDesk 客户端自带的登录框 / 地址簿走 Pro 的 /api/* 契约，挂在这里
installProApi({
  route, db, readJson, str, verifyPassword, signToken, verifyToken, uid, nowIso, clientIp,
  throttled, bumpFail, failCounter, ACCESS_TTL_S, getSetting, ONLINE_TTL_MS, DATA_DIR,
});

const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.js': 'application/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.svg': 'image/svg+xml',
  '.png': 'image/png',
  '.ico': 'image/x-icon',
  '.woff2': 'font/woff2',
};

function serveAdmin(res, pathname) {
  let rel = pathname === '/' ? '/index.html' : pathname.replace(/^\/admin/, '') || '/index.html';
  if (rel === '/' || rel === '') rel = '/index.html';
  // 只允许 admin 目录内的普通文件
  const full = path.join(ADMIN_DIR, path.normalize(rel).replace(/^([/\\])+/, ''));
  if (!full.startsWith(ADMIN_DIR)) return false;
  if (!fs.existsSync(full) || !fs.statSync(full).isFile()) return false;
  const body = fs.readFileSync(full);
  res.writeHead(200, {
    'content-type': MIME[path.extname(full).toLowerCase()] || 'application/octet-stream',
    'content-length': body.length,
    'cache-control': 'no-cache',
  });
  res.end(body);
  return true;
}

const handler = async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host || 'localhost'}`);
  const pathname = url.pathname.replace(/\/+$/, '').replace(/\/{2,}/g, '/') || '/';
  if (req.method === 'OPTIONS') {
    res.writeHead(204, {
      'access-control-allow-origin': '*',
      'access-control-allow-headers': 'content-type,authorization',
      'access-control-allow-methods': 'GET,POST,PATCH,DELETE,OPTIONS',
    });
    return res.end();
  }
  // 管理后台静态页：/admin 与 / 都进控制台（不占用 /api 前缀）
  if (req.method === 'GET' && (pathname === '/' || pathname === '/admin' || pathname.startsWith('/admin/'))) {
    if (serveAdmin(res, pathname)) return;
  }
  for (const r of routes) {
    if (r.method !== req.method) continue;
    const m = r.regex.exec(pathname);
    if (!m) continue;
    req.params = {};
    r.keys.forEach((k, i) => { req.params[k] = decodeURIComponent(m[i + 1]); });
    try {
      await r.handler(req, res);
    } catch (err) {
      if (err.code === 'BAD_JSON' || err.code === 'PAYLOAD_TOO_LARGE') {
        return fail(res, 400, err.code, err.message);
      }
      console.error('[handler]', pathname, err);
      if (!res.headersSent) fail(res, 500, 'INTERNAL', '服务内部错误');
    }
    return;
  }
  fail(res, 404, 'NOT_FOUND', `无此接口: ${req.method} ${pathname}`);
};

const server = http.createServer(handler);

// ---------------------------------------------------------------- cli

const [, , cmd, a1, a2, a3] = process.argv;
if (cmd === 'create-user') {
  if (!a1 || !a2) {
    console.error('用法: node server.mjs create-user <username> <password> [admin|member]');
    process.exit(1);
  }
  if (db.prepare('SELECT 1 FROM users WHERE username = ?').get(a1.toLowerCase())) {
    console.error('用户已存在:', a1); process.exit(1);
  }
  const { hash, salt } = hashPassword(a2);
  db.prepare('INSERT INTO users (id,username,pw_hash,pw_salt,display_name,role,created_at) VALUES (?,?,?,?,?,?,?)')
    .run(uid('u'), a1.toLowerCase(), hash, salt, a1, a3 === 'admin' ? 'admin' : 'member', nowIso());
  console.log('已创建用户:', a1);
  process.exit(0);
} else if (cmd === 'set-password') {
  if (!a1 || !a2) {
    console.error('用法: node server.mjs set-password <username> <new-password>');
    process.exit(1);
  }
  if (a2.length < 8) {
    console.error('密码至少 8 位'); process.exit(1);
  }
  const u = db.prepare('SELECT id FROM users WHERE username = ?').get(a1.toLowerCase());
  if (!u) { console.error('用户不存在:', a1); process.exit(1); }
  const { hash, salt } = hashPassword(a2);
  db.prepare('UPDATE users SET pw_hash = ?, pw_salt = ? WHERE id = ?').run(hash, salt, u.id);
  db.prepare('DELETE FROM refresh_tokens WHERE user_id = ?').run(u.id);
  db.prepare('DELETE FROM pro_tokens WHERE user_id = ?').run(u.id);
  console.log('已重置密码并吊销该账号所有 refresh token:', a1);
  process.exit(0);
} else if (cmd === 'list-users') {
  const rows = db.prepare('SELECT username, display_name, role, disabled, created_at FROM users ORDER BY created_at').all();
  if (!rows.length) console.log('（无用户）');
  else console.table(rows);
  process.exit(0);
} else {
  server.listen(PORT, HOST, () => {
    console.log(`lanrc account service v0.1.0  http://${HOST}:${PORT}`);
    console.log(`db: ${DB_PATH}`);
  });

  // RustDesk 客户端在「api-server 留空」时，会把 API 地址推导为「ID 服务器端口 - 2」，
  // 即 21116 - 2 = 21114（src/common.rs:get_api_server_）。同时监听这个端口，
  // 客户端就不需要填任何 API 配置，登录框直接可用。设 PRO_PORT=0 可关掉。
  const PRO_PORT = Number(process.env.PRO_PORT ?? 21114);
  if (PRO_PORT && PRO_PORT !== PORT) {
    http.createServer(handler).listen(PRO_PORT, HOST, () => {
      console.log(`pro-api 兼容层  http://${HOST}:${PRO_PORT}/api  （客户端免配置入口）`);
    }).on('error', (e) => {
      console.error(`[pro-api] ${PRO_PORT} 监听失败：${e.message}（可设 PRO_PORT=0 关闭）`);
    });
  }
}
