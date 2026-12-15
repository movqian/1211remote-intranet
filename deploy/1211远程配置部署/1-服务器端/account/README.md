# 1211远程 · 账号服务 v0.1

局域网远控的账号与设备目录服务。零 npm 依赖，只用 Node 内置模块（`node:http` / `node:crypto` / `node:sqlite`）。

生产部署地址：`http://192.0.2.1:5180`（`192.0.2.1` 为脱敏占位符；部署方式见 `../deploy/docker-compose.yml`）。

## 运行

需要 **Node ≥ 22**。

```sh
# 建第一个账号（首个自动成为 admin）
node server.mjs create-user admin '替换成强密码' admin

# 启动（默认监听 0.0.0.0:5180）
node server.mjs
```

环境变量：

| 变量 | 默认 | 说明 |
|---|---|---|
| `PORT` | `5180` | 监听端口 |
| `PRO_PORT` | `21114` | RustDesk Pro 兼容层端口，客户端 API 地址留空时会自动推到这儿；设 `0` 关闭 |
| `HOST` | `0.0.0.0` | 监听地址 |
| `DATA_DIR` | `./data` | 数据目录（SQLite + JWT 密钥） |
| `DB_PATH` | `<DATA_DIR>/lanrc.db` | 数据库路径 |
| `JWT_SECRET` | 自动生成并持久化到 `data/jwt.secret` | 多实例共享时手动指定 |

## Pro API 兼容层（`proapi.mjs`）

官方 RustDesk 客户端自带的登录框、地址簿、设备列表走的是 Pro 的 `/api/*` 契约。本服务照同一形状应答，因此**客户端一行代码都不用改**，`api-server` 填 `http://192.0.2.1:5180` 即可；留空时客户端会自动推导到 `:21114`，连配置都省了。

| 端点 | 作用 |
|---|---|
| `POST /api/login` | 校验账号，返回 `{type:"access_token", access_token, user}`；同时用请求里的 `id` + `deviceInfo` 登记设备 |
| `POST /api/currentUser` | 返回当前账号，客户端用它维持登录态 |
| `GET /api/peers` | 设备列表（`{total, data:[PeerPayload]}`） |
| `GET /api/users`、`GET /api/device-group/accessible` | 账号与分组筛选 |
| `POST /api/ab/personal` | 故意返回 404，让客户端切到 legacy 地址簿 |
| `GET/POST /api/ab` | 地址簿读写；改名、标签会落到 `devices` 表 |
| `POST /api/logout`、`GET /api/login-options`、`/api/audit` | 登出、第三方登录占位、审计 |

真正的业务接口仍是 `/api/v1/*`（`auth/login`、`devices`、`sessions`）；`/api/*` 只是给现成客户端用的适配壳。

## 测试

```sh
node smoke.mjs
```

会在临时目录起一个独立实例，跑 58 项端到端断言，结束后清理，不污染 `data/`。

## 设计要点

- **多主控端**：同一账号可并发登录任意多次，每次发独立 token，共享同一份设备列表。这是「多个主控端同时发起远控」的实现基础。
- **账号隔离**：设备挂在 `user_id` 下，跨账号访问返回 404 而非 403，不泄露设备是否存在。
- **在线判定**：不做后台扫描，读列表时用 `last_seen` 与 60s TTL 现算，省一个定时任务。
- **密码**：scrypt（N=16384, r=8, p=1）+ 每用户独立 salt，比较用 `timingSafeEqual`。
- **防爆破**：同一 `用户名+IP` 10 分钟内失败 8 次即锁 10 分钟，状态在内存里，重启清零。
- **令牌**：access 2 小时，refresh 30 天且落库可吊销；JWT 用 HS256 手写，不引第三方库。

## 数据表

`users` / `devices` / `sessions` / `refresh_tokens`，见 `server.mjs` 顶部 DDL。

## 尚未实现（V0.2+）

- WebSocket 实时推送（现在靠轮询，内网够用）
- 设备免密凭证的服务端托管与一次性票据
- 管理员后台（用户管理、审计查询 UI）
- 分组权限、组织架构
