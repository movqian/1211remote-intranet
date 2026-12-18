// 「正在远程」状态上报/下发校验：/api/remote/heartbeat、/api/remote/end、
// /api/heartbeat 的 remotePeers、/api/peers 与 /api/ab 的 remote 字段、TTL 过期、退出清理。
// 独立实例（临时库、端口 5297），不动线上数据。用 REMOTE_ACTIVE_TTL_MS 把 TTL 缩短到 2s 测过期。
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = path.dirname(fileURLToPath(import.meta.url));
const SERVER_DIR = path.join(ROOT, '..', 'account-server');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'lanrc-remote-'));
const PORT = 5297;
const BASE = `http://127.0.0.1:${PORT}`;
const TTL_MS = 2000;

let pass = 0, failed = 0;
const check = (name, cond, extra = '') => {
  if (cond) { pass++; console.log(`  ok   ${name}`); }
  else { failed++; console.log(`  FAIL ${name} ${extra}`); }
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const child = spawn(process.execPath, [path.join(SERVER_DIR, 'server.mjs')], {
  env: {
    ...process.env,
    PORT: String(PORT), DATA_DIR: tmp, HOST: '127.0.0.1', PRO_PORT: '0',
    ALLOW_REGISTER: '1', REMOTE_ACTIVE_TTL_MS: String(TTL_MS),
  },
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

const CTRL = '111111111';
const TARGET = '222222222';
const OTHER = '333333333';

try {
  for (let i = 0; i < 60; i++) {
    try { const r = await fetch(`${BASE}/api/v1/health`); if (r.ok) break; } catch {}
    await sleep(150);
  }

  // 造账号 + Pro 登录（登录时带 id 会自动登记设备）
  let r = await api('POST', '/api/v1/auth/register', { username: 'user1', password: 'Passw0rd!', displayName: 'U1' });
  check('注册账号', r.status === 201, JSON.stringify(r.json));
  r = await api('POST', '/api/login', { username: 'user1', password: 'Passw0rd!', type: 'account', id: CTRL, uuid: 'u1', deviceInfo: { name: 'ctrl-pc', os: 'windows' } });
  const token = r.json.access_token;
  check('Pro 登录（控制端）', !!token, JSON.stringify(r.json));
  r = await api('POST', '/api/login', { username: 'user1', password: 'Passw0rd!', type: 'account', id: TARGET, uuid: 'u2', deviceInfo: { name: 'target-pc', os: 'windows' } });
  check('Pro 登录（被控端）', !!r.json.access_token, JSON.stringify(r.json));
  // 同账号再加一台设备，确认只有被远程的那台被标
  r = await api('POST', '/api/login', { username: 'user1', password: 'Passw0rd!', type: 'account', id: OTHER, uuid: 'u3', deviceInfo: { name: 'other-pc', os: 'windows' } });
  check('Pro 登录（其它设备）', !!r.json.access_token, JSON.stringify(r.json));

  // 初始：没有任何人正在远程
  r = await api('POST', '/api/heartbeat', { id: CTRL }, token);
  check('心跳 200', r.status === 200, JSON.stringify(r.json));
  check('心跳带回空 remotePeers', Array.isArray(r.json.remotePeers) && r.json.remotePeers.length === 0, JSON.stringify(r.json));
  check('心跳仍带 abVersion', typeof r.json.abVersion === 'number', JSON.stringify(r.json));

  r = await api('GET', '/api/peers', null, token);
  check('初始 /api/peers 全部 remote=false', r.json.data.length === 3 && r.json.data.every((p) => p.remote === false), JSON.stringify(r.json.data));

  // 参数/鉴权校验
  r = await api('POST', '/api/remote/heartbeat', { peerId: TARGET, controllerId: CTRL }, null);
  check('上报无 token 被拒 401', r.status === 401, String(r.status));
  r = await api('POST', '/api/remote/heartbeat', { peerId: 'abc', controllerId: CTRL }, token);
  check('非法 peerId 被拒 400', r.status === 400, String(r.status));
  r = await api('POST', '/api/remote/end', { peerId: 'xyz' }, token);
  check('end 非法 peerId 被拒 400', r.status === 400, String(r.status));
  r = await api('POST', '/api/remote/end', { peerId: TARGET }, null);
  check('end 无 token 被拒 401', r.status === 401, String(r.status));

  // 控制端开始远程 TARGET
  r = await api('POST', '/api/remote/heartbeat', { peerId: TARGET, controllerId: CTRL }, token);
  check('远程心跳 200', r.status === 200 && r.json.ok === true, JSON.stringify(r.json));

  r = await api('POST', '/api/heartbeat', { id: CTRL }, token);
  check('心跳下发 remotePeers 含被控设备', JSON.stringify(r.json.remotePeers) === JSON.stringify([TARGET]), JSON.stringify(r.json));

  r = await api('GET', '/api/peers', null, token);
  const byId = Object.fromEntries(r.json.data.map((p) => [p.id, p]));
  check('/api/peers 被远程设备 remote=true', byId[TARGET] && byId[TARGET].remote === true, JSON.stringify(byId[TARGET]));
  check('/api/peers 其它设备 remote=false', byId[CTRL].remote === false && byId[OTHER].remote === false, JSON.stringify([byId[CTRL], byId[OTHER]]));

  r = await api('GET', '/api/ab', null, token);
  const abPeers = Object.fromEntries(JSON.parse(r.json.data).peers.map((p) => [p.id, p]));
  check('/api/ab 被远程设备 remote=true', abPeers[TARGET] && abPeers[TARGET].remote === true, JSON.stringify(abPeers[TARGET]));
  check('/api/ab 其它设备 remote=false', abPeers[CTRL].remote === false && abPeers[OTHER].remote === false, JSON.stringify([abPeers[CTRL], abPeers[OTHER]]));

  // 状态跨账号共享：另一个账号也能看到这台桌面正在被远程
  r = await api('POST', '/api/v1/auth/register', { username: 'user2', password: 'Passw0rd!', displayName: 'U2' });
  r = await api('POST', '/api/login', { username: 'user2', password: 'Passw0rd!', type: 'account', id: '444444444', uuid: 'u4' });
  const token2 = r.json.access_token;
  r = await api('POST', '/api/heartbeat', { id: '444444444' }, token2);
  check('其它账号心跳也看到 remotePeers', JSON.stringify(r.json.remotePeers) === JSON.stringify([TARGET]), JSON.stringify(r.json));

  // 两个控制端同时远程同一台：停掉一个仍显示正在远程，全部停掉才消失
  r = await api('POST', '/api/remote/heartbeat', { peerId: TARGET, controllerId: OTHER }, token);
  check('第二个控制端上报 200', r.status === 200);
  r = await api('POST', '/api/remote/end', { peerId: TARGET, controllerId: CTRL }, token);
  check('控制端 1 结束 200', r.status === 200);
  r = await api('POST', '/api/heartbeat', { id: CTRL }, token);
  check('还有控制端 2 时仍标记正在远程', JSON.stringify(r.json.remotePeers) === JSON.stringify([TARGET]), JSON.stringify(r.json));
  r = await api('POST', '/api/remote/end', { peerId: TARGET, controllerId: OTHER }, token);
  r = await api('POST', '/api/heartbeat', { id: CTRL }, token);
  check('全部结束后 remotePeers 为空', r.json.remotePeers.length === 0, JSON.stringify(r.json));
  r = await api('GET', '/api/peers', null, token);
  check('全部结束后 /api/peers remote=false', r.json.data.every((p) => p.remote === false), JSON.stringify(r.json.data));
  r = await api('GET', '/api/ab', null, token);
  check('全部结束后 /api/ab remote=false', JSON.parse(r.json.data).peers.every((p) => p.remote === false));

  // 控制端崩溃/断网：不再心跳，超过 TTL 自动消失
  r = await api('POST', '/api/remote/heartbeat', { peerId: TARGET, controllerId: CTRL }, token);
  r = await api('POST', '/api/heartbeat', { id: CTRL }, token);
  check('TTL 前仍显示正在远程', r.json.remotePeers.includes(TARGET), JSON.stringify(r.json));
  await sleep(TTL_MS + 300);
  r = await api('POST', '/api/heartbeat', { id: CTRL }, token);
  check('超时未心跳后 remotePeers 自动清空', r.json.remotePeers.length === 0, JSON.stringify(r.json));
  r = await api('GET', '/api/peers', null, token);
  check('超时后 /api/peers remote=false', r.json.data.every((p) => p.remote === false));
  r = await api('GET', '/api/ab', null, token);
  check('超时后 /api/ab remote=false', JSON.parse(r.json.data).peers.every((p) => p.remote === false));

  // 控制端退出登录：它上报的远程状态一并撤掉
  r = await api('POST', '/api/remote/heartbeat', { peerId: TARGET, controllerId: CTRL }, token);
  r = await api('POST', '/api/logout', { id: CTRL, uuid: 'u1' }, token);
  check('退出登录 200', r.status === 200, JSON.stringify(r.json));
  r = await api('POST', '/api/heartbeat', { id: TARGET }, null);
  check('退出后旧 token 被拒 401', r.status === 401, String(r.status));
  r = await api('POST', '/api/heartbeat', { id: '444444444' }, token2);
  check('退出登录后原控制端的远程记录已清掉', r.json.remotePeers.length === 0, JSON.stringify(r.json));

  // 只传 peerId、不传 controllerId 时用来源 IP 兜底，也能结束
  r = await api('POST', '/api/remote/heartbeat', { peerId: OTHER }, token2);
  check('缺省 controllerId 也能上报', r.status === 200, JSON.stringify(r.json));
  r = await api('POST', '/api/heartbeat', { id: '444444444' }, token2);
  check('缺省 controllerId 上报后生效', r.json.remotePeers.includes(OTHER), JSON.stringify(r.json));
  r = await api('POST', '/api/remote/end', { peerId: OTHER }, token2);
  r = await api('POST', '/api/heartbeat', { id: '444444444' }, token2);
  check('缺省 controllerId 也能结束', r.json.remotePeers.length === 0, JSON.stringify(r.json));
} catch (e) {
  failed++;
  console.log('  FAIL 异常 ' + e.stack);
} finally {
  child.kill();
  fs.rmSync(tmp, { recursive: true, force: true });
  console.log(`结果: ${pass} 通过, ${failed} 失败`);
  process.exit(failed ? 1 : 0);
}
