# 1211远程 · 账号服务 v0.1

局域网远控的账号与设备目录服务。零 npm 依赖，只用 Node 内置模块（`node:http` / `node:crypto` / `node:sqlite`）。

生产部署地址：`http://192.0.2.1:5180`（部署方式见 `../deploy/docker-compose.yml`）。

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
| `REMOTE_ACTIVE_TTL_MS` | `35000` | 「正在远程」心跳有效期（毫秒）；控制端每 10s 上报一次，超时未上报视为已结束 |
| `OTA_DIR` | `<DATA_DIR>/ota` | OTA 升级包存放目录 |
| `OTA_MAX_BYTES` | `314572800`（300 MB） | 单个升级包大小上限 |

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
| `POST /api/heartbeat` | 客户端每 10s 心跳：刷新在线、回传 `abVersion` 与 `remotePeers`（当前正被远程控制的设备 ID 列表） |
| `POST /api/remote/heartbeat`、`POST /api/remote/end` | 控制端远程窗口的「正在远程」上报/结束（按被控设备 ID 记录，35s 无心跳自动过期） |
| `GET /api/ota/latest?version=当前版本` | 客户端检查更新：`{hasUpdate, latest:{version,notes,size,sha256,force,download}}` |
| `GET /api/ota/download/:id` | 客户端下载升级包（需 Bearer；流式返回 zip） |
| `POST /api/ota/report` | 客户端上报升级状态 `{peerId,version,targetVersion,status,message}`，status ∈ downloading/applying/success/failed |
| `POST /api/ota/publish?version=1.5.6&notes=...&force=0` | 管理员发布升级包；请求体为 zip 原始字节（`Content-Type: application/zip`），成功后它成为唯一「当前推送」版本 |
| `GET /api/ota/releases`、`DELETE /api/ota/releases/:id` | 版本列表；管理员删除版本（连同文件） |
| `GET /api/ota/status` | 管理员查看各设备最近一次升级结果 |

`GET /api/peers` 的每项与 `GET /api/ab` 的每个 peer 还带 `remote: true/false`；客户端的「正在远程」标记以 `/api/heartbeat` 下发的 `remotePeers` 实时集合为准。

`/api/heartbeat` 的响应还带 `otaVersion`（当前推送的版本号，没有则为空串）。客户端发现它比自己新就自动走 OTA 升级。

## OTA 在线升级（远程控制程序升级）

同一服务器（同一账号体系）下的客户端可以远程推送升级：

```
管理后台「升级」页 ──上传 zip──▶ /api/ota/publish
                                      │
客户端心跳 /api/heartbeat ◀── otaVersion ─┤
                                      │
客户端 GET /api/ota/latest ── 发现新版本 ──▶ GET /api/ota/download/:id
      │                                     │
      ▼                                     ▼
  校验 sha256 → 解压 → apply.ps1（停服务→结束进程→robocopy 覆盖→起服务→拉起）
      │
      └── 新进程启动后 POST /api/ota/report {status:"success"}
```

**发布升级包**：管理后台（`http://服务器:5180/`）→ 左侧「升级」→ 选择 zip、填版本号（必须大于客户端当前版本，如 `1.5.5` → `1.5.6`）、填说明 → 发布推送。也可用命令行：

```sh
# 1) 打升级包：内容 = 客户端 app 目录（1211Remote.exe / dll / data），文件在 zip 根目录
python scripts/make_ota_zip.py deploy/1211远程配置部署/2-客户端/app ota-1.5.6-win64.zip

# 2) 发布（需要管理员 token）
curl -X POST "http://192.0.2.1:5180/api/ota/publish?version=1.5.6&notes=修复若干问题"      -H "Authorization: Bearer <管理员token>" -H "Content-Type: application/zip"      --data-binary @ota-1.5.6-win64.zip
```

**客户端行为**：
- 心跳拿到 `otaVersion` 且比自己新 → 延迟 5–30s（按设备 ID 错开）检查 `/api/ota/latest` → 自动下载、校验 sha256、解压；
- 有连入的远程会话时默认推迟（每 5 分钟重试），`force=1` 的版本例外；
- 安装脚本以管理员权限执行：当前进程是管理员则静默执行，否则弹一次 UAC 确认（无人值守机器请以管理员账号运行客户端）；
- 升级替换安装目录（`/E` 覆盖，不删安装目录里多出来的文件），然后重启服务并重新拉起 `--tray`；
- 设置 → 关于 页有「检查更新」按钮、自动升级开关和实时状态；也可在客户端本地选项 `ota_auto=0` 关闭自动升级。

**升级包校验**：`/api/ota/publish` 只接受 zip，且必须包含 `1211Remote.exe`；`/api/ota/download/:id` 需要登录 token。

真正的业务接口仍是 `/api/v1/*`（`auth/login`、`devices`、`sessions`）；`/api/*` 只是给现成客户端用的适配壳。

## 测试

```sh
node smoke.mjs
```

会在临时目录起一个独立实例，跑 60 项端到端断言，结束后清理，不污染 `data/`。

OTA 与「正在远程」有各自独立的测试脚本（都用临时库，不碰线上数据）：

```sh
node ../scripts/test-proapi-ota.mjs      # OTA 发布/检查/下载/上报/权限/版本号比较
node ../scripts/test-proapi-remote.mjs   # 正在远程标记
```

## 设计要点

- **多主控端**：同一账号可并发登录任意多次，每次发独立 token，共享同一份设备列表。这是「多个主控端同时发起远控」的实现基础。
- **账号隔离**：设备挂在 `user_id` 下，跨账号访问返回 404 而非 403，不泄露设备是否存在。
- **在线判定**：不做后台扫描，读列表时用 `last_seen` 与 60s TTL 现算，省一个定时任务。
- **密码**：scrypt（N=16384, r=8, p=1）+ 每用户独立 salt，比较用 `timingSafeEqual`。
- **防爆破**：同一 `用户名+IP` 10 分钟内失败 8 次即锁 10 分钟，状态在内存里，重启清零。
- **令牌**：access 2 小时，refresh 30 天且落库可吊销；JWT 用 HS256 手写，不引第三方库。

## 数据表

`users` / `devices` / `sessions` / `refresh_tokens` / `pro_tokens` / `user_prefs` / `remote_sessions` / `ota_releases` / `ota_status`，见 `server.mjs` 与 `proapi.mjs` 顶部 DDL。

## 尚未实现（V0.2+）

- WebSocket 实时推送（现在靠轮询，内网够用）
- 设备免密凭证的服务端托管与一次性票据
- 管理员后台（用户管理、审计查询 UI）
- 分组权限、组织架构
