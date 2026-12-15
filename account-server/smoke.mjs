// End-to-end smoke test for the account service. Run: node smoke.mjs
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.dirname(fileURLToPath(import.meta.url));
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'lanrc-test-'));
const PORT = 5299;
const BASE = `http://127.0.0.1:${PORT}`;

let pass = 0, failed = 0;
const check = (name, cond, extra = '') => {
  if (cond) { pass++; console.log(`  ok   ${name}`); }
  else { failed++; console.log(`  FAIL ${name} ${extra}`); }
};

const child = spawn(process.execPath, [path.join(ROOT, 'server.mjs')], {
  // 注册接口默认关闭，测试里要显式打开
  env: { ...process.env, PORT: String(PORT), DATA_DIR: tmp, HOST: '127.0.0.1', PRO_PORT: '0', ALLOW_REGISTER: '1' },
  stdio: ['ignore', 'pipe', 'pipe'],
});
child.stderr.on('data', (d) => { const s = String(d); if (!s.includes('ExperimentalWarning') && !s.includes('trace-warnings')) process.stderr.write('[srv] ' + s); });

async function waitReady() {
  for (let i = 0; i < 60; i++) {
    try { const r = await fetch(`${BASE}/api/v1/health`); if (r.ok) return true; } catch {}
    await new Promise((r) => setTimeout(r, 150));
  }
  return false;
}

const api = async (method, p, body, token) => {
  const res = await fetch(BASE + p, {
    method,
    headers: {
      'content-type': 'application/json',
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
  });
  const json = await res.json().catch(() => ({}));
  return { status: res.status, json };
};

try {
  check('服务启动', await waitReady());

  let r = await api('GET', '/api/v1/health');
  check('health 返回 0 个用户', r.json.data.users === 0, JSON.stringify(r.json));

  r = await api('POST', '/api/v1/auth/register', { username: 'zhang.wei', password: 'Passw0rd!', displayName: '张伟' });
  check('注册成功', r.status === 201 && r.json.data.user.username === 'zhang.wei');
  check('首个用户是 admin', r.json.data.user.role === 'admin', r.json.data.user?.role);

  r = await api('POST', '/api/v1/auth/register', { username: 'zhang.wei', password: 'Passw0rd!' });
  check('重复用户名被拒 (409)', r.status === 409, String(r.status));

  r = await api('POST', '/api/v1/auth/register', { username: 'ab', password: 'Passw0rd!' });
  check('用户名过短被拒 (400)', r.status === 400, String(r.status));

  r = await api('POST', '/api/v1/auth/register', { username: 'li.na', password: '123' });
  check('弱密码被拒 (400)', r.status === 400, String(r.status));

  r = await api('POST', '/api/v1/auth/login', { username: 'zhang.wei', password: 'wrong-pass' });
  check('错误密码登录被拒 (401)', r.status === 401, String(r.status));

  r = await api('POST', '/api/v1/auth/login', { username: 'zhang.wei', password: 'Passw0rd!' });
  check('正确密码登录成功', r.status === 200 && !!r.json.data.token);
  const token = r.json.data.token;
  const refreshToken = r.json.data.refreshToken;

  r = await api('GET', '/api/v1/devices');
  check('无 token 被拒 (401)', r.status === 401, String(r.status));

  r = await api('POST', '/api/v1/devices/report', { peerId: 'abc', name: 'x' }, token);
  check('非法 peerId 被拒 (400)', r.status === 400, String(r.status));

  r = await api('POST', '/api/v1/devices/report', { peerId: '168623451', name: '研发-T480', os: 'windows', roles: ['host'] }, token);
  check('被控端登记成功', r.status === 201 && r.json.data.device.peerId === '168623451');
  const deviceId = r.json.data.device.id;

  r = await api('POST', '/api/v1/devices/report', { peerId: '168623451', name: '研发-T480', os: 'windows' }, token);
  check('重复上报做 upsert 不新增', r.status === 200 && r.json.data.device.id === deviceId, JSON.stringify(r.json));

  r = await api('POST', '/api/v1/devices/report', { peerId: '902311547', name: '财务-台式机', os: 'windows' }, token);
  const device2 = r.json.data.device;

  r = await api('GET', '/api/v1/devices', null, token);
  check('设备列表 2 台', r.json.data.devices.length === 2, String(r.json.data.devices?.length));
  check('刚上报的设备在线', r.json.data.devices.every((d) => d.online === true));
  check('默认允许无人值守', r.json.data.devices.every((d) => d.allowUnattended === true));

  r = await api('POST', `/api/v1/devices/${deviceId}/heartbeat`, null, token);
  check('心跳成功', r.status === 200 && r.json.data.online === true);

  r = await api('PATCH', `/api/v1/devices/${deviceId}`, { name: '研发-T480(改)', group: '研发部', allowUnattended: false }, token);
  check('改名/分组生效', r.json.data.device.name === '研发-T480(改)' && r.json.data.device.group === '研发部');
  check('可关闭无人值守', r.json.data.device.allowUnattended === false);

  r = await api('POST', '/api/v1/sessions', { fromPeerId: '555000111', toPeerId: '168623451', clientName: '家用-笔记本' }, token);
  check('创建会话成功', r.status === 201 && !!r.json.data.sessionId);
  const sessionId = r.json.data.sessionId;

  r = await api('POST', '/api/v1/sessions', { toPeerId: '000000000' }, token);
  check('连非本账号设备被拒 (404)', r.status === 404, String(r.status));

  r = await api('POST', `/api/v1/sessions/${sessionId}/end`, null, token);
  check('结束会话成功', r.status === 200);

  r = await api('GET', '/api/v1/sessions', null, token);
  check('审计记录 1 条且已结束', r.json.data.sessions.length === 1 && r.json.data.sessions[0].endedAt);

  r = await api('POST', '/api/v1/auth/refresh', { refreshToken });
  check('refresh 换到新 token', r.status === 200 && !!r.json.data.token);

  r = await api('POST', '/api/v1/auth/login', { username: 'li.na', password: 'Passw0rd!' });
  check('未注册用户登录被拒 (401)', r.status === 401, String(r.status));

  r = await api('POST', '/api/v1/auth/login', { username: 'zhang.wei', password: 'Passw0rd!' });
  const tokenB = r.json.data.token;
  r = await api('GET', '/api/v1/devices', null, tokenB);
  check('同账号再次登录仍可见设备', r.json.data.devices.length === 2);
  r = await api('POST', '/api/v1/devices/report', { peerId: '777888999', name: '第二主控端' }, tokenB);
  check('同账号第二端可独立登记', r.status === 201);
  r = await api('GET', '/api/v1/devices', null, token);
  check('多端共享同一设备列表', r.json.data.devices.length === 3, String(r.json.data.devices.length));

  r = await api('DELETE', `/api/v1/devices/${device2.id}`, null, token);
  check('删除设备成功', r.status === 200);
  r = await api('GET', '/api/v1/devices', null, token);
  check('删除后剩余 2 台', r.json.data.devices.length === 2, String(r.json.data.devices.length));

  // ---------------------------------------------------------------- Pro API 兼容层
  // 客户端自带的登录框与地址簿走这几个端点，形状必须和它一致，否则界面会报错

  r = await api('POST', '/api/login', { username: 'zhang.wei', password: 'wrong-pass', type: 'account' });
  check('Pro 登录：错密码 401 且带 error 字段', r.status === 401 && typeof r.json.error === 'string', JSON.stringify(r.json));

  r = await api('POST', '/api/login', { username: 'zhang.wei', password: 'Passw0rd!', type: 'sms_code' });
  check('Pro 登录：不支持的登录方式 400', r.status === 400 && /不支持/.test(r.json.error || ''));

  r = await api('POST', '/api/login', {
    username: 'zhang.wei', password: 'Passw0rd!', type: 'account',
    id: '478840287', uuid: 'b07e20e0-51ab-4c5e-9591-092bed123456',
    deviceInfo: { os: 'windows', type: 'client', name: '研发-T480' },
  });
  check('Pro 登录成功', r.status === 200 && r.json.type === 'access_token' && !!r.json.access_token, JSON.stringify(r.json).slice(0, 200));
  check('Pro 登录返回 user.name', r.json.user?.name === 'zhang.wei');
  check('Pro 登录 user.status 合法', r.json.user?.status === 1);
  const proToken = r.json.access_token;

  r = await api('POST', '/api/currentUser', { id: '478840287', uuid: 'x' }, proToken);
  check('currentUser 返回当前账号', r.status === 200 && r.json.name === 'zhang.wei');

  r = await api('POST', '/api/currentUser', { id: '478840287' });
  check('currentUser 无 token 被拒 401', r.status === 401 && !!r.json.error);

  r = await api('GET', '/api/login-options');
  check('login-options 返回数组', r.status === 200 && Array.isArray(r.json));

  r = await api('GET', '/api/peers?current=1&pageSize=100&accessible=&status=1', null, proToken);
  check('peers 返回 total/data 结构', r.status === 200 && typeof r.json.total === 'number' && Array.isArray(r.json.data));
  const loginPeer = (r.json.data || []).find((p) => p.id === '478840287');
  check('登录时上报的设备进了设备列表', !!loginPeer, JSON.stringify(r.json.data).slice(0, 200));
  check('设备名来自登录上报的 hostname', loginPeer?.info?.device_name === '研发-T480');
  check('设备平台映射为 Windows', loginPeer?.info?.os === 'windows');

  r = await api('GET', '/api/users?current=1&pageSize=100&accessible=&status=1', null, proToken);
  check('users 返回当前账号', r.status === 200 && r.json.total === 1 && r.json.data[0].name === 'zhang.wei');

  r = await api('GET', '/api/device-group/accessible', null, proToken);
  check('设备分组接口可用', r.status === 200 && typeof r.json.total === 'number');

  r = await api('POST', '/api/ab/personal', {}, proToken);
  check('ab/personal 返回 404（触发客户端 legacy 地址簿）', r.status === 404, String(r.status));

  r = await api('GET', '/api/ab', null, proToken);
  check('ab 返回 data 字符串 + licensed_devices', r.status === 200 && typeof r.json.data === 'string' && r.json.licensed_devices > 0);
  let ab = {};
  try { ab = JSON.parse(r.json.data); } catch {}
  check('ab 内层是 {tags, peers, tag_colors}', Array.isArray(ab.tags) && Array.isArray(ab.peers) && typeof ab.tag_colors === 'string');
  check('ab 里有刚登录的设备', ab.peers?.some((p) => p.id === '478840287'));
  const abPeer = ab.peers?.find((p) => p.id === '478840287');
  check('ab peer 字段齐全', !!abPeer && abPeer.platform === 'Windows' && abPeer.hostname === '研发-T480' && abPeer.forceAlwaysRelay === 'false');

  // 客户端改别名 → pushAb 回写 → 再拉取应看到新别名
  ab.peers[0].alias = '张伟的T480';
  ab.peers[0].tags = ['研发部'];
  r = await api('POST', '/api/ab', { data: JSON.stringify(ab) }, proToken);
  check('ab 回写成功', r.status === 200);
  r = await api('GET', '/api/ab', null, proToken);
  ab = JSON.parse(r.json.data);
  const renamed = ab.peers.find((p) => p.id === '478840287');
  check('别名已持久化', renamed?.alias === '张伟的T480', renamed?.alias);
  check('标签已持久化', Array.isArray(renamed?.tags) && renamed.tags.includes('研发部'));

  // 再登录一次（客户端每次启动都登）不能把用户起的名覆盖成 hostname
  r = await api('POST', '/api/login', {
    username: 'zhang.wei', password: 'Passw0rd!', type: 'account',
    id: '478840287', uuid: 'u-a1',
    deviceInfo: { os: 'windows', name: '研发-T480' },
  });
  const reloginToken = r.json.access_token;
  r = await api('GET', '/api/ab', null, reloginToken);
  ab = JSON.parse(r.json.data);
  const afterRelogin = ab.peers.find((p) => p.id === '478840287');
  check('重新登录后别名仍在（不被 hostname 冲掉）', afterRelogin?.alias === '张伟的T480', afterRelogin?.alias);
  check('重新登录后 hostname 仍保留', afterRelogin?.hostname === '研发-T480', afterRelogin?.hostname);

  // 客户端手动添加一台设备 → 回写后应进设备列表
  ab.peers.push({ id: '999888777', alias: '机房服务器', hostname: '', platform: 'Windows', tags: [] });
  r = await api('POST', '/api/ab', { data: JSON.stringify(ab) }, proToken);
  check('添加新设备回写成功', r.status === 200);
  r = await api('GET', '/api/peers?current=1&pageSize=100', null, proToken);
  check('新添加的设备出现在设备列表', (r.json.data || []).some((p) => p.id === '999888777'));

  r = await api('POST', '/api/audit', { id: '478840287', peer_id: '478840287', to_peer: '999888777', action: 'connect' }, proToken);
  check('audit 写入不报错', r.status === 200);

  // 账号隔离：另一个账号看不到上面的设备
  await api('POST', '/api/v1/auth/register', { username: 'iso.user', password: 'Passw0rd!' });
  r = await api('POST', '/api/login', { username: 'iso.user', password: 'Passw0rd!', type: 'account', id: '111222333', deviceInfo: { os: 'windows', name: '别人的机器' } });
  const isoToken = r.json.access_token;
  check('第二个账号也能登录', r.status === 200 && !!isoToken);
  r = await api('GET', '/api/peers?current=1&pageSize=100', null, isoToken);
  check('账号隔离：只看到自己的 1 台', r.json.total === 1 && r.json.data[0].id === '111222333', JSON.stringify(r.json.total));

  r = await api('GET', '/api/v1/nope');
  check('未知接口返回 404 JSON', r.status === 404 && r.json.ok === false);
} catch (err) {
  failed++;
  console.error('测试异常:', err);
} finally {
  child.kill();
  await new Promise((r) => setTimeout(r, 200));
  fs.rmSync(tmp, { recursive: true, force: true });
  console.log(`\n结果: ${pass} 通过, ${failed} 失败`);
  process.exit(failed ? 1 : 0);
}
