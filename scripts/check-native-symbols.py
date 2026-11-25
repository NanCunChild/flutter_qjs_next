#!/usr/bin/env python3
"""Check the public FFI and hidden QuickJS symbols in Linux/Android ELF files."""

import argparse
import os
from pathlib import Path
import re
import subprocess


def check_symbols(library: Path, nm: str = "nm") -> None:
    root = Path(__file__).resolve().parent.parent
    declarations = (root / "cxx/ffi.h").read_text()
    required = set(re.findall(
        r"^\s*DLLEXPORT\s+[^;]+?\b(\w+)\s*\(", declarations, re.MULTILINE
    ))
    if not required:
        raise RuntimeError("no DLLEXPORT declarations found in cxx/ffi.h")
    output = subprocess.check_output(
        [nm, "-D", "--defined-only", "--format=posix", str(library)], text=True
    )
    exported = {line.split()[0].split("@")[0] for line in output.splitlines() if line.strip()}
    missing = required - exported
    leaked = {name for name in exported if name.startswith(("JS_", "__JS_", "qjs_custom_"))}
    if missing or leaked:
        problems = []
        if missing:
            problems.append("missing FFI exports: " + ", ".join(sorted(missing)))
        if leaked:
            problems.append("exported engine internals: " + ", ".join(sorted(leaked)))
        raise RuntimeError(f"{library}: " + "; ".join(problems))
    print(f"{library}: {len(required)} FFI exports intact; no engine / codec bridge exports", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("libraries", nargs="+", type=Path)
    parser.add_argument("--nm", default=os.environ.get("NM", "nm"))
    args = parser.parse_args()
    try:
        for library in args.libraries:
            check_symbols(library, args.nm)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")
