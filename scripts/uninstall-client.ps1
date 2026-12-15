<#
1211Remote 客户端卸载（仓库版，转发给独立卸载程序）

真正的卸载逻辑在 `uninstall-1211remote.ps1`（安装时会复制一份到
C:\Program Files\1211Remote，供「设置 → 应用」调用）。这里只做转发，避免两份实现走偏。

用法（管理员 PowerShell）：
  powershell -ExecutionPolicy Bypass -File scripts\uninstall-client.ps1
默认连 %APPDATA% / %LOCALAPPDATA% 里的配置和缓存一起删；要留着调试加 -KeepConfig。
#>
param(
    [string]$Target = "$env:ProgramFiles\1211Remote",
    [switch]$KeepConfig,
    [switch]$NoUi
)
& (Join-Path $PSScriptRoot 'uninstall-1211remote.ps1') -Target $Target -KeepConfig:$KeepConfig -NoUi:$NoUi
