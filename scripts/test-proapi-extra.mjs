// 针对本次改动的补充校验：别名/主机名分离下发 + 设备删除接口。
// 独立实例（临时库、端口 5298），不动线上数据。
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.dirname(fileURLToPath(import.meta.url));
const SERVER_DIR = path.join(ROOT, '..', 'account-server');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'lanrc-extra-'));
const PORT = 5298;
const BASE = `http://127.0.0.1:${PORT}`;

let pass = 0, failed = 0;
const check = (name, cond, extra = '') => {
  if (cond) { pass++; console.log(`  ok   ${name}`); }
  else { failed++; console.log(`  FAIL ${name} ${extra}`); }
};

const child = spawn(process.execPath, [path.join(SERVER_DIR, 'server.mjs')], {
  // ALLOW_REGISTER=1：注册接口默认关闭，测试里显式打开才能造测试账号
  env: { ...process.env, PORT: String(PORT), DATA_DIR: tmp, HOST: '127.0.0.1', PRO_PORT: '0', ALLOW_REGISTER: '1' },
  stdio: ['ignore', 'pipe', 'pipe'],
});

const api = async (method, p, body, token) => {
  const res = await fetch(BASE + p, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  return { status: res.status, json: await res.json().catch(() => ({})) };
};

try {
  for (let i = 0; i < 60; i++) {
    try { const r = await fetch(`${BASE}/api/v1/health`); if (r.ok) break; } catch {}
    await new Promise((r) => setTimeout(r, 150));
  }
  let r = await api('POST', '/api/v1/auth/register', { username: 'user1', password: 'Passw0rd!', displayName: 'U1' });
  r = await api('POST', '/api/v1/auth/login', { username: 'user1', password: 'Passw0rd!' });
  const v1Token = r.json.data && r.json.data.token;
  if (!v1Token) console.log('v1 login 响应: ' + JSON.stringify(r.json));
  const peerId = '123456789';
  r = await api('POST', '/api/v1/devices/report', { peerId, name: 'pc-office', os: 'windows' }, v1Token);
  check('设备上报成功', r.status === 201 || r.status === 200, JSON.stringify(r.json));

  r = await api('POST', '/api/login', { username: 'user1', password: 'Passw0rd!', type: 'account', id: peerId, uuid: 'u' });
  const token = r.json.access_token;
  check('Pro 登录', !!token, JSON.stringify(r.json));

  // 先写一个别名
  r = await api('GET', '/api/ab', null, token);
  const ab = JSON.parse(r.json.data);
  const p0 = ab.peers.find((p) => p.id === peerId);
  check('ab peer 有 hostname', p0 && p0.hostname === 'pc-office', JSON.stringify(p0));
  check('ab peer 未改名时 alias 回落到主机名', p0 && p0.alias === 'pc-office', JSON.stringify(p0));
  p0.alias = '办公室主机';
  r = await api('POST', '/api/ab', { data: JSON.stringify(ab) }, token);
  check('ab 回写成功', r.status === 200, JSON.stringify(r.json));

  // /api/peers 应把 主机名 和 别名 分开下发
  r = await api('GET', '/api/peers', null, token);
  const peer = r.json.data.find((x) => x.id === peerId);
  check('peers 有设备', !!peer, JSON.stringify(r.json));
  check('peers 下发真实主机名', peer && peer.info.device_name === 'pc-office', JSON.stringify(peer && peer.info));
  check('peers 单独下发别名', peer && peer.info.alias === '办公室主机', JSON.stringify(peer && peer.info));

  // 改名后主机名不受影响
  r = await api('GET', '/api/ab', null, token);
  const ab2 = JSON.parse(r.json.data);
  const p1 = ab2.peers.find((p) => p.id === peerId);
  check('ab 别名生效', p1 && p1.alias === '办公室主机', JSON.stringify(p1));
  check('ab 主机名未被别名覆盖', p1 && p1.hostname === 'pc-office', JSON.stringify(p1));

  // 删除设备
  r = await api('DELETE', `/api/peers/${peerId}`, null, token);
  check('删除设备 200', r.status === 200, JSON.stringify(r.json));
  r = await api('GET', '/api/peers', null, token);
  check('删除后设备列表为空', r.json.total === 0, JSON.stringify(r.json));
  r = await api('GET', '/api/ab', null, token);
  check('删除后地址簿为空', JSON.parse(r.json.data).peers.length === 0, r.json.data);
  r = await api('DELETE', `/api/peers/${peerId}`, null, token);
  check('重复删除返回 404', r.status === 404, String(r.status));
  r = await api('DELETE', '/api/peers/abc', null, token);
  check('非法 ID 返回 400', r.status === 400, String(r.status));
  r = await api('DELETE', `/api/peers/${peerId}`, null, null);
  check('无 token 删除被拒 401', r.status === 401, String(r.status));
  // 界面偏好跟着账号走：换机/重装后能恢复
  r = await api('POST', '/api/prefs', { data: { 'peer-card-ui-type': '2', 'evil-key': 'x' } }, token);
  check('prefs 保存 200', r.status === 200, JSON.stringify(r.json));
  check('prefs 只接受白名单键', r.json && r.json.updated === 1, JSON.stringify(r.json));
  r = await api('GET', '/api/prefs', null, token);
  check('prefs 读回视图类型', r.json && r.json['peer-card-ui-type'] === '2', JSON.stringify(r.json));
  check('prefs 未写入非白名单键', !('evil-key' in (r.json || {})), JSON.stringify(r.json));
  r = await api('POST', '/api/prefs', { data: { 'peer-card-ui-type': '0' } }, token);
  r = await api('GET', '/api/prefs', null, token);
  check('prefs 覆盖旧值', r.json && r.json['peer-card-ui-type'] === '0', JSON.stringify(r.json));
  r = await api('GET', '/api/prefs', null, null);
  check('prefs 无 token 被拒 401', r.status === 401, String(r.status));

} catch (e) {
  failed++;
  console.log('  FAIL 异常 ' + e.stack);
} finally {
  child.kill();
  fs.rmSync(tmp, { recursive: true, force: true });
  console.log(`结果: ${pass} 通过, ${failed} 失败`);
  process.exit(failed ? 1 : 0);
}
