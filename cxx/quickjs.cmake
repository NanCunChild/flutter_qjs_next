set(CXX_LIB_DIR ${CMAKE_CURRENT_LIST_DIR})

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

# Build the QuickJS static library in an isolated subdirectory scope so no
# policy reset, project() override, or MSVC C-flag rewrite leaks to the caller.
if(NOT TARGET quickjs)
    add_subdirectory("${CXX_LIB_DIR}/quickjs_target"
        "${CMAKE_CURRENT_BINARY_DIR}/quickjs_target")
endif()
