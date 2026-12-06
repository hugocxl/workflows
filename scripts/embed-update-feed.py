#!/usr/bin/env python3
"""Keeps the copy of scripts/update-feed.swift inside reusable-release-macos.yml identical.

A called workflow runs in the caller's checkout and can't read this repository's files, so the
release workflow carries the generator in a here-document.

    scripts/embed-update-feed.py           writes the copy
    scripts/embed-update-feed.py --check   fails when the copy differs (CI)
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "scripts/update-feed.swift"
WORKFLOW = ROOT / ".github/workflows/reusable-release-macos.yml"
MARKER = "UPDATE_FEED_SWIFT"

lines = WORKFLOW.read_text(encoding="utf-8").split("\n")
start = next(i for i, line in enumerate(lines) if line.endswith(f"<<'{MARKER}'"))
end = next(i for i, line in enumerate(lines) if i > start and line.strip() == MARKER)
indent = lines[end][: len(lines[end]) - len(lines[end].lstrip())]
source = SOURCE.read_text(encoding="utf-8").rstrip("\n").split("\n")
assert MARKER not in source and not any("${{" in line for line in source)
copy = [indent + line if line else "" for line in source]

if "--check" in sys.argv[1:]:
    if lines[start + 1 : end] != copy:
        sys.exit(f"Error: {WORKFLOW.name} holds an old copy of {SOURCE.name}; run scripts/embed-update-feed.py")
else:
    lines[start + 1 : end] = copy
    WORKFLOW.write_text("\n".join(lines), encoding="utf-8")
