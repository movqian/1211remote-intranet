# 1211remote 内网远程（1211Remote）

基于 [RustDesk](https://github.com/rustdesk/rustdesk) 1.5.5 修改的内部远程桌面方案：  
**自建 ID / 中继服务器 + 账号与设备地址簿服务 + 改名客户端 + 单文件便携版打包**。

> 本仓库是 RustDesk 的修改版（fork），依照 **GNU AGPL-3.0** 发布。
> 上游版权归 RustDesk 及其贡献者所有；本仓库的修改部分同样以 AGPL-3.0 授权。
> 许可证全文见根目录 [`LICENSE`](LICENSE) 与 [`src/LICENCE`](src/LICENCE)。
> **对外分发本软件（含安装包 / exe）时，请同时提供本仓库地址或对应的完整源码。**

---

## 目录结构

| 路径 | 说明 |
|---|---|
| `src/` | 客户端与打包器源码（RustDesk 1.5.5 改名修改版） |
| `src/flutter/` | Flutter 界面（登录、设备列表、地址簿、卡片与偏好设置等改造点所在） |
| `src/libs/portable/` | 单文件便携版打包器（Rust，内嵌 Brotli 压缩的 `data.bin`） |
| `src/libs/hbb_common/` | 公共库（默认服务器地址、密钥常量等） |
| `account-server/` | 账号服务（Node.js ≥ 22，零 npm 依赖，`node:sqlite`）：登录、地址簿、偏好同步、心跳、管理后台 |
| `deploy/` | 部署脚本与文档（服务器安装、计划任务、客户端安装、`安装说明.html`、`先读我.txt` 等） |
| `scripts/` | 构建、打包、测试辅助脚本（Windows 构建链、`make_zip.py`、接口测试等） |
| `docs/` | 实施方案 |
| `branding/` | AGPL 合规与改名清单 |

> 本仓库只放**源码、脚本和文档**；可执行文件与完整部署包见 GitHub **Releases**。

---

## 主要改造点

**客户端**

- 改名换标：`1211Remote`、进程名/服务名/目录/注册表全部替换，移除官方更新检查与外链。
- 单文件便携版：`libs/portable` 把整个客户端目录（Brotli）打进一个自解压 exe。
- 地址簿优先显示在首个标签页；设备卡片同时显示「重命名后的名字 / 主机名 / ID」。
- 设备卡片菜单补齐 **重命名 / 删除**；删除地址簿设备时同步调用服务端 `DELETE /api/peers/:peerId`，不再“刷新又回来”。
- 移除设备页无意义的搜索框；左栏账户卡片可退出登录 / 切换账号。
- 「记住登录」：新装机器默认未登录；登录一次后本机记住账号，只有点 Logout 才清除（并顺带清空最近设备）。
- 视图类型 / 排序 / 标签顺序通过 `GET/POST /api/prefs` 跨机器同步。
- 默认关闭局域网发现（`enable-lan-discovery='N'`）。

**账号服务（`account-server`）**

- 兼容 RustDesk Pro API 契约：`/api/login`、`/api/currentUser`、`/api/ab`、`/api/peers`、`/api/users` 等。
- 扩展接口：`/api/heartbeat`（在线心跳 + 地址簿版本号）、`DELETE /api/peers/:peerId`、`GET/POST /api/prefs`。
- 长效登录 token：默认 180 天，登记在 `pro_tokens` 台账；退出登录 / 改密 / 删号立即吊销。
- 自助注册默认关闭（`403`），账号由管理员在服务器上创建（命令行或管理后台 `/admin`）。
- 管理后台：用户、设备、会话、设置（`/admin`）。

---

## 源码脱敏说明

为公开发布，仓库内的**服务器地址与 hbbs 公钥均已脱敏**：

| 项 | 占位符 | 出现位置 |
|---|---|---|
| 服务器 IP | `192.0.2.1`（RFC 5737 文档保留地址，不可路由） | `src/libs/hbb_common/src/config.rs` 的 `PROD_RENDEZVOUS_SERVER` / `RENDEZVOUS_SERVERS`，以及 `deploy/`、`docs/` 中的脚本与示例 |
| hbbs 公钥 | `REPLACE_WITH_YOUR_HBBS_PUBLIC_KEY` | `src/libs/hbb_common/src/config.rs` 的 `RS_PUB_KEY`、`deploy/1211远程配置部署/server.txt`、`set-server.ps1` 与说明文档 |

使用真实服务器时二选一：

1. **运行时配置（推荐，不改源码）**：按 `deploy/1211远程配置部署/安装说明.html` 部署服务端后，用 `设置服务器地址.cmd` / `set-server.ps1` 把真实服务器 IP 与公钥写入客户端的 `custom-rendezvous-server` / `key`。
2. **编译期内置**：把 `config.rs` 中 `PROD_RENDEZVOUS_SERVER`、`RENDEZVOUS_SERVERS`、`RS_PUB_KEY` 换成自己的服务器 IP 与 `hbbs/id_ed25519.pub` 内容后重新构建。

> Releases 中的客户端与部署包是实际构建产物，与仓库源码仅差上述默认常量的取值。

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

只重编界面并重新打单文件 exe 的参考脚本：`scripts/build-client-skipcargo.cmd`、`scripts/pack-portable.cmd`（内含本机路径，使用前按自己的环境改）。  
打包器读取 `src/flutter/build/windows/x64/runner/Release` 生成 `data.bin`，输出 `1211Remote-1.5.5-portable.exe`。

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

端口与防火墙：`5180`、`21114`、`21115`、`21116 TCP+UDP`、`21117`。

---

## 测试

```bash
node account-server/smoke.mjs                 # 账号服务冒烟（60 项）
node scripts/test-proapi-extra.mjs            # 地址簿/别名/删除/prefs 边界（22 项）
node scripts/test-proapi-remember.mjs         # 记住登录与 token 吊销（12 项）
```

> 测试使用临时数据库，不触碰正式数据。

---

## Releases 内容

发布页：**[v1.5.5](https://github.com/movqian/1211remote-intranet/releases/tag/v1.5.5)**

- `1211Remote-1.5.5-portable.exe`：单文件便携版客户端（SHA256 `637b504e941c7e27de58fca1ea2f3931c1fd90c458f5ac0882d68fa147afd4ee`）
- `1211Remote-1.5.5-portable.zip`：便携版目录压缩包（exe 被杀软误报时的备选）
- `1211remote-deploy.zip`（本地文件名 `1211远程配置部署.zip`）：服务器端 + 客户端一体化部署包（含说明文档、hbbs/hbbr、Node 运行时、计划任务；GitHub 附件名仅支持 ASCII）

---

## 许可证与合规

- 本项目基于 RustDesk（AGPL-3.0）修改，**保留原版权声明与第三方许可证**。
- 已按 `branding/AGPL与改名清单.md` 完成改名换标（名称、图标、进程名、服务名、安装目录、注册表项等）。
- 若将本软件或安装包提供给他人使用，请同时提供本仓库地址（或完整对应源码）。
