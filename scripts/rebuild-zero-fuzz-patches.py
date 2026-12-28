#!/usr/bin/env python3
"""Rebuild kernel patches from exact before/after states captured by the strict wrapper."""
from __future__ import annotations
import argparse
import difflib
import re
import shutil
import subprocess
import tempfile
from collections import defaultdict
from pathlib import Path

def read_text(path: Path) -> str:
    return path.read_text(encoding="utf-8", errors="surrogateescape")

def patch_relative_path(raw: str, repo_name: str) -> Path:
    raw = raw.strip()
    marker = f"/{repo_name}/{repo_name}/"
    pos = raw.find(marker)
    raw = raw[pos + len(marker):] if pos >= 0 else raw.lstrip("/")
    rel = Path(raw)
    if rel.is_absolute() or ".." in rel.parts or rel.suffix != ".patch":
        raise ValueError(f"unsafe or invalid patch path in audit metadata: {raw!r}")
    if rel.parts[:3] not in (("target", "linux", "generic"), ("target", "linux", "airoha")):
        raise ValueError(f"refusing to rewrite patch outside target/linux/generic or airoha: {raw!r}")
    return rel

def patch_sources_from_prepare_log(log_path: Path) -> list[str]:
    """Pair each strict-miss marker with the immediately preceding quilt Applying line."""
    if not log_path.is_file():
        raise RuntimeError(f"prepare log needed to resolve patch-source metadata is missing: {log_path}")
    sources: list[str] = []
    pending: str | None = None
    applying = re.compile(r"Applying (.+?\.patch) using plaintext:")
    for line in read_text(log_path).splitlines():
        match = applying.search(line)
        if match:
            pending = match.group(1)
            continue
        if "ZERO_FUZZ_AUDIT_MISS " in line:
            if pending is None:
                raise RuntimeError("strict-miss marker has no preceding quilt Applying line")
            sources.append(pending)
            pending = None
    return sources

def build_diff(entry: Path, rel: str) -> bytes:
    before, after = entry / "before" / rel, entry / "after" / rel
    old_exists, new_exists = before.is_file(), after.is_file()
    if not old_exists and not new_exists:
        return b""
    old_bytes = before.read_bytes() if old_exists else b""
    new_bytes = after.read_bytes() if new_exists else b""
    if b"\0" in old_bytes or b"\0" in new_bytes:
        raise RuntimeError(f"binary source change cannot be regenerated as a text patch: {rel}")
    old_lines, new_lines = old_bytes.splitlines(keepends=True), new_bytes.splitlines(keepends=True)
    from_name = ("a/" + rel).encode() if old_exists else b"/dev/null"
    to_name = ("b/" + rel).encode() if new_exists else b"/dev/null"
    return b"".join(difflib.diff_bytes(
        difflib.unified_diff, old_lines, new_lines,
        fromfile=from_name, tofile=to_name, n=3, lineterm=b"\n"))

def preamble(original: bytes) -> bytes:
    markers = (b"diff --git ", b"Index: ", b"--- a/", b"--- /dev/null")
    positions = [original.find(m) for m in markers if original.find(m) >= 0]
    return original[:min(positions)] if positions else b""

def verify(entry: Path, paths: list[str], candidate: bytes) -> None:
    with tempfile.TemporaryDirectory(prefix="zero-fuzz-verify-") as td:
        root = Path(td) / "tree"
        root.mkdir()
        for rel in paths:
            original = entry / "before" / rel
            if original.is_file():
                target = root / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(original, target)
        patch_file = Path(td) / "candidate.patch"
        patch_file.write_bytes(candidate)
        proc = subprocess.run(
            ["/usr/bin/patch", "--fuzz=0", "-f", "-p1", "-d", str(root), "-i", str(patch_file)],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
        if proc.returncode:
            raise RuntimeError(f"candidate fails --fuzz=0 for {entry}:\n" + proc.stdout.decode(errors="replace"))
        for rel in paths:
            actual, expected = root / rel, entry / "after" / rel
            if expected.is_file():
                if not actual.is_file() or actual.read_bytes() != expected.read_bytes():
                    raise RuntimeError(f"generated patch does not reproduce exact post-state: {entry} {rel}")
            elif actual.exists():
                raise RuntimeError(f"generated patch should remove {rel}, but it remains: {entry}")

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("audit_root", type=Path)
    parser.add_argument("repo_root", type=Path)
    parser.add_argument("--repo-name", default="PonWrt-AN7581")
    args = parser.parse_args()
    if not args.audit_root.is_dir():
        raise RuntimeError(f"audit directory does not exist: {args.audit_root}")
    groups: dict[Path, list[tuple[Path, bytes]]] = defaultdict(list)
    entries = sorted(p for p in args.audit_root.iterdir() if p.is_dir() and p.name.isdigit())
    if not entries:
        raise RuntimeError(f"no numbered audit entries found in {args.audit_root}")
    failed_entries = []
    for entry in entries:
        result = read_text(entry / "result.txt") if (entry / "result.txt").is_file() else ""
        if "strict=fail" in result:
            failed_entries.append(entry)
    unresolved = [entry for entry in failed_entries
                  if not (entry / "patch-source.txt").is_file()
                  or read_text(entry / "patch-source.txt").strip() in ("", "unknown")]
    resolved_sources: dict[Path, str] = {}
    if unresolved:
        log_sources = patch_sources_from_prepare_log(args.audit_root.parent / "target-linux-prepare.log")
        if len(log_sources) != len(failed_entries):
            raise RuntimeError(
                f"prepare-log mapping mismatch: {len(log_sources)} strict misses for "
                f"{len(failed_entries)} failed audit entries")
        resolved_sources = dict(zip(failed_entries, log_sources))
    for entry in failed_entries:
        result = read_text(entry / "result.txt")
        if "fallback_status=0" not in result:
            raise RuntimeError(f"fallback failed; cannot safely rebuild patch from {entry}")
        patch_source = read_text(entry / "patch-source.txt").strip()
        if patch_source in ("", "unknown"):
            patch_source = resolved_sources[entry]
        patch_rel = patch_relative_path(patch_source, args.repo_name)
        patch_file = args.repo_root / patch_rel
        if not patch_file.is_file():
            raise RuntimeError(f"source patch is missing from checkout: {patch_rel}")
        paths = [line for line in read_text(entry / "paths.txt").splitlines() if line]
        if not paths:
            raise RuntimeError(f"no patch target paths captured in {entry}")
        body = b"".join(build_diff(entry, rel) for rel in paths)
        if not body:
            raise RuntimeError(f"no source changes captured for {entry} ({patch_rel})")
        candidate = preamble(patch_file.read_bytes()) + body
        verify(entry, paths, candidate)
        groups[patch_rel].append((entry, candidate))
    if not groups:
        raise RuntimeError("audit entries contain no strict failures to repair")
    updates: dict[Path, bytes] = {}
    for patch_rel, occurrences in sorted(groups.items()):
        candidates = {candidate for _, candidate in occurrences}
        if len(candidates) != 1:
            entries_text = ", ".join(str(entry) for entry, _ in occurrences)
            raise RuntimeError(
                f"patch {patch_rel} has non-identical captured transformations "
                f"across {len(occurrences)} applications: {entries_text}")
        updates[patch_rel] = candidates.pop()
    for patch_rel, content in updates.items():
        (args.repo_root / patch_rel).write_bytes(content)
        print(f"[ZERO-FUZZ] rebuilt {patch_rel} from {len(groups[patch_rel])} exact application(s)")
    print(f"[ZERO-FUZZ] verified and rewrote {len(updates)} patch files")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
