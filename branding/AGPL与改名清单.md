# AGPL 合规与改名清单

> 前提：安装包会发给同事，属于 AGPL-3.0 意义上的「分发」，以下步骤不是可选项。

## 一、法律上必须做的三件事

1. **改名换标**。RustDesk 的名称和图标是商标，二开不得沿用。产品名、进程名、安装目录、窗口标题、关于页全部替换。
2. **保留版权与许可证**。不删 `LICENSE`、不删源文件头部的版权声明、不删第三方组件的许可证文件。关于页加一句「本软件基于 RustDesk（AGPL-3.0）修改」。
3. **提供源码获取途径**。向每一位拿到安装包的同事，给出可获取完整对应源码的方式（内部 Git 地址 + 只读权限即可）。建议在安装包内附 `NOTICE.txt` 写明仓库地址与获取方式。

> 只在自己机器上用不触发这些义务。一旦发出去就触发。

## 二、本项目的替换值（已定）

| 位置 | 原值 | 新值 |
|---|---|---|
| 显示名 / 窗口标题 / 关于页 | RustDesk | **1211远程** |
| 程序名 / 进程名 | rustdesk | **1211Remote** |
| 可执行文件 | rustdesk.exe | **1211Remote.exe** |
| Windows 服务名 | rustdesk | **1211RemoteSvc** |
| 安装目录 | `C:\Program Files\RustDesk` | `C:\Program Files\1211Remote` |
| 注册表根 | `HKLM\SOFTWARE\RustDesk` | `HKLM\SOFTWARE\1211Remote` |
| 域名标识 | `com.rustdesk` | `com.<公司域名>.remote1211` |
| 默认 ID/中继服务器 | `rs-ny.rustdesk.com` 等 | `192.0.2.1`（脱敏占位符，部署时替换） |
| API 服务器 | 官方 | `http://192.0.2.1:5180`（脱敏占位符） |
| 更新检查 | 官方地址 | **关闭** |
| 帮助/官网链接 | rustdesk.com | 删除或指向内网文档 |

**一个必须注意的约束**：中文名只用在「给人看的地方」。程序名、服务名、目录名、注册表、包标识一律用 ASCII 的 `1211Remote`——数字加中文出现在文件名和命令行参数里，在安装脚本、日志、计划任务、组策略下发时都会踩编码坑。

Dart 包名（`pubspec.yaml` 的 `name`）保持原来的小写 ASCII 值不要动，那个字段不允许数字开头，改了会编译失败；显示名在 Flutter 的 `MaterialApp.title` 和 Windows 资源文件里改即可。

## 三、必改项

| 项目 | 位置 | 说明 |
|---|---|---|
| 产品名 | `res/msi/*.wxs`、`Cargo.toml`、Flutter 关于页 | 全部替换为新名字 |
| 图标 | `res/logo*.svg`、`res/icon.ico`、`flutter/assets/` | 换成自己的图标，别只换颜色 |
| 可执行文件名 | 构建产物命名 | 默认 `rustdesk.exe`，改成自己的 |
| 安装目录 / 注册表项 | `res/msi/`、Windows 平台代码 | 避免与官方版共存冲突 |
| Windows 服务名 | `src/platform/windows.rs` 附近 | 决定 `sc query` 显示什么 |
| 文件关联 / 开机启动项 | 同上 | |
| 默认服务器地址 | `libs/hbb_common/src/config.rs` | 指向自家 hbbs，别留官方默认 |
| **自动更新地址** | 更新检查相关代码 | **必须改或关掉**，否则客户端会引导升级到官方版，把你的定制覆盖掉 |
| 帮助/官网链接 | `src/lang/en.rs` 里的 `doc_*` 键 | 改成本地文档或删掉 |
| 签名证书主体 | 打包配置 | 用你们公司的名字 |

## 四、全局搜索关键词

改名时逐个搜索，命中处都要处理：

```sh
grep -rniI "rustdesk" --include="*.rs" --include="*.dart" --include="*.wxs" \
  --include="*.toml" --include="*.json" --include="*.yaml" --include="*.iss" . \
  | grep -v "^./target/"
```

重点确认这几类命中：
- `rustdesk.com` —— 官网、文档、更新检查
- `rustdesk-server` —— 服务器默认值
- `com.rustdesk` —— 反向域名、包标识
- `RustDesk` 出现在 UI 文案中的位置（`src/lang/*.rs`）

## 五、发布前自查

- [ ] `grep -ri "rustdesk"` 在成品安装包解压目录里搜不到品牌字样（许可证与 NOTICE 除外）
- [ ] 图标、窗口标题、任务栏名称、控制面板卸载项全部是新名字
- [ ] 关于页有 AGPL 声明与源码获取地址
- [ ] 自动更新不指向官方
- [ ] `LICENSE` 与第三方许可证随包分发
- [ ] 内部 Git 上有与发布版本完全对应的源码 tag
