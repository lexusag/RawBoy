#!/usr/bin/env python3
"""Verifies that a built rawboy_native / rawboy_jpeg shared library exports only rb_* symbols."""

import re
import shutil
import subprocess
import sys
from pathlib import Path


def exported_symbols(lib: Path) -> list[str]:
    if lib.suffix.lower() == ".dll":
        objdump = shutil.which("llvm-objdump")
        if objdump:
            out = subprocess.check_output([objdump, "--private-headers", str(lib)], text=True)
            in_table = False
            syms: list[str] = []
            for line in out.splitlines():
                if "Export Table:" in line:
                    in_table = True
                    continue
                if in_table:
                    if line.strip().startswith("Ordinal"):
                        continue
                    m = re.match(r"^\s*\d+\s+0x[0-9a-fA-F]+\s+(\S+)", line)
                    if m:
                        syms.append(m.group(1))
                    elif syms and not line.strip():
                        break
            return syms
        dumpbin = shutil.which("dumpbin")
        if dumpbin:
            out = subprocess.check_output([dumpbin, "/NOLOGO", "/EXPORTS", str(lib)], text=True)
            syms = []
            for line in out.splitlines():
                m = re.match(r"^\s*\d+\s+[0-9A-Fa-f]+\s+[0-9A-Fa-f]+\s+(\S+)", line)
                if m:
                    syms.append(m.group(1))
            return syms
        raise RuntimeError("Neither llvm-objdump nor dumpbin found on PATH")

    out = subprocess.check_output(["nm", "-D", "--defined-only", str(lib)], text=True)
    syms = []
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[1] == "T":
            syms.append(parts[2])
    return syms


def main() -> int:
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} <lib>...", file=sys.stderr)
        return 2
    bad_total = 0
    for arg in sys.argv[1:]:
        lib = Path(arg)
        syms = exported_symbols(lib)
        if not syms:
            print(f"ERROR: {lib.name} exported 0 symbols", file=sys.stderr)
            return 1
        bad = [s for s in syms if not s.startswith("rb_")]
        print(f"{lib.name}: {len(syms)} exported symbols ({len(bad)} non-rb_*)")
        for s in bad:
            print(f"  UNEXPECTED EXPORT in {lib.name}: {s}", file=sys.stderr)
        bad_total += len(bad)
    return 0 if bad_total == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
