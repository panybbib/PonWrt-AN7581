#!/usr/bin/env python3
"""End-to-end test for rebuild-zero-fuzz-patches.py using a synthetic audit."""
from __future__ import annotations
import importlib.util
import subprocess
import tempfile
from pathlib import Path

script = Path(__file__).with_name("rebuild-zero-fuzz-patches.py")
spec = importlib.util.spec_from_file_location("rebuild_zero_fuzz", script)
module = importlib.util.module_from_spec(spec)
assert spec and spec.loader
spec.loader.exec_module(module)

with tempfile.TemporaryDirectory(prefix="zero-fuzz-rebuild-test-") as td:
    root = Path(td)
    repo = root / "PonWrt-AN7581"
    audit = root / "audit"
    patch_rel = Path("target/linux/generic/pending-6.18/test.patch")
    source_rel = "net/test.c"
    (repo / patch_rel).parent.mkdir(parents=True)
    (repo / patch_rel).write_text(
        "From test patch\nSubject: [PATCH] test\n\n"
        "--- a/net/test.c\n+++ b/net/test.c\n"
        "@@ -1,3 +1,3 @@\n one\n-old\n+new\n three\n",
        encoding="utf-8")
    entry = audit / "00001"
    before = entry / "before" / source_rel
    after = entry / "after" / source_rel
    before.parent.mkdir(parents=True)
    after.parent.mkdir(parents=True)
    before.write_text("one\nold\nthree\n", encoding="utf-8")
    after.write_text("one\nnew\nthree\n", encoding="utf-8")
    (entry / "result.txt").write_text("strict=fail\nstrict_status=1\nfallback_status=0\n")
    (entry / "patch-source.txt").write_text(
        f"/home/runner/work/PonWrt-AN7581/PonWrt-AN7581/{patch_rel}\n")
    (entry / "paths.txt").write_text(f"{source_rel}\n")
    module.main.__globals__["__name__"] = "__main__" if False else "rebuild_zero_fuzz"
    candidate = module.preamble((repo / patch_rel).read_bytes()) + module.build_diff(entry, source_rel)
    module.verify(entry, [source_rel], candidate)
    assert sum(line.startswith(b"@@") for line in candidate.splitlines()) == 1
    assert b"@@ -1,3 +1,3 @@" in candidate
print("[OK] rebuild helper exact-context synthetic audit test passed")
