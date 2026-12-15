# 同 x64-windows-static.cmake：host 依赖（aom/ffmpeg 等）也要能拿到 INCLUDE/LIB。
set(VCPKG_TARGET_ARCHITECTURE x64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE dynamic)
set(VCPKG_ENV_PASSTHROUGH INCLUDE LIB IncludePath LibraryPath)
