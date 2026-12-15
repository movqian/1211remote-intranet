# NASM is required to build AOM
vcpkg_find_acquire_program(NASM)
get_filename_component(NASM_EXE_PATH ${NASM} DIRECTORY)
vcpkg_add_to_path(${NASM_EXE_PATH})

# Perl is required to build AOM
vcpkg_find_acquire_program(PERL)
get_filename_component(PERL_PATH ${PERL} DIRECTORY)
vcpkg_add_to_path(${PERL_PATH})

# 1211Remote 改动：本机网络无法访问 aomedia.googlesource.com（代理 502），
# vcpkg_from_git 必然失败。改用 Debian 源码镜像上的同版本 orig 包（清华 TUNA），
# 版本与上游 REF 03087864… 同为 3.14.1，原有补丁照旧应用。
vcpkg_download_distfile(AOM_ARCHIVE
    URLS "https://mirrors.tuna.tsinghua.edu.cn/debian/pool/main/a/aom/aom_3.14.1.orig.tar.xz"
    FILENAME "aom-3.14.1.tar.xz"
    SHA512 b64fcc59161f382d4c668bfd486fd33df2b7f3d8055625901b2202f115486f7cb78e95d4d2c085a0a6d82fabce68883cf171755bbede6af901a72ff3e195f8e2
)

if(DEFINED ENV{USE_AOM_391})
    set(AOM_CONFIG_PATH "lib/cmake/aom")
    vcpkg_extract_source_archive(
        SOURCE_PATH
        ARCHIVE "${AOM_ARCHIVE}"
        PATCHES
            aom-uninitialized-pointer-3.9.1.diff
            aom-avx2.diff
            aom-install.diff
    )
else()
    set(AOM_CONFIG_PATH "lib/cmake/AOM")
    vcpkg_extract_source_archive(
        SOURCE_PATH
        ARCHIVE "${AOM_ARCHIVE}"
        NO_REMOVE_ONE_LEVEL
        PATCHES
            aom-uninitialized-pointer.diff
    )
endif()

set(aom_target_cpu "")
if(VCPKG_TARGET_IS_UWP OR (VCPKG_TARGET_IS_WINDOWS AND VCPKG_TARGET_ARCHITECTURE MATCHES "^arm"))
    # UWP + aom's assembler files result in weirdness and build failures
    # Also, disable assembly on ARM and ARM64 Windows to fix compilation issues.
    set(aom_target_cpu "-DAOM_TARGET_CPU=generic")
endif()

if(VCPKG_TARGET_ARCHITECTURE STREQUAL "arm" AND VCPKG_TARGET_IS_LINUX)
  set(aom_target_cpu "-DENABLE_NEON=OFF")
endif()

vcpkg_cmake_configure(
    SOURCE_PATH ${SOURCE_PATH}
    OPTIONS
        ${aom_target_cpu}
        -DENABLE_DOCS=OFF
        -DENABLE_EXAMPLES=OFF
        -DENABLE_TESTDATA=OFF
        -DENABLE_TESTS=OFF
        -DENABLE_TOOLS=OFF
)

vcpkg_cmake_install()

vcpkg_copy_pdbs()

vcpkg_fixup_pkgconfig()

if(VCPKG_TARGET_IS_WINDOWS)
  vcpkg_replace_string("${CURRENT_PACKAGES_DIR}/lib/pkgconfig/aom.pc" " -lm" "")
  if(NOT VCPKG_BUILD_TYPE)
    vcpkg_replace_string("${CURRENT_PACKAGES_DIR}/debug/lib/pkgconfig/aom.pc" " -lm" "")
  endif()
endif()

# Move cmake configs
vcpkg_cmake_config_fixup(CONFIG_PATH ${AOM_CONFIG_PATH})

# Remove duplicate files
file(REMOVE_RECURSE ${CURRENT_PACKAGES_DIR}/debug/include
                    ${CURRENT_PACKAGES_DIR}/debug/share)

# Handle copyright
file(INSTALL ${SOURCE_PATH}/LICENSE DESTINATION ${CURRENT_PACKAGES_DIR}/share/${PORT} RENAME copyright)

vcpkg_fixup_pkgconfig()
