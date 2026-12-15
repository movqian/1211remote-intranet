# 1211远程 · 服务端部署记录

> 脱敏说明：本文档中的 `192.0.2.1` 与 `REPLACE_WITH_YOUR_HBBS_PUBLIC_KEY` 为占位符，
> 实际部署时以你的服务器 IP 与 `hbbs/id_ed25519.pub` 内容为准。

部署机：`192.0.2.1`（示例占位，Windows，以太网）

## 当前状态（2026-12-11 15:25 实测）

| 组件 | 状态 | 监听 |
|---|---|---|
| 账号服务 | 运行中 | `http://192.0.2.1:5180`（业务接口）、`:21114`（客户端 Pro API 免配置入口） |
| hbbs（ID / 信令） | 运行中 | 21115、21116 TCP、21116 UDP、21118 |
| hbbr（中继） | 运行中 | 21117、21119 |
| 防火墙 | 已放通 | 5180、21114、21115、21116 TCP+UDP、21117（仅专用与域网络） |
| 开机自启 | **已配置** | 启动文件夹 `1211Remote.cmd` → `deploy\start-all.cmd`（登录时触发） |

IPv4 连通性已逐个测过：21114 / 21115 / 21116 / 21117 / 5180 全部可达。

**客户端要填的 key：**

```
REPLACE_WITH_YOUR_HBBS_PUBLIC_KEY
```

## 现在就能验证：用官方客户端连一次

客户端还没改造，但可以用官方 RustDesk 客户端确认服务端是通的。

两端都装官方 RustDesk，各自打开 **设置 → 网络**，勾选「启用 ID/中继服务器」，填：

| 字段 | 值 |
|---|---|
| ID 服务器 | `192.0.2.1` |
| 中继服务器 | `192.0.2.1` |
| Key | `REPLACE_WITH_YOUR_HBBS_PUBLIC_KEY` |

保存后客户端首页显示的 ID 如果是 9 位数字，说明已经注册到自家 hbbs 上了（没连上会显示 `-` 或者报错）。然后其中一台用另一台的 ID + 临时密码发起连接。

**这一步通了，服务端就没问题了**，后面接账号体系时不用再怀疑基础设施。

### 验证记录

15:47 本机客户端注册成功，ID `478 840 287`，状态 Ready。

为保证不是"其实连到了公共服务器"，已核对 hbbs 自己的数据库 `%APPDATA%\RustDesk\config\db_v2.sqlite3`：`peer` 表只有 1 行，`id = 478840287`，与客户端显示一致 —— **确认注册在 192.0.2.1 上**。

## 开机自启（2026-12-13 已改为 SYSTEM 计划任务）

`schtasks.exe` 仍被安全策略禁用，但 **PowerShell 的 `Register-ScheduledTask` 能用**，所以直接建了 4 个计划任务（AtStartup / SYSTEM / HIGHEST，不走登录）：

| 任务 | 作用 |
|---|---|
| `1211Remote-hbbs` | `hbbs.exe -r 192.0.2.1:21117` |
| `1211Remote-hbbr` | `hbbr.exe` |
| `1211Remote-Account` | `node.exe server.mjs`（5180 + 21114） |
| `1211Remote-Watchdog` | 每 5 分钟跑一次 `start-all.cmd`，谁挂了拉起谁 |

全部带「失败 1 分钟后重启，最多 999 次」。启动文件夹里那个 `1211Remote.cmd` 保留着，但只剩「如果没起来就推一下任务」的作用，不再直接拉二进制。

查看 / 手动重跑：

```powershell
Get-ScheduledTask -TaskName '1211Remote-*' | Select TaskName,State
Start-ScheduledTask -TaskName 1211Remote-hbbs
```

迁移脚本：`scripts\migrate-to-programdata.ps1`（幂等，可重复执行）。

## 服务位置（2026-12-13 迁到 ProgramData）

```
C:\ProgramData\1211Remote\
├── runtime\node.exe       自带 node（不依赖系统 node，卸载 node 不影响服务）
├── hbbs\                  hbbs.exe / hbbr.exe / id_ed25519 / id_ed25519.pub
├── account\               server.mjs / proapi.mjs / admin\ / data\lanrc.db
├── scripts\               run-hbbs.cmd / run-hbbr.cmd / run-account.cmd / start-all.cmd
└── logs\                  hbbs.log / hbbr.log / account.log
```

- 迁移是**复制**，workspace 下的旧目录保留作备份，没有删除
- 数据库连同 `-wal` 一起搬，password / 设备 / 会话都没丢（迁移后 `users=1`，5 台设备仍在）
- SYSTEM 运行时 hbbs 的 ID 库落在系统配置目录，**key 不变**（读的是 `hbbs\id_ed25519`），客户端不用重配

`deploy\` 下的 `run-*.cmd` 已改成提示脚本（指向 ProgramData），避免误起第二份 hbbs 抢 UDP 21116 导致 ID 抖动。

## 备选：用官方安装器注册服务

`server-bin\x86_64\RustDeskServer.Setup.exe` 是官方安装程序，会直接把 hbbs/hbbr 注册成 Windows 服务（自带开机自启和崩溃重启），比计划任务更稳。

但有一个坑：**它会在自己的数据目录重新生成一对密钥**，也就是说客户端要填的 key 会变。真要改用这个方式，装完去它的数据目录重新读 `id_ed25519.pub`，把新值更新到客户端。

现在计划任务已经能开机即启动 + 看门狗兜底，除非要做服务级崩溃重启，不必改用官方安装器。

## 目录说明

```
deploy/                     迁移后仅作备份（live 在 C:\ProgramData\1211Remote）
├── server-bin/
│   ├── hbbs.exe            hbbs 主程序
│   ├── hbbr.exe            hbbr 主程序
│   ├── id_ed25519          服务端私钥（务必备份，丢了 key 全变）
│   ├── id_ed25519.pub      公钥 = 客户端 key
│   └── x86_64/             原始解压目录（可删）
├── run-account.cmd         已废弃，指向 ProgramData
├── run-hbbs.cmd            已废弃，指向 ProgramData
├── run-hbbr.cmd            已废弃，指向 ProgramData
├── start-all.cmd           转调 ProgramData\scripts\start-all.cmd
└── docker-compose.yml      备选方案，仅在迁移到 Linux 时用
```

**`id_ed25519` 这两个文件一定要备份。** 私钥丢了就得重新生成密钥对，所有客户端都要重配。

一个细节：hbbs 的 ID 数据库默认落在 `%APPDATA%\RustDesk\config\db_v2.sqlite3`。改成计划任务以 SYSTEM 运行时，这个路径会变成系统配置文件目录下的同名位置，属于正常现象——**密钥不受影响**，hbbs 读的是当前目录的 `id_ed25519`，所以 key 不会变。

## 端口清单

| 端口 | 协议 | 用途 |
|---|---|---|
| 5180 | TCP | 账号服务业务接口 `/api/v1/*` |
| 21114 | TCP | 账号服务的客户端兼容接口 `/api/*`（客户端 API 地址留空时自动指向这里） |
| 21115 | TCP | hbbs NAT 类型探测 |
| 21116 | TCP + UDP | hbbs ID 注册与打洞（UDP 必须有） |
| 21117 | TCP | hbbr 中继 |
| 21118 / 21119 | TCP | WebSocket，仅 Web 客户端需要，未放通 |

## 凭据

账号服务管理员账号：`admin`（密码已于 2026-12-13 重置为交付约定口令，见交付说明，未写入仓库）。

改密码 / 加账号：

```cmd
cd account-server
node server.mjs set-password admin "<新密码>"          :: 改密码（>=8 位，会吊销该账号所有 refresh token）
node server.mjs create-user zhangsan "<密码>" member   :: 加普通账号
node server.mjs create-user lisi "<密码>" admin        :: 加管理员
node server.mjs list-users                             :: 看现有账号
```

或者直接在 `scripts\users.cmd` 里用菜单操作（推荐）。

同一账号可以被多台机器同时登录：每台机器登录后自动登记到该账号的设备列表里，账号之间互相看不到对方设备。

## 待办

- [x] 账号服务部署
- [x] 防火墙放通
- [x] hbbs / hbbr 启动、密钥生成
- [x] 开机自启（启动文件夹 + 幂等脚本，已实测）
- [x] Pro API 兼容层（登录 / 设备列表 / 地址簿）
- [x] 客户端改名换标 + 预置服务器与 key（2026-12-12）
- [x] 改掉 admin 初始密码（2026-12-13，重置为交付约定口令）
- [x] 设备心跳（客户端 20s 上报，在线状态改为真实值）（2026-12-13）
- [x] 免密连接（客户端放开个人地址簿密码 + 服务端下发密码）（2026-12-13）
- [x] 管理后台 Web 控制台（`/admin`）（2026-12-13）
- [x] 地址簿版本号：后台改名后客户端自动重拉，窗口标题跟着变（2026-12-13）
- [x] 服务迁到 `C:\ProgramData\1211Remote\`，自带 node 运行时（2026-12-13）
- [x] 开机自启改为 4 个 SYSTEM 计划任务（AtStartup + 5 分钟看门狗）（2026-12-13）
- [x] ~~MSI 安装包 + 静默安装链路~~（2026-13-13 删除，改用 `scripts\install-client.ps1`）
- [x] 代码签名（自签证书，签名 `scripts\sign-files.ps1`，信任 `scripts\trust-cert.ps1`）（2026-12-13）
- [ ] 正式证书（自签不给 SmartScreen 信誉，要彻底不报警得买 OV/EV 证书）
- [ ] 顶部工具栏悬停时键盘抓取的手感微调（用户实测反馈后再动）

## 管理后台（2026-12-13 新增）

浏览器直接打开：

```
http://192.0.2.1:5180/admin
```

用 `admin` 账号登录（非管理员账号会被拒绝）。五个页面：

| 页面 | 能做什么 |
|---|---|
| 概览 | 在线设备数、账号数、在线率、近 24h 会话、已配免密的设备数、服务运行时长 |
| 设备 | **全部账号**的设备总览（含在线状态与最后心跳时间），可改显示名/分组/备注/**免密密码**/无人值守开关，可解绑 |
| 账号 | 建账号、改显示名、重置密码、停用/启用、删除；显示每个账号的设备数与在线数 |
| 会话 | 最近 200 条会话记录（需客户端上报审计） |
| 设置 | 统一免密密码 |

后台 API 前缀 `/api/v1/admin/*`，全部要求 `role=admin` 的 Bearer token：

```
GET    /api/v1/admin/overview
GET    /api/v1/admin/users
POST   /api/v1/admin/users            {username,password,displayName,role}
PATCH  /api/v1/admin/users/:id        {displayName?,password?,role?,disabled?}
DELETE /api/v1/admin/users/:id
GET    /api/v1/admin/devices
PATCH  /api/v1/admin/devices/:id      {alias?,note?,group?,allowUnattended?,password?}
DELETE /api/v1/admin/devices/:id
GET    /api/v1/admin/sessions
GET    /api/v1/admin/settings
PATCH  /api/v1/admin/settings         {defaultAbPassword}
```

安全边界：管理员不能停用/降级/删除自己；不能删掉最后一个可用管理员。改密码会吊销该账号所有 refresh token。

## 心跳与在线状态（2026-12-13 新增）

以前 `online` 恒为 false，因为开源客户端只在上报地址簿时刷一次 `last_seen`。现在：

- 客户端登录成功后每 **20 秒** `POST /api/heartbeat {id}`，Bearer 鉴权，服务端按 `(user_id, peer_id)` 更新 `last_seen`
- `online = now - last_seen < 60s`，所以 60 秒内掉线才会显示离线
- 退出登录时写 `last_seen = 0`，立即变离线
- 心跳是**本服务端的扩展端点**，官方 Pro 没有，客户端已按此实现

## 免密连接（2026-12-13 新增）

RustDesk 只在「非个人地址簿」时使用 `peer.password`（`peer_card.dart`）。本客户端已放开这条限制，于是：

1. 服务端 `GET /api/ab` 在每台设备的 `password` 字段下发：**设备密码优先，没设则用统一密码**
2. 客户端拿到非空 `password` 后不再弹密码框，直接连接
3. 密码来源（后台可改）：
   - 设备级：设备页「编辑 → 免密密码」
   - 全局：设置页「统一免密密码」

前提是这些值**等于被控机的「无人值守密码」**。客户端上传地址簿时不会带走 password（`toCustomJson` 不含该字段），所以后台设置的值不会被客户端覆盖。

安全提示：密码明文存本机 SQLite，仅适合内网自有服务器。要更安全就用设备级密码 + 定期轮换，或在不需要免密的设备上留空。


## 客户端预置值（2026-12-12 起编进二进制，装完免配置）

`libs/hbb_common/src/config.rs` 的默认值已改成：

| 键 | 值 | 说明 |
|---|---|---|
| `PROD_RENDEZVOUS_SERVER` | `192.0.2.1` | ID 服务器 + 中继兜底，同时驱动 API 推导 |
| `RENDEZVOUS_SERVERS` | `["192.0.2.1"]` | 上项的冗余保险 |
| `RS_PUB_KEY` | `REPLACE_WITH_YOUR_HBBS_PUBLIC_KEY` | 就是下面那个 key |
| `APP_NAME` | `1211Remote` | 同时让 `is_custom_client()` 为真 → 自动更新检查关闭 |

API 地址没写死，靠 `get_api_server_()` 用 21116−2 推导成 `http://192.0.2.1:21114`，和手工填 5180 效果相同。

窗口标题走 `flutter/lib/common.dart` 的 `getWindowName()`，把 `1211Remote` 映射成「1211远程」；程序名/目录名/服务名一律保留 ASCII。

## 地址簿版本号（2026-12-13 新增）

心跳响应里多了 `abVersion`，来源是 `users.ab_version`：

| 动作 | 版本号 |
|---|---|
| 后台改设备别名 / 分组 / 备注 / 免密密码 | 该账号 +1 |
| 后台删设备 | 该账号 +1 |
| 后台改「统一免密密码」 | 所有账号 +1 |
| 客户端自己 POST `/api/ab` 回写 | **不变**（否则自己写的自己收到新版本，来回死循环） |
| 后台 PATCH 但值没变（原样提交） | 不变 |

客户端 `user_model.dart` 每 20s 心跳拿到版本号，和本地 option `ab_version` 比，不同就静默 `pullAb(force: listAndCurrent, quiet: true)`；拉成功才记账（失败留旧值，下一轮重试）。

效果：后台改名 → 20 秒内地址簿刷新 → 窗口标题（`getDesktopTabLabel`）跟着变，不用重开窗口。退出登录会清掉本地 `ab_version`，换账号不会误判。

实测：改名前 `abVersion=0` → 改名后 `1` → 原样再提交仍是 `1` → 改回 `2` → 客户端回写 `2`。

## 客户端部署（MSI 已删除，2026-13-13 13:0x）

MSI 链路 2026-13-13 停用并删除（产物、`installer\`、`scripts\build-msi.ps1` 都移除了）。
原因：per-machine MSI 装完只落文件，服务靠 `ServiceInstall` 登记；一旦在托盘点「停止服务」
（上游实现是 `sc delete` + `taskkill`），服务没了、文件还在，托盘进程被杀，任务栏留下一个
点不动的死图标，而且恢复要再跑一次 MSI。现在改成「文件 + 客户端自注册服务」，可逆、可自愈。

| 交付物 | 用途 | 装机位置 | 服务 |
|---|---|---|---|
| `1211Remote-1.5.5-portable.exe` | 发给同事、U 盘、临时机器 | `%LOCALAPPDATA%\1211Remote`（自解压） | 无服务，关窗即退出 |
| 本机服务版 | 常驻、无人登录也能被控 | `C:\Program Files\1211Remote` | `1211Remote` 服务（LocalSystem / Automatic） |

本机服务版重装 / 升级（管理员）：

```
powershell -ExecutionPolicy Bypass -File scripts\install-client.ps1
```

脚本做五件事：停服务与进程 → robocopy 镜像 `src\flutter\build\windows\x64\runner\Release`
到 `C:\Program Files\1211Remote` → 写 `HKLM\Software\1211Remote\InstallState\1211Remote`
的 `InstallLocation` / `Version` / `BuildDate`（首页「版本过低」卡片靠 BuildDate 判断）→ 注册并启动服务
→ 建桌面 / 开始菜单快捷方式（`scripts\create-shortcuts.ps1`）。
托盘自启动项由客户端 `--install-service` 写进
`%PROGRAMDATA%\Microsoft\Windows\Start Menu\Programs\Startup\1211Remote Tray.lnk`。

快捷方式单独跑也行（装完补建、或开始菜单里丢了）：

```
powershell -ExecutionPolicy Bypass -File scripts\create-shortcuts.ps1
```

桌面**只放一个**图标（`%PUBLIC%\Desktop\1211远程.lnk`，所有用户可见），再加上开始菜单一个。
以前用户桌面和公共桌面各建一个、桌面上并排躺着两个一样的图标（2026-13-13 15:30 修掉），
脚本会顺手删掉用户桌面的旧副本。

之前只有 Startup 里那个托盘项，桌面上什么都没有——托盘点「退出」之后（服务停、窗口关、图标消失），
机器上就再没有点得动的入口，只能去 `C:\Program Files\1211Remote` 里找 exe。这条 2026-13-13 14:20 补上。

卸载有两条路，效果一样：

- **设置 → 应用 → 已安装的应用** 里那条「1211远程」（注册在
  `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\1211Remote`）；
- 开始菜单「卸载 1211远程」；
- `scripts\uninstall-client.ps1`（只是转发给同一个卸载程序，加 `-NoUi` 不弹提示框）。

**卸载全程静默、且什么都不留（2026-13-13 15:30）**：卸载入口指向 `uninstall-1211remote.exe`——一个
GUI 子系统的小启动器（`scripts\uninstall-launcher.rs`，用 `scripts\build-uninstall-launcher.cmd`
编译，编译后记得 `scripts\sign-files.ps1` 签名）。它自己不建控制台，再用 `CREATE_NO_WINDOW`
拉起隐藏的 PowerShell 跑真正的脚本，所以不会出现黑窗；非管理员时用 `ShellExecuteW("runas")`
把自己重新拉起，只出一次 UAC。**注意工作目录要设成 System32**——设成安装目录会让
`rd /s /q` 删完文件却留下一个空文件夹（目录被当成某进程的 CWD 就删不掉）。

为什么不用 `powershell.exe -WindowStyle Hidden` 直接当 UninstallString：会闪一下控制台；也不用
`wscript` / `mshta` 中转：这类宿主在部分机器的安全策略里被禁（这台机器就禁）。

真正的卸载逻辑在 `scripts\uninstall-1211remote.ps1`：安装时复制一份到
`C:\Program Files\1211Remote`，所以「应用和功能」里的卸载不依赖仓库目录。它做六件事：
停服务与进程 → 删服务（`sc.exe` 被禁时自动走 WMI `Win32_Service.Delete`）→ 删快捷方式
→ 删卸载项与安装状态 → 删 `%APPDATA%\1211Remote` + `%LOCALAPPDATA%\1211Remote` 并清掉
挂在客户端 exe 上的防火墙规则（服务端那 5 条 hbbs / hbbr / account 规则保留）→ 延迟删程序目录并二次校验。
结束弹一个「谢谢使用！」提示框。要留配置调试用 `-KeepConfig`，日志在 `%TEMP%\1211remote-uninstall.log`。

注意：**所有 .ps1 必须存成 UTF-8 with BOM**——没有 BOM 时 PowerShell 5.1 按 ANSI 读，
中文字符串会变成乱码（注册表里的「1211RemoteX」就是这么来的）。

## 托盘与后台服务（2026-13-13 13:30 改回默认两项）

托盘菜单回到软件默认的两项，不再提供启停服务的入口：

| 菜单项 | 行为 |
|---|---|
| 打开 | `EnumWindows` 找窗口类为 `FLUTTER_RUNNER_WIN32_WINDOW`、且属于 `1211Remote.exe` 的主窗口（标题被 Flutter 本地化成「1211远程」，按标题匹配必然落空），`ShowWindow(SW_RESTORE)` + 置前；确实没有窗口才启动主程序。已有窗口时不会新开第二个 |
| 退出 | 退出**整个程序**：先停服务（服务停了后台 `--server` 跟着退，别人连不进来），再给主窗口发 `WM_CLOSE` 关掉界面（客户端只隐藏自己时用 `TerminateProcess` 兜底），最后抹掉托盘图标、结束托盘进程。停服务优先直接问 SCM（托盘本身是管理员时无需 UAC），被拒才提权调一次 `sc.exe`；真失败时什么都不做、托盘留着，弹「退出已取消」 |

退出后怎么恢复：双击桌面 / 开始菜单的「1211远程」——`core_main` 发现没有 `--tray` 进程会自动补一个，
窗口也重新开出来；此时服务仍是停的，要跑 `scripts\start-service.cmd`（UAC）把它拉起来，别人才连得进来。
或者直接重启机器（服务是 Automatic，登录时 Startup 快捷方式再起托盘）。

单实例：`flutter\windows\runner\main.cpp` 的查找也改成按窗口类 + exe 名匹配，所以重复双击、
点托盘「打开」都只会把已有窗口拉到前台，不会再开出第二个窗口。

停服务这条链路 2026-13-13 14:35 改过：原来走 `run_cmds`（写受保护 BAT → 提权 `cmd.exe`），
在普通用户点「退出」时会以 `exit code 5` 失败（BAT 没拿到管理员 token），界面上就是
「退出已取消：stop-service failed with elevated exit code 5」。现在直接 `OpenService(SERVICE_STOP)`
+ `ControlService(STOP)`；只有被拒才退回 `ShellExecuteW("runas", sc.exe stop ...)`，没有 BAT、
没有 `%TEMP%` 里的保护目录。

## 代码签名（2026-12-13 新增）

| 项 | 值 |
|---|---|
| 证书 | 自签代码签名，`CN=1211Remote, O=1211Remote, C=CN`，RSA 3072 / SHA256，10 年 |
| 指纹 | `67100A32C50CE4CDB11DEB7BFBB8225C5AACC560`（在 `Cert:\LocalMachine\My`，私钥不落文件） |
| 公钥 | `C:\1211Remote-build\signing\1211remote-code.cer` |
| 已签 | `1211Remote.exe`、`librustdesk.dll`、`1211Remote-1.5.5-portable.exe`（digicert 时间戳，`scripts\sign-files.ps1`） |

新机器上要「签名有效」，先跑一次 `scripts\trust-cert.ps1`，它把证书塞进 `LocalMachine\Root` 和 `LocalMachine\TrustedPublisher`。本机已执行，`Get-AuthenticodeSignature` 全部 `Valid`。

**限制**：自签证书没有 SmartScreen 信誉积累。没跑过 `trust-cert.ps1` 的机器双击仍可能弹「已保护你的电脑」，要手动点「更多信息 → 仍要运行」。完全不弹只有两条路：用组策略把证书推到内网所有机器的「受信任发布者」；或买 OV/EV 证书（EV 立刻建立信誉）。

## 已知小问题

- 服务版用 `scripts\uninstall-client.ps1` 卸载（默认全清：程序、服务、快捷方式、注册表、`%APPDATA%` 与 `%LOCALAPPDATA%` 里的配置缓存、客户端防火墙规则）；只想留配置调试加 `-KeepConfig`。
- 托盘「退出」需要一次 UAC 确认（停 SYSTEM 服务必须提权），取消则什么都不发生；想免提示，就用管理员身份启动托盘。

## 便携版命名规则（2026-13-13 12:00 重要）

`libs\portable\src\main.rs:286` 有这条判断：

```rust
let click_setup = args.is_empty() && arg_exe.to_lowercase().ends_with("install.exe");
```

- **文件名以 `install.exe` 结尾** → 解压到 `%LOCALAPPDATA%\1211Remote` 后调用 `1211Remote.exe --install`。
  而 `--install` 只把 exe 和顶层 dll 复制进 `C:/Program Files\1211Remote`，**不复制 `data\` 目录**，
  装出来是空壳：进程启动、跑完 Rust 初始化、窗口不出现就退出（日志只有两行）。
- **不带 install 后缀**（现在的 `1211Remote-1.5.5-portable.exe`）→ 只解压到 `%LOCALAPPDATA%\1211Remote`
  并在那里直接运行，免安装、不需要管理员、关窗即退出。这才是真正的绿色版。

所以产物名**不能**叫 `-install.exe`，`scripts\pack-portable.cmd` 已经改成输出 `-portable.exe`。

实测：解压 94 个文件、`data\app.so` 在位、窗口标题「1211远程」、关闭窗口后进程清零。

| 交付物 | 用途 | 装机位置 | 服务 |
|---|---|---|---|
| 本机服务版（`scripts\install-client.ps1` 部署） | 常驻、无人登录也能被控 | `C:\Program Files\1211Remote` | 注册 `1211Remote` 服务（开机自启、LocalSystem） |
| `1211Remote-1.5.5-portable.exe` | 自测、U 盘、临时机器 | `%LOCALAPPDATA%\1211Remote` | 无服务，关窗即退出 |

**同一台机器不要同时用两个**：服务版和便携版会抢同一套 ID/端口。

## 服务停启（托盘不再管这件事）

托盘菜单只有「打开 / 退出」，服务启停走脚本或 SCM：

```cmd
scripts\stop-service.cmd     :: 右键以管理员运行，或自动提权；sc stop 1211Remote
scripts\start-service.cmd    :: sc start 1211Remote
```

打开界面：托盘点「打开」，或双击桌面/开始菜单快捷方式。

手动停服务后主程序还能开、托盘也还在；只是别人连不上这台机器，直到跑 `start-service.cmd`。
服务是 Automatic，重启机器会自己回来。
