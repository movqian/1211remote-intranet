import 'dart:ffi' hide Size;

import 'package:ffi/ffi.dart';

import 'package:win32/win32.dart' as win32;

/// Get windows target build number.
///
/// [Note]
/// Please use this function wrapped with `Platform.isWindows`.
int getWindowsTargetBuildNumber_() {
  final rtlGetVersion = DynamicLibrary.open('ntdll.dll').lookupFunction<
      Void Function(Pointer<win32.OSVERSIONINFOEX>),
      void Function(Pointer<win32.OSVERSIONINFOEX>)>('RtlGetVersion');
  final osVersionInfo = _getOSVERSIONINFOEXPointer();
  rtlGetVersion(osVersionInfo);
  int buildNumber = osVersionInfo.ref.dwBuildNumber;
  calloc.free(osVersionInfo);
  return buildNumber;
}

/// Get Windows OS version pointer
///
/// [Note]
/// Please use this function wrapped with `Platform.isWindows`.
Pointer<win32.OSVERSIONINFOEX> _getOSVERSIONINFOEXPointer() {
  final pointer = calloc<win32.OSVERSIONINFOEX>();
  pointer.ref
    ..dwOSVersionInfoSize = sizeOf<win32.OSVERSIONINFOEX>()
    ..dwBuildNumber = 0
    ..dwMajorVersion = 0
    ..dwMinorVersion = 0
    ..dwPlatformId = 0
    ..szCSDVersion = ''
    ..wServicePackMajor = 0
    ..wServicePackMinor = 0
    ..wSuiteMask = 0
    ..wProductType = 0
    ..wReserved = 0;
  return pointer;
}

// ===========================================================================
// 被控提示条（1.5.8）：当前进程 Flutter 窗口的 Win32 辅助。
// 只在本机是 Windows 且由 CM 进程调用；其它平台不会触发这些顶层变量初始化。
// ===========================================================================

typedef _EnumWindowsProcNative = Int32 Function(IntPtr hWnd, IntPtr lParam);
typedef _EnumWindowsProcDart = int Function(int hWnd, int lParam);

final _user32Lib = DynamicLibrary.open('user32.dll');
final _kernel32Lib = DynamicLibrary.open('kernel32.dll');

final _enumWindows = _user32Lib.lookupFunction<
    Int32 Function(Pointer<NativeFunction<_EnumWindowsProcNative>>, IntPtr),
    int Function(
        Pointer<NativeFunction<_EnumWindowsProcNative>>, int)>('EnumWindows');
final _getWindowThreadProcessId = _user32Lib.lookupFunction<
    Uint32 Function(IntPtr, Pointer<Uint32>),
    int Function(int, Pointer<Uint32>)>('GetWindowThreadProcessId');
final _getClassNameA = _user32Lib.lookupFunction<
    Int32 Function(IntPtr, Pointer<Utf8>, Int32),
    int Function(int, Pointer<Utf8>, int)>('GetClassNameA');
final _showWindow = _user32Lib.lookupFunction<Int32 Function(IntPtr, Int32),
    int Function(int, int)>('ShowWindow');
final _setWindowPos = _user32Lib.lookupFunction<
    Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
    int Function(int, int, int, int, int, int, int)>('SetWindowPos');
final _getWindowLongPtr = _user32Lib.lookupFunction<
    IntPtr Function(IntPtr, Int32),
    int Function(int, int)>('GetWindowLongPtrW');
final _setWindowLongPtr = _user32Lib.lookupFunction<
    IntPtr Function(IntPtr, Int32, IntPtr),
    int Function(int, int, int)>('SetWindowLongPtrW');
final _getCurrentProcessId = _kernel32Lib.lookupFunction<Uint32 Function(),
    int Function()>('GetCurrentProcessId');

/// 找到当前进程的 Flutter 顶层窗口句柄（类名 FLUTTER_RUNNER_WIN32_WINDOW）。
/// CM 进程只有一个该窗口；找不到返回 0。
int findOwnFlutterWindowHwnd_() {
  final pid = _getCurrentProcessId();
  final result = calloc<IntPtr>();
  final buf = calloc<Uint8>(128).cast<Utf8>();
  try {
    result.value = 0;
    final callback = NativeCallable<_EnumWindowsProcNative>.isolateLocal(
        (int hwnd, int lParam) {
      final pidPtr = calloc<Uint32>();
      _getWindowThreadProcessId(hwnd, pidPtr);
      final sameProcess = pidPtr.value == pid;
      calloc.free(pidPtr);
      if (!sameProcess) return 1;
      final n = _getClassNameA(hwnd, buf, 128);
      if (n <= 0) return 1;
      if (buf.toDartString() == 'FLUTTER_RUNNER_WIN32_WINDOW') {
        result.value = hwnd;
        return 0;
      }
      return 1;
    }, exceptionalReturn: 1);
    _enumWindows(callback.nativeFunction, 0);
    callback.close();
    return result.value;
  } finally {
    calloc.free(buf);
    calloc.free(result);
  }
}

/// 把当前进程的 Flutter 窗口以「最小化到任务栏且不激活」方式显示。
/// 用于被控时把隐藏的 CM 窗口直接放到任务栏（不闪窗、不抢焦点），
/// 用户点任务栏按钮即可恢复完整连接管理窗口。
/// 返回是否成功找到并显示了窗口。
bool minimizeOwnWindowToTaskbarNoActivate_() {
  final hwnd = findOwnFlutterWindowHwnd_();
  if (hwnd == 0) return false;
  const swShowMinNoActive = 7; // SW_SHOWMINNOACTIVE
  _showWindow(hwnd, swShowMinNoActive);
  return true;
}

/// 切换当前进程窗口的任务栏按钮：
/// [tool] 为 true 时设为工具窗口（不占任务栏、不出现在 Alt+Tab），用于隐藏/提示条形态；
/// 为 false 时恢复普通窗口（完整连接管理界面需要任务栏按钮）。
void setOwnWindowToolTaskbar_(bool tool) {
  final hwnd = findOwnFlutterWindowHwnd_();
  if (hwnd == 0) return;
  const gwlExStyle = -20;
  const wsExToolWindow = 0x00000080;
  const wsExAppWindow = 0x00040000;
  final cur = _getWindowLongPtr(hwnd, gwlExStyle) & 0xFFFFFFFF;
  int ex;
  if (tool) {
    ex = (cur | wsExToolWindow) & ~wsExAppWindow;
  } else {
    ex = (cur & ~wsExToolWindow) | wsExAppWindow;
  }
  ex &= 0xFFFFFFFF;
  _setWindowLongPtr(hwnd, gwlExStyle, ex);
  const swpNoSize = 0x0001;
  const swpNoMove = 0x0002;
  const swpNoZOrder = 0x0004;
  const swpNoActivate = 0x0010;
  const swpFrameChanged = 0x0020;
  _setWindowPos(
      hwnd,
      0,
      0,
      0,
      0,
      0,
      swpNoSize |
          swpNoMove |
          swpNoZOrder |
          swpNoActivate |
          swpFrameChanged);
}
