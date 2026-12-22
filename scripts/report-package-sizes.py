#!/usr/bin/env python3
"""Report APK archive and installed sizes for every firmware manifest entry.

OpenWrt's APK v3 files use the ADB binary format, not tar archives. Read their
metadata with the version-matched host apk tool (apk adbdump --format json).
"""
from __future__ import annotations

import argparse
import csv
import json
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any


def find_package_record(value: Any) -> dict[str, Any] | None:
    """Find the ADB info record in adbdump JSON, independent of wrapper shape."""
    if isinstance(value, dict):
        if "name" in value and "version" in value:
            return value
        for child in value.values():
            found = find_package_record(child)
            if found is not None:
                return found
    elif isinstance(value, list):
        for child in value:
            found = find_package_record(child)
            if found is not None:
                return found
    return None


def parse_apkinfo(apk_bin: Path, apk: Path) -> dict[str, str]:
    try:
        result = subprocess.run(
            [str(apk_bin), "adbdump", "--format", "json", str(apk)],
            check=True, capture_output=True, text=True,
        )
        data = json.loads(result.stdout)
    except (OSError, subprocess.CalledProcessError, json.JSONDecodeError) as exc:
        detail = getattr(exc, "stderr", "") or str(exc)
        print(f"WARNING: cannot read APK metadata: {apk}: {detail.strip()}", file=sys.stderr)
        return {}

    record = find_package_record(data)
    if record is None:
        print(f"WARNING: no name/version record in APK metadata: {apk}", file=sys.stderr)
        return {}
    name = record.get("name")
    version = record.get("version")
    installed_size = record.get("installed-size", record.get("installed_size"))
    fields: dict[str, str] = {}
    if name is not None:
        fields["name"] = str(name)
    if version is not None:
        fields["version"] = str(version)
    if installed_size is not None:
        fields["installed-size"] = str(installed_size)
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
        "--apk-bin", type=Path, default=Path("staging_dir/host/bin/apk"),
        help="version-matched OpenWrt host apk executable",
    )
    parser.add_argument(
        "--fail-on-missing", action="store_true",
        help="return non-zero if any manifest package has no matching APK",
    )
    args = parser.parse_args()

    apk_bin = args.apk_bin
    if not apk_bin.is_file() or not apk_bin.exists():
        located = shutil.which(str(args.apk_bin))
        if not located:
            raise SystemExit(f"ERROR: apk executable not found: {args.apk_bin}")
        apk_bin = Path(located)
    if not apk_bin.is_file():
        raise SystemExit(f"ERROR: apk executable is not a file: {apk_bin}")

    manifest_packages = read_manifest(args.manifest)
    roots = [root for root in args.package_dir if root.is_dir()]
    if not roots:
        raise SystemExit("ERROR: none of the supplied APK search directories exist")

    index: dict[tuple[str, str], list[tuple[Path, int | None]]] = {}
    apk_count = 0
    readable_count = 0
    for root in roots:
        for apk in sorted(root.rglob("*.apk")):
            apk_count += 1
            info = parse_apkinfo(apk_bin, apk)
            name, version = info.get("name"), info.get("version")
            if not name or not version:
                continue
            readable_count += 1
            installed_size = None
            raw_size = info.get("installed-size", "")
            if raw_size.isdigit():
                installed_size = int(raw_size)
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
        apk, installed_size = max(
            candidates, key=lambda item: (item[0].stat().st_size, str(item[0]))
        )
        rows.append((name, version, apk.stat().st_size, installed_size, "OK"))

    txt = args.output_dir / "package-sizes.txt"
    with txt.open("w", encoding="utf-8") as out:
        out.write("软件包名称 - 版本号 - APK文件大小 - 安装后大小\\n")
        out.write("APK 文件大小取实际字节数；安装后大小取 ADB 元数据 installed-size 字段。\\n\\n")
        for name, version, archive_size, installed_size, status in rows:
            out.write(
                f"{name} - {version} - {human_size(archive_size)} - "
                f"{human_size(installed_size)}"
            )
            if status != "OK":
                out.write(f" - {status}")
            out.write("\\n")
        out.write(
            f"\\n软件包总数：{len(rows)}；匹配成功：{len(rows) - len(missing)}；"
            f"未匹配：{len(missing)}\\n"
        )
        out.write(f"扫描 APK 文件数：{apk_count}；成功读取元数据：{readable_count}\\n")
        if missing:
            out.write("\\n未匹配的软件包：\\n")
            out.writelines(f"{item}\\n" for item in missing)
        if duplicates:
            out.write("\\n存在多个同名同版本 APK 的软件包：\\n")
            out.writelines(f"{item}\\n" for item in duplicates)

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
        out.write("# 固件软件包大小统计\\n\\n")
        out.write("| 软件包名称 | 版本号 | APK 文件大小 | 安装后大小 | 状态 |\\n")
        out.write("|---|---|---:|---:|---|\\n")
        for name, version, archive_size, installed_size, status in rows:
            out.write(
                f"| {name} | {version} | {human_size(archive_size)} | "
                f"{human_size(installed_size)} | {status} |\\n"
            )
        out.write(
            f"\\n共 {len(rows)} 个软件包；匹配成功 {len(rows) - len(missing)} 个；"
            f"未匹配 {len(missing)} 个。扫描 APK 文件 {apk_count} 个，"
            f"成功读取元数据 {readable_count} 个。\\n"
        )

    print(f"APK executable: {apk_bin}")
    print(f"APK search roots: {', '.join(str(p) for p in roots)}")
    print(f"Scanned APK files: {apk_count}; readable metadata: {readable_count}")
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
        print("ERROR: no readable APK metadata found in any APK", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
