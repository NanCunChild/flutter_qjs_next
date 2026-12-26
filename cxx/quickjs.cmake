cmake_minimum_required(VERSION 3.10)
set(CXX_LIB_DIR ${CMAKE_CURRENT_LIST_DIR})
set(CMAKE_CXX_STANDARD 17)

# An explicit cache value (including an empty one) takes precedence over the
# environment. Consumers inherit the definition by linking against quickjs.
if(NOT DEFINED FLUTTER_QJS_CUSTOM_CODEC_HEADER)
    set(FLUTTER_QJS_CUSTOM_CODEC_HEADER "$ENV{FLUTTER_QJS_CUSTOM_CODEC_HEADER}")
endif()
set(QJS_CUSTOM_CODEC_HEADER_PATH "")
if(NOT "${FLUTTER_QJS_CUSTOM_CODEC_HEADER}" STREQUAL "")
    get_filename_component(QJS_CUSTOM_CODEC_HEADER_PATH
        "${FLUTTER_QJS_CUSTOM_CODEC_HEADER}" ABSOLUTE
        BASE_DIR "${CMAKE_SOURCE_DIR}")
    if(NOT EXISTS "${QJS_CUSTOM_CODEC_HEADER_PATH}" OR
       IS_DIRECTORY "${QJS_CUSTOM_CODEC_HEADER_PATH}")
        message(FATAL_ERROR
            "FLUTTER_QJS_CUSTOM_CODEC_HEADER must name an existing file: ${QJS_CUSTOM_CODEC_HEADER_PATH}")
    endif()
    # Quotes, list separators and newlines cannot be safely forwarded through
    # every supported build system. Spaces in paths are supported.
    if("${QJS_CUSTOM_CODEC_HEADER_PATH}" MATCHES "[\";\r\n]")
        message(FATAL_ERROR
            "FLUTTER_QJS_CUSTOM_CODEC_HEADER contains unsupported characters")
    endif()
endif()
# Resolve before assigning the FILEPATH type: CMake otherwise converts a
# relative, untyped -D value against the process cwd instead of the source dir.
set(FLUTTER_QJS_CUSTOM_CODEC_HEADER "${QJS_CUSTOM_CODEC_HEADER_PATH}"
    CACHE FILEPATH "Optional host-provided QuickJS codec header" FORCE)

# Native bridge translation units, shared by every platform's plugin target
# (Android / Linux / Windows CMake and the codec build probe). The Apple
# Swift Package and CocoaPods builds compile every cxx/*.cpp automatically.
set(QJS_FFI_SOURCES
    ${CXX_LIB_DIR}/ffi.cpp
    ${CXX_LIB_DIR}/ffi_eval_cache.cpp
    ${CXX_LIB_DIR}/ffi_fast_bridge.cpp
    ${CXX_LIB_DIR}/ffi_host_channel.cpp
    ${CXX_LIB_DIR}/ffi_metrics.cpp
    ${CXX_LIB_DIR}/ffi_module_slot.cpp
    ${CXX_LIB_DIR}/ffi_pool.cpp
    ${CXX_LIB_DIR}/ffi_web_natives.cpp
)

# quickjs
set(QUICK_JS_LIB_DIR ${CXX_LIB_DIR}/quickjs)
file (STRINGS "${QUICK_JS_LIB_DIR}/VERSION.txt" QUICKJS_VERSION)
add_library(quickjs STATIC
    ${QUICK_JS_LIB_DIR}/cutils.c
    ${QUICK_JS_LIB_DIR}/libregexp.c
    ${QUICK_JS_LIB_DIR}/libunicode.c
    ${QUICK_JS_LIB_DIR}/quickjs.c
    ${QUICK_JS_LIB_DIR}/dtoa.c
)

project(quickjs LANGUAGES C)
# Hide upstream functions at compilation, including when this archive is
# linked into a shared library whose own sources already use hidden visibility.
set_target_properties(quickjs PROPERTIES C_VISIBILITY_PRESET hidden)
if(NOT "${FLUTTER_QJS_CUSTOM_CODEC_HEADER}" STREQUAL "")
    target_compile_definitions(quickjs PUBLIC
        "QJS_CUSTOM_CODEC_HEADER=\"${QJS_CUSTOM_CODEC_HEADER_PATH}\"")
endif()
target_compile_options(quickjs PRIVATE "-DCONFIG_VERSION=\"${QUICKJS_VERSION}\"")
# DUMP_LEAKS enables runtime leak detection asserts; only in Debug builds.
target_compile_options(quickjs PRIVATE "$<$<CONFIG:Debug>:-DDUMP_LEAKS>")
# Ensure non-Debug GCC/Clang/AppleClang builds (notably Android NDK) optimize
# QuickJS at -O3.
target_compile_options(quickjs PRIVATE
    "$<$<AND:$<NOT:$<CONFIG:Debug>>,$<OR:$<C_COMPILER_ID:GNU>,$<C_COMPILER_ID:Clang>,$<C_COMPILER_ID:AppleClang>>>:-O3>")

if(MSVC)
    # In MSVC Debug (/Od /RTC1), QuickJS's giant JS_CallInternal switch
    # allocates every case branch's locals simultaneously with RTC guard
    # padding (~30 KiB per JS frame), causing ~8-deep JS calls (e.g. Web
    # Streams / fetch / console.inspect) to overflow Windows's 256 KiB
    # QuickJS stack limit. Strip /RTC* and /Od from quickjs's Debug C flags
    # and optimize quickjs at /O2 across configs (preserving /Zi debug
    # symbols, /MDd Debug CRT, and DUMP_LEAKS). Also covers Flutter Profile
    # builds where CMAKE_C_FLAGS_PROFILE may be empty before LANGUAGES C.
    string(REGEX REPLACE "(^| )[/-]RTC[^ ]*" " " _qjs_c_flags_debug "${CMAKE_C_FLAGS_DEBUG}")
    string(REGEX REPLACE "(^| )[/-]Od( |$)" " " _qjs_c_flags_debug "${_qjs_c_flags_debug}")
    string(REGEX REPLACE "(^| )[/-]Ob0( |$)" " " _qjs_c_flags_debug "${_qjs_c_flags_debug}")
    string(STRIP "${_qjs_c_flags_debug}" _qjs_c_flags_debug)
    set(CMAKE_C_FLAGS_DEBUG "${_qjs_c_flags_debug}")
    target_compile_options(quickjs PRIVATE "/O2")
    # https://github.com/ekibun/flutter_qjs/issues/7
    target_compile_options(quickjs PRIVATE "/Oi-")
    # Atomics.* is built on <stdatomic.h>, which MSVC only provides in C11
    # mode, behind /experimental:c11atomics as of Visual Studio 17.14.
    target_compile_options(quickjs PRIVATE "/std:c11" "/experimental:c11atomics")
    # QuickJS is written for GCC/Clang; silence upstream narrowing/signedness/CRT warnings.
    target_compile_options(quickjs PRIVATE "/wd4244" "/wd4267" "/wd4018" "/wd4146" "/wd4334")
    target_compile_definitions(quickjs PRIVATE _CRT_SECURE_NO_WARNINGS)
endif()
