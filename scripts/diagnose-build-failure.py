#!/usr/bin/env python3
"""Summarize actionable compiler/build failures from a captured OpenWrt build log."""
from __future__ import annotations

import os
import re
import sys
from pathlib import Path

if len(sys.argv) != 2:
    raise SystemExit(f"usage: {sys.argv[0]} BUILD_LOG")

log_path = Path(sys.argv[1])
if not log_path.is_file():
    raise SystemExit(f"build log not found: {log_path}")

lines = log_path.read_text(encoding="utf-8", errors="replace").splitlines()
patterns = [
    ("C/C++ compiler error", re.compile(r"(?i)(?:fatal )?error:|undefined reference|collect2: error")),
    ("Rust compiler error", re.compile(r"(?i)(?:error\[E\d+\]|error: could not compile|rustc.*error)")),
    ("Patch application failure", re.compile(r"(?i)(?:patch failed|hunk FAILED|can't find file to patch|malformed patch)")),
    ("Kconfig/configuration failure", re.compile(r"(?i)(?:kconfig.*(?:error|warning)|symbol .* undefined|configuration.*failed)")),
    ("Dependency/feed failure", re.compile(r"(?i)(?:no feed for source package|dependency .* not satisfiable|unable to locate package)")),
    ("Disk/resource failure", re.compile(r"(?i)(?:no space left on device|killed signal|out of memory|cannot allocate memory)")),
]
hits: list[tuple[str, int, str]] = []
for number, line in enumerate(lines, 1):
    for category, pattern in patterns:
        if pattern.search(line):
            hits.append((category, number, line.strip()))
            break

# Keep the summary compact while preserving the earliest root-cause lines.
deduped: list[tuple[str, int, str]] = []
seen: set[tuple[str, str]] = set()
for category, number, line in hits:
    key = (category, line)
    if key not in seen:
        seen.add(key)
        deduped.append((category, number, line))
    if len(deduped) >= 80:
        break

if not deduped:
    deduped = [("Unclassified failure", 0, "No known compiler/patch/dependency signature found; inspect the complete build log.")]

summary = ["## Build failure diagnosis", "", f"- Log: `{log_path}`", f"- Matched diagnostic lines: {len(hits)}", ""]
for category, number, line in deduped:
    where = f"line {number}" if number else "n/a"
    summary.append(f"- **{category}** ({where}): `{line[:700]}`")
summary += [
    "",
    "### Repair policy",
    "- This report classifies and locates failures; it does not rewrite source code or commit unreviewed changes.",
    "- Fixes must be made in the owning source/patch, then validated by the focused package build and a full Sync build.",
]
rendered = "\n".join(summary)
print(rendered)
step_summary = os.environ.get("GITHUB_STEP_SUMMARY")
if step_summary:
    with open(step_summary, "a", encoding="utf-8") as output:
        output.write(rendered + "\n")
