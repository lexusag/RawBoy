#!/usr/bin/env python3
"""Generates WN.1 fixtures, runs rawboy_harness, and verifies bit-identical SHA-256 hashes against expected_hashes.txt."""

import subprocess
import sys
import tempfile
from pathlib import Path


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} <path-to-rawboy_harness>", file=sys.stderr)
        return 2

    harness = Path(sys.argv[1]).resolve()
    here = Path(__file__).resolve().parent
    expected_path = here / "expected_hashes.txt"
    expected: dict[str, tuple[str, str]] = {}
    for line in expected_path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        name, dims, digest = line.split("\t")
        expected[name] = (dims, digest)

    with tempfile.TemporaryDirectory(prefix="rawboy-wn1-") as tmp:
        subprocess.run([sys.executable, str(here / "gen_fixtures.py"), tmp], check=True)
        proc = subprocess.run([str(harness), tmp], capture_output=True, text=True)
        sys.stdout.write(proc.stdout)
        sys.stderr.write(proc.stderr)
        if proc.returncode != 0:
            print(f"ERROR: harness exited with code {proc.returncode}", file=sys.stderr)
            return proc.returncode

    actual: dict[str, tuple[str, str]] = {}
    for line in proc.stdout.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) < 4:
            print(f"ERROR: unexpected harness line: {line}", file=sys.stderr)
            return 1
        actual[parts[0]] = (parts[1], parts[3])

    ok = True
    for name, (exp_dims, exp_hash) in expected.items():
        if name not in actual:
            print(f"MISMATCH: missing {name} from harness output", file=sys.stderr)
            ok = False
            continue
        act_dims, act_hash = actual[name]
        if (act_dims, act_hash) != (exp_dims, exp_hash):
            print(
                f"MISMATCH for {name}: expected ({exp_dims}, {exp_hash}), got ({act_dims}, {act_hash})",
                file=sys.stderr,
            )
            ok = False

    if not ok:
        return 1
    print(f"OK: all {len(expected)} fixture hashes match bit-identically.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
