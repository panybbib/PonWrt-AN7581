#!/usr/bin/env python3
"""Create package size reports for packages listed in an OpenWrt manifest.

The APK archive size is measured from the actual .apk file. Installed size is
read from the APK's .PKGINFO "size" field (bytes).
"""
from __future__ import annotations

import argparse
import csv
import io
import re
import sys
import tarfile
from pathlib import Path


def parse_pkginfo(apk: Path) -> dict[str, str]:
    try:
        with tarfile.open(apk, mode="r:*") as archive:
            member = next((m for m in archive.getmembers()
                           if m.name.lstrip("./") == ".PKGINFO"), None)
            if member is None:
                return {}
            stream = archive.extractfile(member)
            if stream is None:
                return {}
            text = stream.read().decode("utf-8", errors="replace")
    except (tarfile.TarError, OSError, EOFError):
        return {}

    fields: dict[str, str] = {}
    for line in text.splitlines():
        match = re.match(r"^(pkgname|pkgver|size)\s*=\s*(.*?)\s*$", line)
        if match:
            fields[match.group(1)] = match.group(2)
    return fields


def human_size(value: int | None) -> str:
    if value is None:
        return "N/A"
    units = ("B", "KiB", "MiB", "GiB")
    amount = float(value)
    for unit in units:
        if amount < 1024 or unit == units[-1]:
            return f"{amount:.2f} {unit}" if unit != "B" else f"{value} B"
        amount /= 1024
    return f"{value} B"


def read_manifest(path: Path) -> list[tuple[str, str]]:
    packages = []
    for raw in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or " - " not in line:
            continue
        name, version = line.split(" - ", 1)
        packages.append((name.strip(), version.strip()))
    if not packages:
        raise SystemExit(f"ERROR: no package entries parsed from {path}")
    return packages


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument("--package-dir", required=True, type=Path)
    parser.add_argument("--output-dir", required=True, type=Path)
    args = parser.parse_args()

    manifest_packages = read_manifest(args.manifest)
    index: dict[tuple[str, str], list[tuple[Path, int | None]]] = {}
    for apk in sorted(args.package_dir.rglob("*.apk")):
        info = parse_pkginfo(apk)
        name, version = info.get("pkgname"), info.get("pkgver")
        if not name or not version:
            continue
        try:
            installed_size = int(info["size"]) if info.get("size", "").isdigit() else None
        except ValueError:
            installed_size = None
        index.setdefault((name, version), []).append((apk, installed_size))

    args.output_dir.mkdir(parents=True, exist_ok=True)
    rows = []
    missing = []
    for name, version in manifest_packages:
        candidates = index.get((name, version), [])
        if not candidates:
            rows.append((name, version, None, None, "NOT FOUND"))
            missing.append(f"{name} - {version}")
            continue
        # Prefer a single exact manifest match; if multiple architectures contain
        # the same package/version, report the largest actual archive deterministically.
        apk, installed_size = max(candidates, key=lambda item: (item[0].stat().st_size, str(item[0])))
        rows.append((name, version, apk.stat().st_size, installed_size, "OK"))

    txt = args.output_dir / "package-sizes.txt"
    with txt.open("w", encoding="utf-8") as out:
        out.write("软件包名称 - 版本号 - 软件包文件大小 - 安装后大小\n")
        out.write("单位：KiB / MiB；文件大小为实际 APK 文件大小，安装后大小取 APK .PKGINFO 的 size 字段。\n\n")
        for name, version, archive_size, installed_size, status in rows:
            out.write(f"{name} - {version} - {human_size(archive_size)} - {human_size(installed_size)}")
            if status != "OK":
                out.write(f" - {status}")
            out.write("\n")
        out.write(f"\n软件包总数：{len(rows)}；匹配成功：{len(rows) - len(missing)}；未匹配：{len(missing)}\n")
        if missing:
            out.write("\n未匹配的软件包（需检查 APK 输出或版本信息）：\n")
            for item in missing:
                out.write(f"{item}\n")

    csv_path = args.output_dir / "package-sizes.csv"
    with csv_path.open("w", newline="", encoding="utf-8-sig") as stream:
        writer = csv.writer(stream)
        writer.writerow(["软件包名称", "版本号", "APK文件大小(bytes)", "安装后大小(bytes)", "状态"])
        for name, version, archive_size, installed_size, status in rows:
            writer.writerow([name, version, archive_size if archive_size is not None else "",
                             installed_size if installed_size is not None else "", status])

    md = args.output_dir / "package-sizes.md"
    with md.open("w", encoding="utf-8") as out:
        out.write("# 固件软件包大小统计\n\n")
        out.write("| 软件包名称 | 版本号 | APK 文件大小 | 安装后大小 | 状态 |\n")
        out.write("|---|---|---:|---:|---|\n")
        for name, version, archive_size, installed_size, status in rows:
            out.write(f"| {name} | {version} | {human_size(archive_size)} | {human_size(installed_size)} | {status} |\n")
        out.write(f"\n共 {len(rows)} 个软件包；匹配成功 {len(rows) - len(missing)} 个；未匹配 {len(missing)} 个。\n")

    print(f"Package size report: {txt}")
    print(f"CSV report: {csv_path}")
    print(f"Markdown report: {md}")
    print(f"Matched {len(rows) - len(missing)}/{len(rows)} manifest packages")
    if missing:
        print("WARNING: packages without matching APK metadata:")
        for item in missing:
            print(f"  {item}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
