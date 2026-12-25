"""Prewarm Zig's package cache for the explicitly enabled Epoch backend.

Use the immutable URL and content hash from the manifest, not a floating
branch or patched source. This handles Zig 0.17.1 HTTP failures and avoids
a nested archive cache-repack problem observed in an isolated Linux run.
"""
from __future__ import annotations

import argparse
from pathlib import Path, PurePosixPath
import re
import subprocess
import tarfile
import tempfile


def flatten(source: Path, target: Path) -> None:
    with tarfile.open(source, "r:gz") as inp, tarfile.open(target, "w:gz") as out:
        prefix: str | None = None
        for member in inp:
            path = PurePosixPath(member.name)
            if path.is_absolute() or ".." in path.parts or not path.parts:
                raise ValueError(f"unsafe archive path: {member.name}")
            if prefix is None:
                prefix = path.parts[0]
            if path.parts[0] != prefix:
                raise ValueError("expected one archive root")
            if len(path.parts) == 1:
                if not member.isdir():
                    raise ValueError("expected root directory")
                continue
            if not (member.isfile() or member.isdir()):
                raise ValueError(f"unsupported archive entry: {member.name}")
            data = inp.extractfile(member) if member.isfile() else None
            member.name = str(PurePosixPath(*path.parts[1:]))
            out.addfile(member, data)
            if data is not None:
                data.close()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig", default="zig")
    args = parser.parse_args()
    text = (Path(__file__).resolve().parents[1] / "build.zig.zon").read_text()
    match = re.search(
        r'\.spindle\s*=\s*\.\{\s*\.url\s*=\s*"(https://github\.com/pyrlyn/spindle/archive/[a-f0-9]{40}\.tar\.gz)"\s*,\s*\.hash\s*=\s*"(spindle-[^"]+)"',
        text,
    )
    if match is None:
        raise ValueError("expected an immutable Spindle pin in build.zig.zon")
    url, expected = match.groups()
    with tempfile.TemporaryDirectory(prefix="zgc-spindle-") as tmp:
        archive = Path(tmp) / "source.tar.gz"
        flat = Path(tmp) / "flat.tar.gz"
        subprocess.run(
            ["curl", "-fLsS", "--retry", "2", "--max-time", "120", url, "-o", str(archive)],
            check=True,
        )
        flatten(archive, flat)
        result = subprocess.run(
            [args.zig, "fetch", str(flat)], check=True, text=True, stdout=subprocess.PIPE
        )
        actual = result.stdout.strip()
        if actual != expected:
            raise ValueError(f"Spindle content hash mismatch: {actual} != {expected}")
        print(f"Verified Zig package: {actual}")


if __name__ == "__main__":
    main()
