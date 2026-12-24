#!/usr/bin/env python3
"""Normalize PON Rust package metadata before OpenWrt feed indexing."""

from __future__ import annotations

import argparse
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PON_FEED = ROOT / "feeds/pon_userspace"
FILES = (
    PON_FEED / "airoha-pon-daemons/Makefile",
    PON_FEED / "airoha-ponctl/Makefile",
)
OLD_INCLUDE = "include $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk"
CORE_INCLUDE = "include $(INCLUDE_DIR)/rust-package.mk"
OLD_DEPENDENCY = "DEPENDS:=$(RUST_ARCH_DEPENDS)"
CORE_DEPENDENCY = "DEPENDS:=$(RUST_PKG_DEPENDS)"
SKIP_DOWNLOAD = "PKG_SKIP_DOWNLOAD:=1"
RUST_HELPER_CONTRACT = "CARGO_PKG_ARGS = $(if $(PKG_SKIP_DOWNLOAD),,--offline)"


def normalize(path: Path) -> None:
    if not path.is_file():
        raise SystemExit(f"::error::Required PON Rust package Makefile missing: {path}")

    original = path.read_text(encoding="utf-8")
    text = original

    if text.count(OLD_DEPENDENCY) == 1:
        text = text.replace(OLD_DEPENDENCY, CORE_DEPENDENCY, 1)
    elif text.count(CORE_DEPENDENCY) != 1:
        raise SystemExit(
            f"::error::Expected exactly one Rust runtime dependency expression in {path}"
        )

    lines = []
    for line in text.splitlines(keepends=True):
        if OLD_INCLUDE in line:
            if line.strip() != OLD_INCLUDE:
                raise SystemExit(f"::error::Unexpected legacy Rust include syntax in {path}")
            line = CORE_INCLUDE + "\n"
        elif "rust-package.mk" in line and CORE_INCLUDE not in line:
            raise SystemExit(f"::error::Unrecognized Rust helper include in {path}")

        if "rust/host" in line:
            line = line.replace("+rust/host", "").replace("rust/host", "")
            if line.strip() == "PKG_BUILD_DEPENDS:=":
                continue
        lines.append(line)

    text = "".join(lines)
    if text.count(CORE_INCLUDE) != 1:
        raise SystemExit(f"::error::Expected exactly one core Rust helper include in {path}")

    skip_lines = [line for line in text.splitlines(keepends=True)
                  if line.strip() == SKIP_DOWNLOAD]
    other_skip_lines = [
        line for line in text.splitlines()
        if line.strip().startswith("PKG_SKIP_DOWNLOAD") and line.strip() != SKIP_DOWNLOAD
    ]
    if other_skip_lines or len(skip_lines) > 1:
        raise SystemExit(f"::error::Unexpected or duplicate PKG_SKIP_DOWNLOAD in {path}")

    lines = [line for line in text.splitlines(keepends=True)
             if line.strip() != SKIP_DOWNLOAD]
    include_index = next(
        (index for index, line in enumerate(lines)
         if line.strip() == CORE_INCLUDE),
        None,
    )
    if include_index is None:
        raise SystemExit(f"::error::Core Rust helper include disappeared in {path}")
    lines.insert(include_index, SKIP_DOWNLOAD + "\n")
    text = "".join(lines)

    if (
        text.count(CORE_INCLUDE) != 1
        or text.count(SKIP_DOWNLOAD) != 1
        or text.count(CORE_DEPENDENCY) != 1
        or OLD_INCLUDE in text
        or OLD_DEPENDENCY in text
        or "rust/host" in text
    ):
        raise SystemExit(f"::error::PON Rust package normalization failed: {path}")

    if text != original:
        path.write_text(text, encoding="utf-8")
        print(f"[OK] Normalized PON Rust package metadata: {path.relative_to(ROOT)}")
    else:
        print(f"[OK] PON Rust package metadata already normalized: {path.relative_to(ROOT)}")


def verify_installed(path: Path) -> None:
    relative = path.relative_to(PON_FEED)
    installed = ROOT / "package/feeds/pon_userspace" / relative
    if not installed.is_file():
        raise SystemExit(f"::error::Installed PON package entry is missing: {installed}")
    if installed.resolve() != path.resolve():
        raise SystemExit(f"::error::Installed PON package entry points to stale source: {installed}")

    content = installed.read_text(encoding="utf-8")
    if (
        content.count(CORE_INCLUDE) != 1
        or content.count(SKIP_DOWNLOAD) != 1
        or content.count(CORE_DEPENDENCY) != 1
        or OLD_INCLUDE in content
        or OLD_DEPENDENCY in content
        or "rust/host" in content
    ):
        raise SystemExit(f"::error::Installed PON package metadata is stale: {installed}")
    print(f"[OK] Installed feed link is current: {installed.relative_to(ROOT)}")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--verify-installed",
        action="store_true",
        help="also verify package/feeds symlinks after feed installation",
    )
    args = parser.parse_args()

    helper = ROOT / "include/rust-package.mk"
    if not helper.is_file():
        raise SystemExit("::error::ImmortalWrt core include/rust-package.mk is missing")
    helper_text = helper.read_text(encoding="utf-8")
    if RUST_HELPER_CONTRACT not in helper_text:
        raise SystemExit("::error::Rust helper Cargo offline-mode contract changed; review normalization")

    for path in FILES:
        normalize(path)
        if args.verify_installed:
            verify_installed(path)

    print("[OK] Both PON Rust packages use core Rust metadata and Cargo online-fetch mode.")


if __name__ == "__main__":
    main()
