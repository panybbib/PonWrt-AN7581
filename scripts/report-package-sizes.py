#!/usr/bin/env python3
"""Report real APK archive and installed sizes for every firmware manifest entry.

OpenWrt/ImmortalWrt stores APKs in both bin/packages (feed packages) and
bin/targets/<target>/<subtarget>/packages (target packages). Search all supplied
roots and parse the exact .PKGINFO member from the APK tar archive.
"""
from __future__ import annotations

import argparse
import csv
import re
import sys
import tarfile
from pathlib import Path


def parse_pkginfo(apk: Path) -> dict[str, str]:
    try:
        with tarfile.open(apk, mode="r:*") as archive:
            member = next(
                (m for m in archive.getmembers()
                 if m.name.removeprefix("./") == ".PKGINFO"),
                None,
            )
            if member is None:
                return {}
            stream = archive.extractfile(member)
            if stream is None:
                return {}
            content = stream.read().decode("utf-8", errors="replace")
    except (tarfile.TarError, OSError, EOFError):
        return {}

    fields: dict[str, str] = {}
    for line in content.splitlines():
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
    packages: list[tuple[str, str]] = []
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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True, type=Path)
    parser.add_argument(
        "--package-dir", required=True, action="append", type=Path,
        help="APK search root; may be supplied more than once",
    )
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument(
        "--fail-on-missing", action="store_true",
        help="return non-zero if any manifest package has no matching APK",
    )
    args = parser.parse_args()

    manifest_packages = read_manifest(args.manifest)
    roots = [root for root in args.package_dir if root.is_dir()]
    if not roots:
        raise SystemExit("ERROR: none of the supplied APK search directories exist")

    index: dict[tuple[str, str], list[tuple[Path, int | None]]] = {}
    apk_count = 0
    for root in roots:
        for apk in sorted(root.rglob("*.apk")):
            apk_count += 1
            info = parse_pkginfo(apk)
            name, version = info.get("pkgname"), info.get("pkgver")
            if not name or not version:
                continue
            installed_size = None
            if info.get("size", "").isdigit():
                installed_size = int(info["size"])
            index.setdefault((name, version), []).append((apk, installed_size))

    args.output_dir.mkdir(parents=True, exist_ok=True)
    rows = []
    missing: list[str] = []
    duplicates: list[str] = []
    for name, version in manifest_packages:
        candidates = index.get((name, version), [])
        if not candidates:
            rows.append((name, version, None, None, "NOT FOUND"))
            missing.append(f"{name} - {version}")
            continue
        if len(candidates) > 1:
            duplicates.append(f"{name} - {version}: {len(candidates)} APK candidates")
        # A manifest does not encode architecture. Choose the largest archive
        # deterministically when feed/target indexes contain the same NEVRA.
        apk, installed_size = max(
            candidates, key=lambda item: (item[0].stat().st_size, str(item[0]))
        )
        rows.append((name, version, apk.stat().st_size, installed_size, "OK"))

    txt = args.output_dir / "package-sizes.txt"
    with txt.open("w", encoding="utf-8") as out:
        out.write("软件包名称 - 版本号 - APK文件大小 - 安装后大小\n")
        out.write("文件大小取实际 APK 字节数；安装后大小取 APK .PKGINFO 的 size 字段。\n\n")
        for name, version, archive_size, installed_size, status in rows:
            out.write(
                f"{name} - {version} - {human_size(archive_size)} - "
                f"{human_size(installed_size)}"
            )
            if status != "OK":
                out.write(f" - {status}")
            out.write("\n")
        out.write(
            f"\n软件包总数：{len(rows)}；匹配成功：{len(rows) - len(missing)}；"
            f"未匹配：{len(missing)}\n"
        )
        out.write(f"扫描 APK 文件数：{apk_count}\n")
        if missing:
            out.write("\n未匹配的软件包：\n")
            out.writelines(f"{item}\n" for item in missing)
        if duplicates:
            out.write("\n存在多个同名同版本 APK 的软件包：\n")
            out.writelines(f"{item}\n" for item in duplicates)

    csv_path = args.output_dir / "package-sizes.csv"
    with csv_path.open("w", newline="", encoding="utf-8-sig") as stream:
        writer = csv.writer(stream)
        writer.writerow([
            "软件包名称", "版本号", "APK文件大小(bytes)",
            "安装后大小(bytes)", "状态",
        ])
        for name, version, archive_size, installed_size, status in rows:
            writer.writerow([
                name, version,
                archive_size if archive_size is not None else "",
                installed_size if installed_size is not None else "",
                status,
            ])

    md = args.output_dir / "package-sizes.md"
    with md.open("w", encoding="utf-8") as out:
        out.write("# 固件软件包大小统计\n\n")
        out.write("| 软件包名称 | 版本号 | APK 文件大小 | 安装后大小 | 状态 |\n")
        out.write("|---|---|---:|---:|---|\n")
        for name, version, archive_size, installed_size, status in rows:
            out.write(
                f"| {name} | {version} | {human_size(archive_size)} | "
                f"{human_size(installed_size)} | {status} |\n"
            )
        out.write(
            f"\n共 {len(rows)} 个软件包；匹配成功 {len(rows) - len(missing)} 个；"
            f"未匹配 {len(missing)} 个。扫描 APK 文件 {apk_count} 个。\n"
        )

    print(f"APK search roots: {', '.join(str(p) for p in roots)}")
    print(f"Scanned APK files: {apk_count}")
    print(f"Package size report: {txt}")
    print(f"CSV report: {csv_path}")
    print(f"Markdown report: {md}")
    print(f"Matched {len(rows) - len(missing)}/{len(rows)} manifest packages")
    if missing:
        print("ERROR: packages without matching APK metadata:")
        for item in missing:
            print(f"  {item}")
    if duplicates:
        print(f"WARNING: {len(duplicates)} package/version pairs have multiple APKs")
    if args.fail_on_missing and missing:
        return 1
    if not index:
        print("ERROR: no readable .PKGINFO entries found in any APK", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
