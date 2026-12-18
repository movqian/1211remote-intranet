// OTA 升级端点校验：/api/ota/publish、/api/ota/latest、/api/ota/download/:id、
// /api/ota/report、/api/ota/releases、/api/ota/status、/api/heartbeat 的 otaVersion。
// 独立实例（临时库 + 临时 OTA 目录、端口 5298），不动线上数据。
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const ROOT = path.dirname(fileURLToPath(import.meta.url));
const SERVER_DIR = path.join(ROOT, '..', 'account-server');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'lanrc-ota-'));
const PORT = 5298;
const BASE = `http://127.0.0.1:${PORT}`;
const dbPath = path.join(tmp, 'lanrc.db');

let pass = 0, failed = 0;
const check = (name, cond, extra = '') => {
  if (cond) { pass++; console.log(`  ok   ${name}`); }
  else { failed++; console.log(`  FAIL ${name} ${extra}`); }
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');

const child = spawn(process.execPath, [path.join(SERVER_DIR, 'server.mjs')], {
  env: {
    ...process.env,
    PORT: String(PORT), DATA_DIR: tmp, HOST: '127.0.0.1', PRO_PORT: '0', ALLOW_REGISTER: '1',
  },
  stdio: ['ignore', 'pipe', 'pipe'],
});

const api = async (method, p, body, token, raw = false) => {
  const headers = {};
  if (raw) headers['content-type'] = 'application/zip';
  else headers['content-type'] = 'application/json';
  if (token) headers.authorization = `Bearer ${token}`;
  const res = await fetch(BASE + p, {
    method,
    headers,
    body: body === undefined || body === null ? undefined : (raw ? body : JSON.stringify(body)),
  });
  const ct = res.headers.get('content-type') || '';
  if (ct.includes('json')) return { status: res.status, json: await res.json().catch(() => ({})) };
  return { status: res.status, buf: Buffer.from(await res.arrayBuffer()), headers: res.headers };
};

// 造一个「像样」的升级包：zip 魔数 + 目录里出现 1211Remote.exe + 撑到 100KB 以上
const makePkg = (fill = 0x41, kb = 130) => Buffer.concat([
  Buffer.from([0x50, 0x4b, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00]),
  Buffer.from('1211Remote.exe'),
  Buffer.alloc(kb * 1024, fill),
]);

const PEER = '555555555';

try {
  for (let i = 0; i < 60; i++) {
    try { const r = await fetch(`${BASE}/api/v1/health`); if (r.ok) break; } catch {}
    await sleep(150);
  }

  // member 账号 + Pro token
  let r = await api('POST', '/api/v1/auth/register', { username: 'member1', password: 'Passw0rd!', displayName: 'M1' });
  check('注册 member 账号', r.status === 201, JSON.stringify(r.json));
  // 首个注册的账号服务会置为 admin，这里显式降回 member 再测权限
  {
    const d0 = new DatabaseSync(dbPath);
    d0.prepare("UPDATE users SET role = 'member' WHERE username = 'member1'").run();
    d0.close();
  }
  r = await api('POST', '/api/login', { username: 'member1', password: 'Passw0rd!', type: 'account', id: PEER, uuid: 'u1', deviceInfo: { name: 'pc1', os: 'windows' } });
  const memberPro = r.json.access_token;
  check('member Pro 登录', !!memberPro, JSON.stringify(r.json));
  r = await api('POST', '/api/v1/auth/login', { username: 'member1', password: 'Passw0rd!' });
  const memberV1 = r.json && r.json.data ? r.json.data.token : '';
  check('member v1 登录', !!memberV1, JSON.stringify(r.json));

  // 造管理员账号（直接改库里的 role，等价于 create-user admin）
  r = await api('POST', '/api/v1/auth/register', { username: 'admin1', password: 'Passw0rd!', displayName: 'A1' });
  const db = new DatabaseSync(dbPath);
  db.prepare("UPDATE users SET role = 'admin' WHERE username = 'admin1'").run();
  db.close();
  r = await api('POST', '/api/v1/auth/login', { username: 'admin1', password: 'Passw0rd!' });
  const adminV1 = r.json && r.json.data ? r.json.data.token : '';
  check('admin v1 登录', !!adminV1, JSON.stringify(r.json));
  r = await api('POST', '/api/login', { username: 'admin1', password: 'Passw0rd!', type: 'account', id: '666666666', uuid: 'u6' });
  const adminPro = r.json.access_token;
  check('admin Pro 登录', !!adminPro, JSON.stringify(r.json));

  // 初始：没有版本
  r = await api('POST', '/api/heartbeat', { id: PEER }, memberPro);
  check('心跳 200 且 otaVersion 为空', r.status === 200 && r.json.otaVersion === '', JSON.stringify(r.json));
  r = await api('GET', '/api/ota/latest?version=1.5.5', null, memberPro);
  check('无版本时 latest.hasUpdate=false', r.status === 200 && r.json.hasUpdate === false, JSON.stringify(r.json));

  // 鉴权/参数校验
  r = await api('POST', '/api/ota/publish?version=1.5.6', makePkg(), null, true);
  check('发布无 token 401', r.status === 401, String(r.status));
  r = await api('POST', '/api/ota/publish?version=1.5.6', makePkg(), memberPro, true);
  check('member 发布 403', r.status === 403, String(r.status));
  r = await api('POST', '/api/ota/publish?version=abc', makePkg(), adminV1, true);
  check('非法版本号 400', r.status === 400, JSON.stringify(r.json));
  r = await api('POST', '/api/ota/publish?version=1.5.6', Buffer.from('not a zip at all'), adminV1, true);
  check('非 zip 内容 400', r.status === 400, JSON.stringify(r.json));
  r = await api('POST', '/api/ota/publish?version=1.5.6', Buffer.concat([Buffer.from([0x50, 0x4b, 0x03, 0x04]), Buffer.alloc(140 * 1024, 1)]), adminV1, true);
  check('zip 里没有 1211Remote.exe 400', r.status === 400, JSON.stringify(r.json));

  // 发布 1.5.6（v1 管理员 token 也能用）
  const pkg1 = makePkg(0x41);
  r = await api('POST', `/api/ota/publish?version=1.5.6&notes=${encodeURIComponent('修复若干问题')}&force=1`, pkg1, adminV1, true);
  check('发布 1.5.6 成功', r.status === 200 && r.json.version === '1.5.6', JSON.stringify(r.json));
  check('返回 sha256/size 与内容一致', r.json.sha256 === sha256(pkg1) && r.json.size === pkg1.length, JSON.stringify(r.json));
  const rel1 = r.json.id;

  // 心跳下发 otaVersion
  r = await api('POST', '/api/heartbeat', { id: PEER }, memberPro);
  check('心跳 otaVersion=1.5.6', r.json.otaVersion === '1.5.6', JSON.stringify(r.json));
  r = await api('POST', '/api/heartbeat', { id: '777777777' }, memberPro);
  check('新设备分支心跳也带 otaVersion', r.json.created === true && r.json.otaVersion === '1.5.6', JSON.stringify(r.json));

  // 检查更新
  r = await api('GET', '/api/ota/latest?version=1.5.5', null, memberPro);
  check('1.5.5 看到更新', r.json.hasUpdate === true && r.json.latest.version === '1.5.6', JSON.stringify(r.json));
  check('latest 带下载地址/校验值/说明/force', r.json.latest.download === `/api/ota/download/${rel1}`
    && r.json.latest.sha256 === sha256(pkg1) && r.json.latest.notes === '修复若干问题' && r.json.latest.force === true, JSON.stringify(r.json.latest));
  r = await api('GET', '/api/ota/latest?version=1.5.6', null, memberPro);
  check('同版本不提示更新', r.json.hasUpdate === false, JSON.stringify(r.json));
  r = await api('GET', '/api/ota/latest?version=1.5.7', null, memberPro);
  check('更新版本不提示更新', r.json.hasUpdate === false, JSON.stringify(r.json));
  r = await api('GET', '/api/ota/latest?version=1.5.6', null, null);
  check('latest 无 token 401', r.status === 401, String(r.status));

  // 下载
  r = await api('GET', `/api/ota/download/${rel1}`, undefined, memberPro);
  check('下载 200 且字节一致', r.status === 200 && r.buf && r.buf.equals(pkg1), `status=${r.status} len=${r.buf ? r.buf.length : 0}`);
  check('下载带 zip content-type', (r.headers.get('content-type') || '').includes('application/zip'), r.headers.get('content-type'));
  r = await api('GET', `/api/ota/download/${rel1}`, undefined, adminV1);
  check('管理后台 token 也能下载', r.status === 200 && r.buf && r.buf.equals(pkg1), String(r.status));
  r = await api('GET', `/api/ota/download/${rel1}`, undefined, null);
  check('下载无 token 401', r.status === 401, String(r.status));
  r = await api('GET', '/api/ota/download/ota_nope', undefined, memberPro);
  check('下载不存在的版本 404', r.status === 404, String(r.status));

  // 版本号按数字比较：1.5.10 > 1.5.9
  r = await api('POST', '/api/ota/publish?version=1.5.9', makePkg(0x42), adminPro, true);
  check('发布 1.5.9 成功（Pro admin token）', r.status === 200 && r.json.version === '1.5.9', JSON.stringify(r.json));
  const rel9 = r.json.id;
  r = await api('GET', '/api/ota/latest?version=1.5.10', null, memberPro);
  check('1.5.10 认为 1.5.9 是旧版', r.json.hasUpdate === false, JSON.stringify(r.json));
  r = await api('GET', '/api/ota/latest?version=1.5.8', null, memberPro);
  check('1.5.8 看到 1.5.9', r.json.hasUpdate === true && r.json.latest.version === '1.5.9', JSON.stringify(r.json));
  r = await api('POST', '/api/ota/publish?version=1.5.10', makePkg(0x43), adminPro, true);
  check('发布 1.5.10 成功', r.status === 200 && r.json.version === '1.5.10', JSON.stringify(r.json));
  const rel10 = r.json.id;
  r = await api('GET', '/api/ota/latest?version=1.5.9', null, memberPro);
  check('1.5.9 看到 1.5.10（数字比较）', r.json.hasUpdate === true && r.json.latest.version === '1.5.10', JSON.stringify(r.json));

  // 版本列表：只有最新一个 active
  r = await api('GET', '/api/ota/releases', null, memberPro);
  const rels = r.json.data || [];
  check('列表含 3 个版本', rels.length === 3, JSON.stringify(rels.map((x) => x.version)));
  check('只有 1.5.10 active', rels.filter((x) => x.active).map((x) => x.version).join(',') === '1.5.10', JSON.stringify(rels.map((x) => [x.version, x.active])));

  // 上报升级状态
  r = await api('POST', '/api/ota/report', { peerId: PEER, version: '1.5.9', targetVersion: '1.5.10', status: 'applying', message: '正在替换文件' }, memberPro);
  check('上报状态 200', r.status === 200 && r.json.ok === true, JSON.stringify(r.json));
  r = await api('POST', '/api/ota/report', { peerId: 'bad', status: 'failed' }, memberPro);
  check('上报非法 peerId 400', r.status === 400, String(r.status));
  r = await api('POST', '/api/ota/report', { peerId: PEER, status: 'failed' }, null);
  check('上报无 token 401', r.status === 401, String(r.status));
  r = await api('POST', '/api/ota/report', { peerId: PEER, version: '1.5.10', targetVersion: '1.5.10', status: 'success', message: 'ok' }, memberPro);
  check('上报成功覆盖旧状态', r.status === 200, JSON.stringify(r.json));
  r = await api('GET', '/api/ota/status', null, memberV1);
  check('member 查升级状态 403', r.status === 403, String(r.status));
  r = await api('GET', '/api/ota/status', null, adminV1);
  const st = (r.json.data || [])[0];
  check('状态表里是 success 且带设备名', st && st.peerId === PEER && st.status === 'success' && st.targetVersion === '1.5.10' && st.name === 'pc1', JSON.stringify(r.json));

  // 删除版本
  r = await api('DELETE', `/api/ota/releases/${rel10}`, undefined, memberPro);
  check('member 删除 403', r.status === 403, String(r.status));
  r = await api('DELETE', `/api/ota/releases/${rel10}`, undefined, adminV1);
  check('管理员删除 1.5.10 成功', r.status === 200, JSON.stringify(r.json));
  r = await api('GET', `/api/ota/download/${rel10}`, undefined, memberPro);
  check('删除后下载 404', r.status === 404, String(r.status));
  r = await api('GET', '/api/ota/latest?version=1.5.5', null, memberPro);
  check('删除最新版后没有可推版本', r.json.hasUpdate === false, JSON.stringify(r.json));
  r = await api('POST', '/api/heartbeat', { id: PEER }, memberPro);
  check('删除后心跳 otaVersion 为空', r.json.otaVersion === '', JSON.stringify(r.json));
} catch (e) {
  failed++;
  console.log('  FAIL 异常 ' + e.stack);
} finally {
  child.kill();
  fs.rmSync(tmp, { recursive: true, force: true });
  console.log(`结果: ${pass} 通过, ${failed} 失败`);
  process.exit(failed ? 1 : 0);
}
