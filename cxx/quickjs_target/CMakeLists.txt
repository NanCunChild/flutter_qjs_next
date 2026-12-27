# Isolated directory scope for the QuickJS static library target so MSVC Debug
# C-flag adjustments never mutate the caller's CMAKE_C_FLAGS_DEBUG, and no
# cmake_minimum_required() / project() call resets caller policies (e.g. CMP0091)
# or clobbers PROJECT_NAME.
enable_language(C)

set(QUICK_JS_LIB_DIR "${CMAKE_CURRENT_LIST_DIR}/../quickjs")
file(STRINGS "${QUICK_JS_LIB_DIR}/VERSION.txt" QUICKJS_VERSION)

add_library(quickjs STATIC
    "${QUICK_JS_LIB_DIR}/cutils.c"
    "${QUICK_JS_LIB_DIR}/libregexp.c"
    "${QUICK_JS_LIB_DIR}/libunicode.c"
    "${QUICK_JS_LIB_DIR}/quickjs.c"
    "${QUICK_JS_LIB_DIR}/dtoa.c"
)

# Hide upstream functions at compilation, including when this archive is
# linked into a shared library whose own sources already use hidden visibility.
set_target_properties(quickjs PROPERTIES C_VISIBILITY_PRESET hidden)
if(NOT "${FLUTTER_QJS_CUSTOM_CODEC_HEADER}" STREQUAL "")
    target_compile_definitions(quickjs PUBLIC
        "QJS_CUSTOM_CODEC_HEADER=\"${FLUTTER_QJS_CUSTOM_CODEC_HEADER}\"")
endif()
target_compile_options(quickjs PRIVATE "-DCONFIG_VERSION=\"${QUICKJS_VERSION}\"")
# DUMP_LEAKS enables runtime leak detection asserts; only in Debug builds.
target_compile_options(quickjs PRIVATE "$<$<CONFIG:Debug>:-DDUMP_LEAKS>")
# Ensure non-Debug GCC/Clang/AppleClang builds (notably Android NDK) optimize
# QuickJS at -O3.
target_compile_options(quickjs PRIVATE
    "$<$<AND:$<NOT:$<CONFIG:Debug>>,$<OR:$<C_COMPILER_ID:GNU>,$<C_COMPILER_ID:Clang>,$<C_COMPILER_ID:AppleClang>>>:-O3>")

if(MSVC)
    # Match Flutter Windows's dynamic CRT (/MDd in Debug, /MD in Profile/Release)
    # under both CMP0091=NEW and legacy CMP0091=OLD projects where
    # CMAKE_C_FLAGS_PROFILE may have been copied from an empty
    # CMAKE_C_FLAGS_RELEASE before C was enabled.
    set_target_properties(quickjs PROPERTIES
        MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>DLL")
    set(_qjs_cmp0091 "")
    if(POLICY CMP0091)
        cmake_policy(GET CMP0091 _qjs_cmp0091)
    endif()
    if(NOT "${_qjs_cmp0091}" STREQUAL "NEW" AND
       NOT "${CMAKE_C_FLAGS_PROFILE}" MATCHES "(^| )[/-]M[DT]")
        target_compile_options(quickjs PRIVATE "$<$<CONFIG:Profile>:/MD>")
    endif()
    # Ensure assertions are compiled out in Profile/Release even if
    # CMAKE_C_FLAGS_PROFILE was empty when the parent project enabled only CXX.
    target_compile_definitions(quickjs PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")

    # In MSVC Debug (/Od /RTC1), QuickJS's giant JS_CallInternal switch
    # allocates every case branch's locals simultaneously with RTC guard
    # padding (~30 KiB per JS frame), causing ~8-deep JS calls (e.g. Web
    # Streams / fetch / console.inspect) to overflow Windows's 256 KiB
    # QuickJS stack limit. Strip /RTC* and /Od inside this isolated directory
    # scope only and optimize quickjs at /O2 (keeping MinSizeRel's /O1).
    string(REGEX REPLACE "(^| )[/-]RTC[^ ]*" " " _qjs_c_flags_debug "${CMAKE_C_FLAGS_DEBUG}")
    string(REGEX REPLACE "(^| )[/-]Od( |$)" " " _qjs_c_flags_debug "${_qjs_c_flags_debug}")
    string(REGEX REPLACE "(^| )[/-]Ob0( |$)" " " _qjs_c_flags_debug "${_qjs_c_flags_debug}")
    string(STRIP "${_qjs_c_flags_debug}" _qjs_c_flags_debug)
    set(CMAKE_C_FLAGS_DEBUG "${_qjs_c_flags_debug}")
    target_compile_options(quickjs PRIVATE "$<$<NOT:$<CONFIG:MinSizeRel>>:/O2>")
    # https://github.com/ekibun/flutter_qjs/issues/7
    target_compile_options(quickjs PRIVATE "/Oi-")
    # Atomics.* is built on <stdatomic.h>, which MSVC only provides in C11
    # mode, behind /experimental:c11atomics as of Visual Studio 17.14.
    target_compile_options(quickjs PRIVATE "/std:c11" "/experimental:c11atomics")
    # QuickJS is written for GCC/Clang; silence upstream narrowing/signedness/CRT warnings.
    target_compile_options(quickjs PRIVATE "/wd4244" "/wd4267" "/wd4018" "/wd4146" "/wd4334")
    target_compile_definitions(quickjs PRIVATE _CRT_SECURE_NO_WARNINGS)
endif()
