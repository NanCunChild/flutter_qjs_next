#!/usr/bin/env python3
"""Build a standalone native flutter_qjs_next shared library for Dart/Flutter tests.

Compiles QuickJS + all FFI bridge translation units directly from
`cxx/quickjs.cmake` (${QJS_FFI_SOURCES}) without linking the Flutter desktop
engine, enabling `flutter test` across Linux (x64/arm64), macOS (arm64/x64),
and Windows (x64/arm64).
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True

CMAKE_TEMPLATE = """cmake_minimum_required(VERSION 3.15)
project(flutter_qjs_next_test_lib LANGUAGES C CXX)

include("${QJS_ROOT}/cxx/quickjs.cmake")
enable_language(CXX)

add_compile_options("$<$<CXX_COMPILER_ID:MSVC>:/utf-8>")
set_target_properties(quickjs PROPERTIES POSITION_INDEPENDENT_CODE ON)

find_package(Threads REQUIRED)

add_library(flutter_qjs_next_plugin SHARED ${QJS_FFI_SOURCES})
set_target_properties(flutter_qjs_next_plugin PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    C_VISIBILITY_PRESET hidden
)

if(MSVC)
    target_compile_features(flutter_qjs_next_plugin PRIVATE cxx_std_20)
    target_compile_options(flutter_qjs_next_plugin PRIVATE /wd4576 /wd4244)
else()
    target_compile_features(flutter_qjs_next_plugin PRIVATE cxx_std_17)
endif()

if(WIN32)
    set_target_properties(flutter_qjs_next_plugin PROPERTIES PREFIX "")
endif()

target_link_libraries(flutter_qjs_next_plugin PRIVATE quickjs Threads::Threads)

if(UNIX AND NOT APPLE)
    target_link_libraries(flutter_qjs_next_plugin PRIVATE m dl)
    set_property(TARGET flutter_qjs_next_plugin APPEND_STRING PROPERTY LINK_FLAGS
        " -Wl,--exclude-libs,ALL")
endif()
"""


def default_library_filename() -> str:
    if sys.platform == "win32":
        return "flutter_qjs_next_plugin.dll"
    if sys.platform == "darwin":
        return "libflutter_qjs_next_plugin.dylib"
    return "libflutter_qjs_next_plugin.so"


def normalize_config(raw: str) -> str:
    lowered = raw.strip().lower()
    if lowered == "debug":
        return "Debug"
    if lowered == "release":
        return "Release"
    raise argparse.ArgumentTypeError(
        f"Unsupported config '{raw}' (expected Debug or Release)"
    )


def find_built_library(build_dir: Path, filename: str, config: str) -> Path:
    candidates = [
        build_dir / filename,
        build_dir / config / filename,
        build_dir / "Release" / filename,
        build_dir / "Debug" / filename,
    ]
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    for match in build_dir.rglob(filename):
        if match.is_file():
            return match
    raise RuntimeError(f"Built library '{filename}' not found under {build_dir}")


def run_cmd(cmd: list[str], quiet: bool) -> None:
    if quiet:
        res = subprocess.run(
            cmd,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        if res.returncode != 0:
            sys.stderr.write(res.stdout)
            raise RuntimeError(f"Command failed ({res.returncode}): {' '.join(cmd)}")
    else:
        subprocess.run(cmd, check=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--config",
        type=normalize_config,
        default="Debug",
        help="CMake build configuration: Debug (default) or Release.",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=None,
        help=(
            "Destination path for the built shared library "
            "(defaults to FLUTTER_QJS_NEXT_TEST_LIB or build/test-lib/<platform-lib>)."
        ),
    )
    parser.add_argument(
        "--arch",
        default=None,
        help="Optional target architecture override (e.g. x64, arm64).",
    )
    parser.add_argument(
        "--generator",
        default=None,
        help="Optional CMake generator override (e.g. Ninja).",
    )
    parser.add_argument(
        "--clean",
        action="store_true",
        help="Delete the cached CMake build directory before configuring.",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="Suppress CMake build chatter and print only the output library path.",
    )
    args = parser.parse_args()

    filename = default_library_filename()
    env_output = os.environ.get("FLUTTER_QJS_NEXT_TEST_LIB", "").strip()
    if args.output is not None:
        output_path = args.output.resolve()
    elif env_output:
        output_path = Path(env_output).resolve()
    else:
        output_path = (ROOT / "build" / "test-lib" / filename).resolve()

    arch_tag = args.arch or "host"
    work_root = ROOT / "build" / "test-lib" / f".cmake-{sys.platform}-{arch_tag}-{args.config.lower()}"
    src_dir = work_root / "src"
    build_dir = work_root / "build"

    if args.clean and work_root.exists():
        shutil.rmtree(work_root)

    src_dir.mkdir(parents=True, exist_ok=True)
    cmake_lists = src_dir / "CMakeLists.txt"
    if not cmake_lists.exists() or cmake_lists.read_text(encoding="utf-8") != CMAKE_TEMPLATE:
        cmake_lists.write_text(CMAKE_TEMPLATE, encoding="utf-8")

    qjs_root_cmake = ROOT.as_posix()
    generator = args.generator
    if generator is None and sys.platform != "win32" and shutil.which("ninja"):
        generator = "Ninja"

    is_vs_multiconfig = sys.platform == "win32" and (
        generator is None or "Visual Studio" in generator
    )
    configure_cmd = [
        "cmake",
        "-S",
        str(src_dir),
        "-B",
        str(build_dir),
        f"-DQJS_ROOT={qjs_root_cmake}",
    ]
    if not is_vs_multiconfig:
        configure_cmd.append(f"-DCMAKE_BUILD_TYPE={args.config}")

    if generator:
        configure_cmd.extend(["-G", generator])

    if args.arch:
        if sys.platform == "darwin":
            arch_map = {"x64": "x86_64", "x86_64": "x86_64", "arm64": "arm64", "aarch64": "arm64"}
            configure_cmd.append(f"-DCMAKE_OSX_ARCHITECTURES={arch_map.get(args.arch.lower(), args.arch)}")
        elif sys.platform == "win32" and (generator is None or "Visual Studio" in generator):
            arch_map = {"x64": "x64", "x86_64": "x64", "arm64": "ARM64", "aarch64": "ARM64"}
            configure_cmd.extend(["-A", arch_map.get(args.arch.lower(), args.arch)])

    run_cmd(configure_cmd, quiet=args.quiet)

    jobs = str(max(2, os.cpu_count() or 2))
    build_cmd = [
        "cmake",
        "--build",
        str(build_dir),
        "--config",
        args.config,
        "--parallel",
        jobs,
    ]
    run_cmd(build_cmd, quiet=args.quiet)

    built_lib = find_built_library(build_dir, filename, args.config)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    if built_lib.resolve() != output_path:
        shutil.copy2(built_lib, output_path)

    print(output_path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
