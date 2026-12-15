// 1211Remote 卸载启动器
//
// 为什么需要它：直接让「设置 → 应用」跑 powershell.exe 会闪一个控制台/PowerShell 黑窗。
// 本程序是 GUI 子系统（无控制台），以 CREATE_NO_WINDOW 拉起隐藏的 PowerShell，
// 由 uninstall-1211remote.ps1 完成卸载并弹「卸载完成」提示框，全程零窗口。
//
// 编译（不需要 cargo）：
//   scripts\build-uninstall-launcher.cmd   （或 rustc -O --edition 2021 uninstall-launcher.rs -o ...）
//
// 提权：不用内嵌 requireAdministrator 清单（手工拼清单容易 side-by-side 报错），
// 改为运行时检测，非管理员就用 ShellExecuteW("runas") 把自己重新拉起 —— 只出一次 UAC。
#![windows_subsystem = "windows"]

use std::os::windows::process::CommandExt;
use std::process::Command;

const CREATE_NO_WINDOW: u32 = 0x0800_0000;
const SW_SHOWNORMAL: i32 = 1;

#[link(name = "user32")]
extern "system" {
    fn MessageBoxW(hwnd: *mut core::ffi::c_void, text: *const u16, caption: *const u16, utype: u32) -> i32;
}

#[link(name = "shell32")]
extern "system" {
    fn IsUserAnAdmin() -> i32;
    fn ShellExecuteW(
        hwnd: *mut core::ffi::c_void,
        operation: *const u16,
        file: *const u16,
        parameters: *const u16,
        directory: *const u16,
        show_cmd: i32,
    ) -> *mut core::ffi::c_void;
}


fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn popup(text: &str, title: &str) {
    unsafe {
        MessageBoxW(
            std::ptr::null_mut(),
            wide(text).as_ptr(),
            wide(title).as_ptr(),
            0x10 | 0x40000, // MB_ICONERROR | MB_TOPMOST
        );
    }
}

fn main() {
    let dir = match std::env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|d| d.to_path_buf()))
    {
        Some(d) => d,
        None => {
            popup("无法定位安装目录。", "1211远程");
            return;
        }
    };

    // 卸载要停服务、删 Program Files、写 HKLM —— 必须管理员。非管理员就静默提权。
    if unsafe { IsUserAnAdmin() } == 0 {
        let self_path = match std::env::current_exe() {
            Ok(p) => p.to_string_lossy().to_string(),
            Err(_) => {
                popup("无法定位卸载程序，请以管理员身份重新运行。", "1211远程");
                return;
            }
        };
        let dir_text = dir.to_string_lossy().to_string();
        let ret = unsafe {
            ShellExecuteW(
                std::ptr::null_mut(),
                wide("runas").as_ptr(),
                wide(&self_path).as_ptr(),
                wide("").as_ptr(),
                wide(&dir_text).as_ptr(),
                SW_SHOWNORMAL,
            )
        } as isize;
        if ret <= 32 {
            // 32 及以下都是失败，最常见的是用户在 UAC 上点了「否」
            popup(
                "卸载需要管理员权限，操作已取消。\n\n如果要卸载，请重新运行并在 UAC 提示中允许。",
                "1211远程",
            );
        }
        return;
    }

    let script = dir.join("uninstall-1211remote.ps1");
    if !script.is_file() {
        popup(
            "找不到 uninstall-1211remote.ps1，卸载无法继续。\n\n请重新安装客户端后再试。",
            "1211远程",
        );
        return;
    }

    let sysroot = std::env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".to_string());
    let powershell = format!("{}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", sysroot);

    // 工作目录绝不能设成安装目录：那个目录要被删除，只要还有进程把它当成 CWD，
    // rd /s /q 就只能删掉文件、留下一个空文件夹。
    let spawned = Command::new(powershell)
        .arg("-NoProfile")
        .arg("-ExecutionPolicy")
        .arg("Bypass")
        .arg("-WindowStyle")
        .arg("Hidden")
        .arg("-File")
        .arg(&script)
        .current_dir(format!("{}\\System32", sysroot))
        .creation_flags(CREATE_NO_WINDOW)
        .spawn();

    if let Err(e) = spawned {
        popup(
            &format!("无法启动卸载程序：{e}\n\n请检查系统是否禁用了 PowerShell。"),
            "1211远程",
        );
    }
}
