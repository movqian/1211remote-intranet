# 1211Remote: 本机 reg.exe 被安全策略禁用，vcvars64 无法探测 Windows SDK，
# vcpkg 又会重置构建进程的 INCLUDE/LIB，导致 cl 找不到 kernel32.lib。
# 这里沿用内置 triplet 语义，只补一条环境透传，把手工设置的 INCLUDE/LIB 带进构建。
# CRT 必须是 static：Rust 侧用 -Ctarget-feature=+crt-static，混用动态 CRT 的 obj
# 会在链接期出现 __imp_log1pf 之类的未解析符号。
set(VCPKG_TARGET_ARCHITECTURE x64)
set(VCPKG_CRT_LINKAGE static)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_ENV_PASSTHROUGH INCLUDE LIB IncludePath LibraryPath)
