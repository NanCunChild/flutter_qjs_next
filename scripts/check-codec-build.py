#!/usr/bin/env python3
"""Exercise native codec build plumbing on Linux without Flutter or a codec."""

import ctypes
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from importlib.util import module_from_spec, spec_from_file_location


ROOT = Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True
SPEC = spec_from_file_location("native_symbols", ROOT / "scripts/check-native-symbols.py")
SYMBOLS = module_from_spec(SPEC)
SPEC.loader.exec_module(SYMBOLS)

CMAKE = """cmake_minimum_required(VERSION 3.10)
project(codec_build_probe LANGUAGES C CXX)
include("${QJS_ROOT}/cxx/quickjs.cmake")
set_target_properties(quickjs PROPERTIES POSITION_INDEPENDENT_CODE ON)
add_library(codec_probe SHARED ${QJS_FFI_SOURCES} probe.c probe.cpp)
set_target_properties(codec_probe PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_features(codec_probe PRIVATE cxx_std_17)
target_compile_definitions(codec_probe PRIVATE EXPECT_CODEC=${EXPECT_CODEC})
target_link_libraries(codec_probe PRIVATE quickjs)
set_property(TARGET codec_probe APPEND_STRING PROPERTY LINK_FLAGS " -Wl,--exclude-libs,ALL")
add_executable(codec_contract "${QJS_ROOT}/example/test/native/codec_contract_test.cpp")
target_compile_features(codec_contract PRIVATE cxx_std_17)
target_include_directories(codec_contract PRIVATE "${QJS_ROOT}/cxx")
target_compile_definitions(codec_contract PRIVATE EXPECT_CODEC=${EXPECT_CODEC})
target_link_libraries(codec_contract PRIVATE codec_probe)
add_executable(scrubbing_allocator "${QJS_ROOT}/example/test/native/scrubbing_allocator_test.cpp")
target_compile_features(scrubbing_allocator PRIVATE cxx_std_17)
target_link_libraries(scrubbing_allocator PRIVATE quickjs)
set_property(TARGET scrubbing_allocator APPEND_STRING PROPERTY LINK_FLAGS
    " -Wl,--wrap=free,--wrap=malloc,--wrap=JS_NewArrayBuffer,--wrap=JS_NewTypedArray")
enable_testing()
add_test(NAME codec_contract COMMAND codec_contract)
add_test(NAME scrubbing_allocator COMMAND scrubbing_allocator)
"""

# Compile in both C and C++: the bridge must inherit the exact same macro as
# QuickJS. Including the resolved file catches quoting bugs in paths with spaces.
PROBE = """#if EXPECT_CODEC
#ifndef QJS_CUSTOM_CODEC_HEADER
#error "codec macro was not forwarded to the consumer"
#endif
#include QJS_CUSTOM_CODEC_HEADER
#if CODEC_BUILD_PROBE != EXPECT_CODEC
#error "wrong codec header selected"
#endif
#else
#ifdef QJS_CUSTOM_CODEC_HEADER
#error "default builds must not define the codec macro"
#endif
#endif
"""


def run(command, env):
    result = subprocess.run(command, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f"{' '.join(map(str, command))}\n{result.stdout}")
    return result.stdout


def runtime_smoke(library):
    lib = ctypes.CDLL(str(library))
    pointer = ctypes.c_void_p
    lib.jsNewRuntime.argtypes = [pointer, ctypes.c_int64]
    lib.jsNewRuntime.restype = pointer
    lib.jsNewContext.argtypes = [pointer]
    lib.jsNewContext.restype = pointer
    lib.jsGetGlobalObject.argtypes = [pointer]
    lib.jsGetGlobalObject.restype = pointer
    lib.jsEval.argtypes = [pointer, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_char_p, ctypes.c_int32]
    lib.jsEval.restype = pointer
    lib.jsIsException.argtypes = [pointer]
    lib.jsIsException.restype = ctypes.c_int32
    lib.jsToInt64.argtypes = [pointer, pointer]
    lib.jsToInt64.restype = ctypes.c_int64
    lib.jsFreeValue.argtypes = [pointer, pointer, ctypes.c_int32]
    lib.jsFreeValue.restype = None
    lib.jsFreeContext.argtypes = [pointer]
    lib.jsFreeContext.restype = None
    lib.jsFreeRuntime.argtypes = [pointer]
    lib.jsFreeRuntime.restype = None
    runtime = lib.jsNewRuntime(None, 1000)
    if not runtime:
        raise RuntimeError("jsNewRuntime failed")
    context = None
    value = None
    global_object = None
    try:
        context = lib.jsNewContext(runtime)
        if not context:
            raise RuntimeError("jsNewContext failed")
        global_object = lib.jsGetGlobalObject(context)
        if not global_object or lib.jsIsException(global_object):
            raise RuntimeError("jsGetGlobalObject failed")
        source = b"(() => { const f = x => x * 2; return f(21); })()"
        value = lib.jsEval(context, source, len(source), b"codec-build-probe.js", 0)
        if not value or lib.jsIsException(value) or lib.jsToInt64(context, value) != 42:
            raise RuntimeError("default JavaScript evaluation failed")
    finally:
        if value:
            lib.jsFreeValue(context, value, 1)
        if global_object:
            lib.jsFreeValue(context, global_object, 1)
        if context:
            lib.jsFreeContext(context)
        lib.jsFreeRuntime(runtime)


def main():
    env = os.environ.copy()
    env.pop("FLUTTER_QJS_CUSTOM_CODEC_HEADER", None)
    with tempfile.TemporaryDirectory(prefix="qjs-codec-build-") as directory:
        work = Path(directory)
        source = work / "source"
        source.mkdir()
        (source / "CMakeLists.txt").write_text(CMAKE)
        (source / "probe.c").write_text(PROBE)
        (source / "probe.cpp").write_text(PROBE)
        header = source / "headers with spaces" / "codec probe.h"
        header.parent.mkdir()
        fixture = ROOT / "example/test/fixtures/build_codec_header.h"
        implementation = ("#ifdef QJS_CUSTOM_CODEC_IMPLEMENTATION\n"
                          f'#include "{fixture}"\n'
                          "#endif\n")
        header.write_text("#define CODEC_BUILD_PROBE 1\n" + implementation)
        alternate = source / "alternate.h"
        alternate.write_text("#define CODEC_BUILD_PROBE 2\n" + implementation)
        env_header = {**env, "FLUTTER_QJS_CUSTOM_CODEC_HEADER": str(header)}

        cases = [
            ("default-debug", "Debug", env, [], 0),
            ("environment-debug", "Debug", env_header, [], 1),
            ("cache-release", "Release", env_header,
             [f"-DFLUTTER_QJS_CUSTOM_CODEC_HEADER={alternate}"], 2),
            ("cache-disabled", "Debug", env_header,
             ["-DFLUTTER_QJS_CUSTOM_CODEC_HEADER="], 0),
        ]
        for name, config, case_env, options, expected in cases:
            print(f"Checking {name}...", flush=True)
            build = work / name
            run(["cmake", "-S", str(source), "-B", str(build), "-G", "Ninja",
                 f"-DQJS_ROOT={ROOT}", f"-DCMAKE_BUILD_TYPE={config}",
                 f"-DEXPECT_CODEC={expected}", *options], case_env)
            run(["cmake", "--build", str(build), "--parallel", "2"], case_env)
            library = build / "libcodec_probe.so"
            SYMBOLS.check_symbols(library)
            runtime_smoke(library)
            run(["ctest", "--test-dir", str(build), "--output-on-failure", "--timeout", "15"], case_env)
            print("  Module hook contract and scrubbing allocator checks passed", flush=True)

        # Exercise relative CMake paths, which resolve against CMAKE_SOURCE_DIR.
        run(["cmake", "-S", str(source), "-B", str(work / "relative"), "-G", "Ninja",
             f"-DQJS_ROOT={ROOT}", "-DEXPECT_CODEC=1",
             "-DFLUTTER_QJS_CUSTOM_CODEC_HEADER=headers with spaces/codec probe.h"], env)

        for name, path in [("missing", source / "missing.h"), ("directory", header.parent),
                           ("semicolon", source / "semi;colon.h"),
                           ("quote", source / 'quoted"header.h'),
                           ("newline", source / "line\nbreak.h")]:
            if name not in ("missing", "directory"):
                path.touch()
            result = subprocess.run(
                ["cmake", "-S", str(source), "-B", str(work / name), "-G", "Ninja",
                 f"-DQJS_ROOT={ROOT}", f"-DFLUTTER_QJS_CUSTOM_CODEC_HEADER={path}"],
                env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            )
            diagnostic = "must name an existing file" if name in ("missing", "directory") else "unsupported characters"
            if result.returncode == 0 or diagnostic not in result.stdout:
                raise RuntimeError(f"{name} header was not rejected at configure time:\n{result.stdout}")
        print("Codec build plumbing checks passed (Debug/Release, C/C++, paths, defaults, overrides).")


if __name__ == "__main__":
    main()
