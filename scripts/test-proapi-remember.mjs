// 「记住登录」服务端行为测试：
//   1. /api/login 签发的 token 有效期是长效（远大于 2 小时）
//   2. 该 token 立刻能用（/api/currentUser、/api/ab）
//   3. /api/logout 之后同一枚 token 立即失效（pro_tokens 行被删）
//   4. 台账里没有的 token（旧版本签发 / 改密后作废）一律 401
// 用法：node scripts/test-proapi-remember.mjs
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const ROOT = path.resolve('.');
const SRV_DIR = path.join(ROOT, 'deploy', '1211远程配置部署', '1-服务器端', 'account');
const SERVER = path.join(SRV_DIR, 'server.mjs');
const PORT = 5199;
const TMP = fs.mkdtempSync(path.join(os.tmpdir(), 'lanrc-test-'));
const env = { ...process.env, PORT: String(PORT), DATA_DIR: TMP, DB_PATH: path.join(TMP, 'test.db'), HOST: '127.0.0.1', JWT_SECRET: 'test-secret-remember' };

let pass = 0, fail = 0;
const check = (name, ok, extra = '') => {
  if (ok) { pass++; console.log(`  ok   ${name}`); }
  else { fail++; console.log(`  FAIL ${name} ${extra}`); }
};

const boot = () => new Promise((resolve, reject) => {
  const p = spawn(process.execPath, [SERVER], { env, cwd: SRV_DIR, stdio: ['ignore', 'pipe', 'pipe'] });
  let buf = '';
  const onData = (d) => {
    buf += d.toString();
    if (/listening|Listening|5180|started|启动/i.test(buf)) { p.stdout.off('data', onData); resolve(p); }
  };
  p.stdout.on('data', onData);
  p.stderr.on('data', (d) => { buf += d.toString(); });
  p.on('exit', (c) => reject(new Error('server exited ' + c + '\n' + buf)));
  setTimeout(() => resolve(p), 1500);
});

const api = async (method, p, body, token) => {
  const res = await fetch(`http://127.0.0.1:${PORT}${p}`, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  let json = null; try { json = JSON.parse(text); } catch {}
  return { status: res.status, json, text };
};

const decode = (t) => JSON.parse(Buffer.from(t.split('.')[1], 'base64url').toString('utf8'));

const srv = await boot();
try {
  const created = spawnSync(process.execPath, [SERVER, 'create-user', 'alice', 'Passw0rd!x', 'admin'], { env, cwd: SRV_DIR, encoding: 'utf8' });
  check('create-user 成功', created.status === 0, created.stdout + created.stderr);

  const login = await api('POST', '/api/login', { username: 'alice', password: 'Passw0rd!x', id: '123456789', type: 'account' });
  check('登录返回 access_token', login.status === 200 && !!login.json?.access_token, login.text);
  const token = login.json.access_token;
  const pl = decode(token);
  const ttlDays = Math.round((pl.exp - pl.iat) / 86400);
  check(`token 有效期 ${ttlDays} 天（> 30）`, ttlDays > 30, `ttl=${ttlDays}`);

  const me = await api('POST', '/api/currentUser', { id: '123456789' }, token);
  check('token 可用 /api/currentUser', me.status === 200 && me.json?.name === 'alice', me.text);

  const ab = await api('GET', '/api/ab', null, token);
  check('token 可用 /api/ab', ab.status === 200, ab.text);

  const badToken = token.slice(0, -3) + 'xxx';
  const bad = await api('POST', '/api/currentUser', {}, badToken);
  check('被篡改的 token 401', bad.status === 401, String(bad.status));

  const out = await api('POST', '/api/logout', { id: '123456789' }, token);
  check('logout 200', out.status === 200, out.text);

  const after = await api('POST', '/api/currentUser', {}, token);
  check('logout 后同一 token 立即 401', after.status === 401, String(after.status));

  const login2 = await api('POST', '/api/login', { username: 'alice', password: 'Passw0rd!x', id: '123456789', type: 'account' });
  const t2 = login2.json?.access_token;
  check('重新登录可继续用', !!t2 && (await api('POST', '/api/currentUser', {}, t2)).status === 200);

  // 台账里没有的 token（模拟旧版本签发 / 改密吊销后的残留）必须拒绝
  const { DatabaseSync } = await import('node:sqlite');
  const db = new DatabaseSync(path.join(TMP, 'test.db'));
  const rows = db.prepare('SELECT COUNT(*) AS n FROM pro_tokens').get();
  check(`pro_tokens 有登记（${rows.n} 行）`, rows.n === 1);
  db.prepare('DELETE FROM pro_tokens').run();
  const gone = await api('POST', '/api/currentUser', {}, t2);
  check('台账删除后 token 立即失效', gone.status === 401, String(gone.status));

  // v1 网页端登录不受影响
  const v1 = await api('POST', '/api/v1/auth/login', { username: 'alice', password: 'Passw0rd!x' });
  check('v1 登录仍正常', v1.status === 200 && !!v1.json?.data?.token, v1.text);
} finally {
  srv.kill();
  try { fs.rmSync(TMP, { recursive: true, force: true }); } catch {}
}
console.log(`\n通过 ${pass} 项，失败 ${fail} 项`);
process.exit(fail ? 1 : 0);
