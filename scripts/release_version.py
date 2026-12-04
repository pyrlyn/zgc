#!/usr/bin/env python3
"""Update just ZGC's own version fields; the C ABI revision is independent."""
from pathlib import Path
import argparse
import re

SEMVER = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
FIELD = re.compile(r'(?m)^(\s*\.version\s*=\s*")([^"]+)(",\s*)$')


def parts(version):
    if not SEMVER.fullmatch(version):
        raise ValueError(f"invalid stable semantic version: {version}")
    return tuple(map(int, version.split(".")))


def version(root):
    text = (root / "build.zig.zon").read_text()
    matches = list(FIELD.finditer(text))
    if len(matches) != 1:
        raise ValueError("expected exactly one package version in build.zig.zon")
    value = matches[0].group(2)
    parts(value)
    return value


def prepare(root, kind, latest):
    current = version(root)
    marker = root / "RELEASE_VERSION"
    if kind == "initial":
        if latest or marker.exists() or current != "0.1.0":
            raise ValueError("initial release requires no tags/marker and package version 0.1.0")
        new = current
    else:
        if not latest or not marker.is_file() or marker.read_text() != current + "\n" or latest != current:
            raise ValueError("package and release marker must match the latest published version")
        major, minor, patch = parts(current)
        increments = {"major": (major + 1, 0, 0), "minor": (major, minor + 1, 0), "patch": (major, minor, patch + 1)}
        new = ".".join(map(str, increments[kind]))
    manifest = root / "build.zig.zon"
    original = manifest.read_text()
    updated = FIELD.sub(lambda m: m.group(1) + new + m.group(3), original)
    if updated != original:
        manifest.write_text(updated)
    marker.write_text(new + "\n")
    return new


def verify(root):
    current = version(root)
    if (root / "RELEASE_VERSION").read_text() != current + "\n":
        raise ValueError("RELEASE_VERSION does not agree with build.zig.zon")
    return current


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("operation", choices=["prepare", "verify"])
    parser.add_argument("--root", type=Path, default=Path.cwd())
    parser.add_argument("--kind", choices=["initial", "major", "minor", "patch"])
    parser.add_argument("--latest", default="")
    args = parser.parse_args()
    try:
        if args.operation == "prepare" and args.kind is None:
            parser.error("prepare requires --kind")
        print(prepare(args.root, args.kind, args.latest) if args.operation == "prepare" else verify(args.root))
    except (ValueError, OSError) as e:
        parser.exit(1, f"{e}\n")
