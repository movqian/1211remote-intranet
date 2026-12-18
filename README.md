# 1211remote 内网远程（1211Remote）

基于 [RustDesk](https://github.com/rustdesk/rustdesk) 1.5.5 修改的内部远程桌面方案：  
**自建 ID / 中继服务器 + 账号与设备地址簿服务 + 改名客户端 + 单文件便携版打包 + 在线自动升级（OTA）**。

> 本仓库是 RustDesk 的修改版（fork），依照 **GNU AGPL-3.0** 发布。
> 上游版权归 RustDesk 及其贡献者所有；本仓库的修改部分同样以 AGPL-3.0 授权。
> 许可证全文见根目录 [`LICENSE`](LICENSE) 与 [`src/LICENCE`](src/LICENCE)。
> **对外分发本软件（含安装包 / exe）时，请同时提供本仓库地址或对应的完整源码。**

---

## 目录结构

| 路径 | 说明 |
|---|---|
| `src/` | 客户端与打包器源码（RustDesk 1.5.5 改名修改版） |
| `src/flutter/` | Flutter 界面（登录、设备列表、地址簿、被控端窗口、卡片与偏好设置等改造点所在） |
| `src/libs/portable/` | 单文件便携版打包器（Rust，内嵌 Brotli 压缩的 `data.bin`） |
| `src/libs/hbb_common/` | 公共库（默认服务器地址、密钥常量等） |
| `src/src/` | Rust 核心（输入服务、连接管理、被控端设备名解析、本地鼠标优先等） |
| `account-server/` | 账号服务（Node.js ≥ 22，零 npm 依赖，`node:sqlite`）：登录、地址簿、偏好同步、心跳、远程状态、OTA 发布与管理后台 |
| `deploy/` | 部署脚本与文档（服务器安装、计划任务、客户端安装、`安装说明.html`、`先读我.txt` 等） |
| `scripts/` | 构建、打包、测试辅助脚本（Windows 构建链、`make_zip.py`、`make_ota_zip.py`、接口测试等） |
| `docs/` | 实施方案 |
| `branding/` | AGPL 合规与改名清单 |

> 本仓库只放**源码、脚本和文档**；可执行文件与完整部署包见 GitHub **Releases**。

---

## 主要改造点（当前版本 1.5.9）

**客户端**

- 改名换标：`1211Remote`、进程名/服务名/目录/注册表全部替换，移除官方更新检查与外链。
- 单文件便携版：`libs/portable` 把整个客户端目录（Brotli）打进一个自解压 exe。
- 地址簿优先显示在首个标签页；设备卡片同时显示「重命名后的名字 / 主机名 / ID」。
- 设备卡片菜单补齐 **重命名 / 删除**；删除地址簿设备时同步调用服务端 `DELETE /api/peers/:peerId`，不再“刷新又回来”。
- 移除设备页无意义的搜索框；左栏账户卡片可退出登录 / 切换账号。
- 「记住登录」：新装机器默认未登录；登录一次后本机记住账号，只有点 Logout 才清除（并顺带清空最近设备）。
- 视图类型 / 排序 / 标签顺序通过 `GET/POST /api/prefs` 跨机器同步。
- 默认关闭局域网发现（`enable-lan-discovery='N'`）。
- **观看模式（1.5.6）**：连入远程后默认只读，底部提示「观看模式 · 点击画面进入操作」；点击一次画面即恢复可操作。工具栏/快捷键切换以目标状态为准，不会被连接就绪时同步的本地选项覆盖。
- **被控端本地鼠标优先（1.5.6，Windows）**：通过 `WH_MOUSE_LL` 低级钩子区分本地物理鼠标与远端注入；本地鼠标活动后约 800ms 内忽略远端注入并释放残留按键，本地静默 800ms 后自动恢复。
- **被控端行为（1.5.8 / 1.5.9）**：已授权的远程会话不弹出完整窗口、不遮挡屏幕、不置顶；连接管理窗口（CM）默认**最小化在任务栏**，点开可查看会话并「断开」，关闭时回到任务栏。只有等待本机点「接受」的未授权连入才弹出确认窗口；授权通过后自动最小化回任务栏。
- **被控者名称显示设备名（1.5.9）**：优先重命名名称（`alias`），其次主机名，最后用户名（`resolve_peer_display_name`）。
- **首页低版本提示可关闭（1.5.9）**：`Your installation is lower version` 卡片右上角可关闭，关闭状态持久化（`lower-version-tip-closed`）。
- **关于页与升级进度（1.5.7）**：版权署名 `Copyright © 2026 movqian`；自动升级检查/下载/替换阶段始终显示进度条（下载为确定进度）。
- **后台进程生命周期（1.5.9）**：关闭主界面仅退出主窗口，后台 `--service` / `--server` / `--tray` 保留；托盘菜单「退出」才停止服务并退出全部后台。重新打开主程序时，如检测到服务未运行且当前为已安装实例，会自动拉起 `1211Remote` 服务并等待 IPC 就绪后再启动托盘与 `--server`。

**账号服务（`account-server`）**

- 兼容 RustDesk Pro API 契约：`/api/login`、`/api/currentUser`、`/api/ab`、`/api/peers`、`/api/users` 等。
- 扩展接口：`/api/heartbeat`（在线心跳 + 地址簿版本号 + `otaVersion` + `remotePeers`）、`DELETE /api/peers/:peerId`、`GET/POST /api/prefs`、`POST /api/remote/heartbeat`、`POST /api/remote/end`。
- 远程状态表 `remote_sessions`：按设备聚合「正在远程」标记（`/api/peers`、`/api/ab` 返回 `remote: bool`，心跳返回 `remotePeers`）。
- OTA 表 `ota_releases` / `ota_status` 与接口：`POST /api/ota/publish`、`GET /api/ota/latest`、`GET /api/ota/download/:id`、`POST /api/ota/report`、`GET/DELETE /api/ota/releases`、`GET /api/ota/status`（管理后台「升级」页可上传发布、查看设备升级状态）。
- 长效登录 token：默认 180 天，登记在 `pro_tokens` 台账；退出登录 / 改密 / 删号立即吊销。
- 自助注册默认关闭（`403`），账号由管理员在服务器上创建（命令行或管理后台 `/admin`）。
- 管理后台：用户、设备、会话、升级、设置（`/admin`）。

**OTA 在线升级（客户端 `src/flutter/lib/common/ota_service.dart`）**

- 登录后心跳携带 `otaVersion`，按设备 ID 错开 5–30 秒检查；有活跃远程会话且非强制发布时推迟 5 分钟。
- 流式下载并边下边校验 SHA-256 → 安全解压 → 生成 `%TEMP%\1211remote_ota\apply.ps1`（经 `cmd.exe /c powershell.exe` detached 启动，自动弹 UAC）→ 停服务 / 结束进程 / `robocopy` 覆盖 / 启动服务 / 拉起 `--tray`。
- 升级结果由新进程启动时上报（`success` / `failed`）；120 秒内没有结果按失败上报，不再永久卡在 `applying`。
- **防循环保护**：自动升级前记录 `ota_block_target / base / until`（本地选项）。若脚本成功但版本仍低于发布版本，上报失败并把该目标版本的自动升级暂停 7 天；升级成功且版本到位后自动清除。
- 本地选项 `ota_auto` 控制自动升级开关（默认开），关于页可手动检查更新。

---

## 版本变更

| 版本 | 主要变更 |
|---|---|
| v1.5.5 | 首个公开源码版本：改名换标、账号服务、地址簿、单文件便携版、部署脚本。 |
| v1.5.6 | 远程默认观看模式（点击画面进入操作）；被控端本地物理鼠标优先。 |
| v1.5.7 | 修复 OTA 卡「升级中」（`cmd.exe /c` 启动升级脚本 + 120s 超时失败上报）；升级进度条；版权署名改 `movqian`。 |
| v1.5.8 | 被控时默认不弹完整窗口；被控提示与「断开」入口。 |
| v1.5.9 | 被控提示改为连接管理窗口默认最小化在任务栏（不遮挡页面/不置顶/不抢焦点）；被控者名称显示设备名；首页低版本提示可关闭并持久化；修复关闭主界面/托盘退出后的后台恢复；OTA 防循环保护。 |

更详细的发布说明见 GitHub Releases 的 **v1.5.9** 页面。

---

## 源码脱敏说明

为公开发布，仓库内的**服务器地址与 hbbs 公钥均已脱敏**：

| 项 | 占位符 | 出现位置 |
|---|---|---|
| 服务器 IP | `192.0.2.1`（RFC 5737 文档保留地址，不可路由） | `src/libs/hbb_common/src/config.rs` 的 `PROD_RENDEZVOUS_SERVER` / `RENDEZVOUS_SERVERS`，以及 `deploy/`、`docs/`、`scripts/` 中的脚本与示例 |
| hbbs 公钥 | `REPLACE_WITH_YOUR_HBBS_PUBLIC_KEY` | `src/libs/hbb_common/src/config.rs` 的 `RS_PUB_KEY`、`deploy/1211远程配置部署/server.txt`、`set-server.ps1` 与说明文档 |

使用真实服务器时二选一：

1. **运行时配置（推荐，不改源码）**：按 `deploy/1211远程配置部署/安装说明.html` 部署服务端后，用 `设置服务器地址.cmd` / `set-server.ps1` 把真实服务器 IP 与公钥写入客户端的 `custom-rendezvous-server` / `key`。
2. **编译期内置**：把 `config.rs` 中 `PROD_RENDEZVOUS_SERVER`、`RENDEZVOUS_SERVERS`、`RS_PUB_KEY` 换成自己的服务器 IP 与 `hbbs/id_ed25519.pub` 内容后重新构建。

> Releases 中的客户端与部署包按上述占位符默认值构建；部署包不包含任何 `hbbs` 密钥文件，首次安装服务器时由 `install-server.ps1` 调用 `rustdesk-utils.exe genkeypair` 自动生成新的 `id_ed25519` / `id_ed25519.pub` 并在屏幕显示公钥。
> 仓库与发布附件均**不包含**任何私钥（`id_ed25519`）、`jwt.secret`、运行数据库（`*.db`）或 `account-server/data/`。

---

## 客户端构建（Windows）

环境要求：Windows 10/11 x64、Visual Studio 2022 Build Tools（含 Windows SDK 10.0.26100）、Rust（MSVC 工具链）、Flutter、LLVM（`LIBCLANG_PATH`）、vcpkg、Python 3。

```bat
cd src
python build.py --portable --flutter --hwcodec
```

常用开关：

| 参数 | 作用 |
|---|---|
| `--portable` | 构建 Windows 便携版 |
| `--flutter` | 构建 Flutter 界面 |
| `--hwcodec` | 启用硬件编解码 |
| `--skip-cargo` | 跳过 Rust 重编，复用已有 `librustdesk.dll`（只改 Dart 时用） |
| `--skip-portable-pack` | 不打包便携 exe |

本仓库使用的构建/打包辅助脚本（内含本机路径，使用前按自己的环境改）：

- `scripts/build-client-full.cmd`：Rust + Flutter 全量构建并跳过便携打包（**不会**启用 `--hwcodec`，按本机是否具备 ffmpeg 头选择）。
- `scripts/pack-portable.cmd`：把 `Release/rustdesk.exe` 改名为 `Release/1211Remote.exe` 并打包 `1211Remote-1.5.9-portable.exe`。  
  注意：`build.py` 产出的是 `Release/rustdesk.exe` 与 `Release/librustdesk.dll`，实际 Rust 逻辑在 `librustdesk.dll`；打包前必须完成改名。
- `scripts/make_zip.py <目录> <zip>`：按 UTF-8 文件名（0x800 标志）重新打包 zip。
- `scripts/make_ota_zip.py <客户端 app 目录> <ota zip>`：把 app 目录内容置于 zip 根目录并打印 SHA-256，用于服务端 OTA 发布。

---

## 服务端部署

完整步骤见 [`deploy/1211远程配置部署/安装说明.html`](deploy/1211远程配置部署/安装说明.html) 与 [`deploy/README.md`](deploy/README.md)。概要：

1. **hbbs / hbbr**：使用 `rustdesk-server` 1.1.16（`hbbs.exe` / `hbbr.exe`，不在本仓库，需从上游 release 获取或使用 Releases 中的部署包）。  
   监听：21115 / 21116（TCP+UDP）/ 21117 / 21118 / 21119。
2. **账号服务**：Node.js ≥ 22 运行 `account-server/server.mjs`（默认 `:5180`，同时在 `:21114` 提供 Pro API）。  
   创建账号：`node server.mjs create-user <用户名> <密码> [admin|member]`。  
   数据目录（`data/`、`*.db`、`jwt.secret`）**不纳入版本控制**，由部署时生成/迁移。
3. **开机自启**：`deploy/1211远程配置部署/1-服务器端/tasks/` 下 4 个计划任务 XML（hbbs / hbbr / Account / Watchdog）。
4. **客户端安装**：`deploy/1211远程配置部署/2-客户端/` 下脚本（`一键安装客户端.cmd`、`设置服务器地址.cmd` 等），客户端二进制来自 Releases。
5. **OTA 发布**：在管理后台「升级」页上传 `ota-<version>-win64.zip`（版本号须高于客户端且与包内实际版本一致）；发布记录可在后台查看/删除。也可调用 `POST /api/ota/publish?version=...&notes=...`（admin）。

端口与防火墙：`5180`、`21114`、`21115`、`21116 TCP+UDP`、`21117`。

> 升级提示：v1.5.6 及更早版本的客户端 OTA 启动脚本存在缺陷（Windows detached 进程不执行），需要手动覆盖安装到 1.5.7 及以上后才能使用自动升级。v1.5.7 及以上支持 OTA；发布 1.5.10+ 前请先升版本号、重建并重新打 OTA 包，不要把旧内容的包发布成更高版本号（会触发客户端防循环保护并让客户端上报失败）。

---

## 测试

```bash
node account-server/smoke.mjs                 # 账号服务冒烟（60 项）
node scripts/test-proapi-extra.mjs            # 地址簿/别名/删除/prefs 边界（22 项）
node scripts/test-proapi-remember.mjs         # 记住登录与 token 吊销（12 项）
node scripts/test-proapi-remote.mjs           # 远程状态心跳/汇总（35 项）
node scripts/test-proapi-ota.mjs              # OTA 发布/下载/上报/鉴权（44 项）
```

> 测试使用临时数据库，不触碰正式数据。

---

## Releases 内容

发布页：**[v1.5.9](https://github.com/movqian/1211remote-intranet/releases/tag/v1.5.9)**（历史版本：[v1.5.5](https://github.com/movqian/1211remote-intranet/releases/tag/v1.5.5)）

- `1211Remote-1.5.9-portable.exe`：单文件便携版客户端（24,803,840 字节）  
  SHA-256 `996227aafda0d91ca709356b19f9d25c28baef4bd3a5681a53485f12d3508f7d`
- `1211Remote-1.5.9-portable.zip`：便携版目录压缩包（112 条目，39,259,814 字节）  
  SHA-256 `022ed0d808d9a94c96b1fa052db68a081336c5735c36398dcee6ad9389023d35`
- `1211remote-deploy.zip`（本地文件名 `1211远程配置部署.zip`）：服务器端 + 客户端一体化部署包（155 条目，78,607,681 字节，含说明文档、hbbs/hbbr、Node 运行时、计划任务；不含密钥文件；GitHub 附件名仅支持 ASCII）  
  SHA-256 `2f876d54b44507d3e78ffa3b0b77d1fc1e707812ab34f99cc102772efad96a71`

> 服务端 OTA 包 `ota-1.5.9-win64.zip` 仅用于部署方在账号服务后台上传，不随 GitHub Release 分发。

---

## 许可证与合规

- 本项目基于 RustDesk（AGPL-3.0）修改，**保留原版权声明与第三方许可证**。
- 已按 `branding/AGPL与改名清单.md` 完成改名换标（名称、图标、进程名、服务名、安装目录、注册表项等）。
- 若将本软件或安装包提供给他人使用，请同时提供本仓库地址（或完整对应源码）。
