#!/usr/bin/env bash
set -euo pipefail

# PonWrt Custom Package & Architecture Integration Script
# Integrates:
# - QWRT Recommended: Airoha PPE / EIP-93, CPUFreq, RAMFree, Diskman, TTYD, FileTransfer
# - QWRT Optional: Samba4, GecoosAC, WOL Ultra
# - Kahen Essence: Temperature RPC (/sbin/tempinfo), Footstrap Theme, Clean Feeds
# - LeoooChen Essence: Line-rate PPPoE / XG-PON offload & High Throughput Buffers
# - Proxy runtime packages are optional and excluded from the default XG-040G-MD image

echo "=== [PonWrt] Preparing build dependencies and custom packages ==="

# 1. 确保 luci-app-airoha-npu (NPU/PPE SoC 状态监控) 处于可用状态
if [ ! -d "./package/luci-app-airoha-npu" ]; then
    echo "--> Cloning luci-app-airoha-npu..."
    git clone --depth 1 https://github.com/rchen14b/luci-app-airoha-npu.git ./package/luci-app-airoha-npu
else
    echo "[OK] luci-app-airoha-npu is present"
fi

# rpcd executes this handler directly; luci.mk copies root/ with mode preservation.
NPU_RPC_BACKEND="./package/luci-app-airoha-npu/root/usr/libexec/rpcd/luci.airoha_npu"
if [ ! -f "$NPU_RPC_BACKEND" ]; then
    echo "::error::Airoha NPU rpcd backend is missing: $NPU_RPC_BACKEND" >&2
    exit 1
fi
chmod 0755 "$NPU_RPC_BACKEND"
test -x "$NPU_RPC_BACKEND" || {
    echo "::error::Airoha NPU rpcd backend is not executable: $NPU_RPC_BACKEND" >&2
    exit 1
}
echo "[OK] Airoha NPU rpcd backend is executable"

# 2. 清理历史遗留 Momo 组件
rm -rf ./package/luci-app-momo 2>/dev/null || true
echo "[OK] Momo package removed; proxy runtime packages remain optional"

# 3. 集成 Kahen 精华：luci-theme-footstrap (轻量响应式主题)
if [ ! -d "./package/luci-theme-footstrap" ]; then
    echo "--> Importing luci-theme-footstrap..."
    tmp_theme="$(mktemp -d)"
    git clone --depth 1 https://github.com/VizzleTF/luci-theme-footstrap.git "$tmp_theme/footstrap"
    if [ -d "$tmp_theme/footstrap/luci-theme-footstrap" ]; then
        cp -a "$tmp_theme/footstrap/luci-theme-footstrap" ./package/luci-theme-footstrap
    elif [ -f "$tmp_theme/footstrap/Makefile" ]; then
        cp -a "$tmp_theme/footstrap" ./package/luci-theme-footstrap
    fi
    rm -rf "$tmp_theme"
fi

# 3.1 集成 MaoFan（猫点饭）v1.3.5 主题与仪表盘 (maofan-data + maofan-stun + luci-theme-maofan + luci-app-maofan)
# v1.3.5 adds maofan-screen for GL.iNet GL-VB7200BE; it is intentionally excluded on Nokia XG-040G-MD.
MAOFAN_COMMIT="3de4a422ac5a512802bee6d0a44578afe6e663c2"
MAOFAN_STAMP="./package/maofan-data/.maofan-commit"
if [ ! -d "./package/maofan-data" ] || [ ! -d "./package/maofan-stun" ] || [ ! -d "./package/luci-theme-maofan" ] || [ ! -d "./package/luci-app-maofan" ] || [ "$(cat "$MAOFAN_STAMP" 2>/dev/null || true)" != "$MAOFAN_COMMIT" ]; then
    echo "--> Importing huladabang/luci-theme-maofan@${MAOFAN_COMMIT} (v1.3.5) packages..."
    tmp_maofan="$(mktemp -d)"
    git clone --depth 1 https://github.com/huladabang/luci-theme-maofan.git "$tmp_maofan/maofan"
    if ! git -C "$tmp_maofan/maofan" cat-file -e "${MAOFAN_COMMIT}^{commit}" 2>/dev/null; then
        git -C "$tmp_maofan/maofan" fetch --depth 1 origin "$MAOFAN_COMMIT"
    fi
    git -C "$tmp_maofan/maofan" checkout --detach "$MAOFAN_COMMIT"
    for pkg in maofan-data maofan-stun luci-theme-maofan luci-app-maofan; do
        if [ ! -f "$tmp_maofan/maofan/packages/$pkg/Makefile" ]; then
            echo "Error: missing packages/$pkg in luci-theme-maofan" >&2
            rm -rf "$tmp_maofan"
            exit 1
        fi
        rm -rf "./package/$pkg"
        cp -a "$tmp_maofan/maofan/packages/$pkg" "./package/$pkg"
    done
    printf '%s\n' "$MAOFAN_COMMIT" > "$MAOFAN_STAMP"
    chmod 0755 ./package/maofan-data/root/etc/init.d/maofan-collector \
        ./package/maofan-data/root/usr/libexec/maofan-run \
        ./package/maofan-data/root/usr/libexec/maofan-upgrade.sh \
        ./package/maofan-data/root/usr/libexec/rpcd/maofan 2>/dev/null || true
    chmod 0755 ./package/luci-theme-maofan/root/etc/uci-defaults/* 2>/dev/null || true
    rm -rf "$tmp_maofan"
    rm -f ./tmp/.packageinfo ./tmp/.config-package.in 2>/dev/null || true
fi
if [ -d "./package/maofan-data/root" ] && [ -f "./patches/06-maofan-collector-fast-conntrack-accounting.patch" ]; then
    if ! grep -q "fast_canon_ct_ip" "./package/maofan-data/root/usr/share/maofan/collector.uc" 2>/dev/null; then
        echo "--> Applying fast conntrack accounting patch to maofan-data..."
        patch -d ./package/maofan-data/root -p1 -N --fuzz=0 --no-backup-if-mismatch < "./patches/06-maofan-collector-fast-conntrack-accounting.patch"
    fi
fi

# 4. 集成 Kahen 精华：自动连接 autocore 温度检测至 LuCI 状态界面
if [ -f "./scripts/integrate-temperature.py" ]; then
    echo "--> Running temperature integration..."
    python3 ./scripts/integrate-temperature.py . || true
fi

# 4.1 确保 /sbin/tempinfo 与 /sbin/cpuusage 可执行权限，并将 LuCI getCPUUsage 指向分核采集脚本
chmod 0755 ./files/sbin/tempinfo ./files/sbin/cpuusage 2>/dev/null || true
if [ -f "./scripts/patch-luci-cpuusage.sh" ]; then
    echo "--> Patching LuCI getCPUUsage to per-core /sbin/cpuusage..."
    bash ./scripts/patch-luci-cpuusage.sh || true
fi

# 5. 集成 NNdroid 关键优化：EN7572 激光冷启动防抖 & LOID 补零方向与原始报文字节展示
TOP_DIR="$(pwd)"
# Pin the PON driver feed to the exact source revision audited for patch 05.
PON_DRIVERS_COMMIT="bea1486fc63c4ad4c381fb179848b64b1a64e04b"
if [ -d "./feeds/pon_drivers/.git" ]; then
    git -C ./feeds/pon_drivers fetch --depth=1 origin "$PON_DRIVERS_COMMIT"
    git -C ./feeds/pon_drivers checkout --detach "$PON_DRIVERS_COMMIT"
    test "$(git -C ./feeds/pon_drivers rev-parse HEAD)" = "$PON_DRIVERS_COMMIT" || {
        echo "::error::pon_drivers feed revision does not match audited commit" >&2
        exit 1
    }
    echo "[OK] pon_drivers pinned to $PON_DRIVERS_COMMIT"
fi

# Apply feed patches with the index kept in sync. If upstream moved the
# context, fall back to a Git three-way merge using the patch's recorded base blob.
apply_feed_patch() {
    local feed_dir="$1"
    local patch_file="$2"

    # Parse the patch before checking source context; --stat detects malformed
    # hunks/truncated EOF separately from a genuine upstream-context conflict.
    if ! (cd "$feed_dir" && git apply --stat "$TOP_DIR/$patch_file" >/dev/null); then
        echo "::error::Malformed patch file: $patch_file" >&2
        return 1
    fi

    if (cd "$feed_dir" && git apply --check "$TOP_DIR/$patch_file"); then
        (cd "$feed_dir" && git apply --index "$TOP_DIR/$patch_file")
    else
        echo "[INFO] Context moved for $patch_file; trying three-way merge..."
        (cd "$feed_dir" && git apply --3way --index "$TOP_DIR/$patch_file")
    fi
}

# Apply the xPON patches in a fixed order: O5 recovery first, then EPON frontend recovery.
# Pin the PON userspace feed so its package Makefiles and local patches are reproducible.
PON_USERSPACE_COMMIT="c5c145a5dd551d78ae6384627b3257d3809ffdff"
if [ ! -d "./feeds/pon_userspace/.git" ]; then
    echo "::error::pon_userspace feed checkout is missing" >&2
    exit 1
fi
git -C ./feeds/pon_userspace fetch --depth=1 origin "$PON_USERSPACE_COMMIT"
git -C ./feeds/pon_userspace checkout --detach "$PON_USERSPACE_COMMIT"
test "$(git -C ./feeds/pon_userspace rev-parse HEAD)" = "$PON_USERSPACE_COMMIT" || {
    echo "::error::pon_userspace feed revision does not match audited commit" >&2
    exit 1
}
echo "[OK] pon_userspace pinned to $PON_USERSPACE_COMMIT"
# Fix the pinned Rust feed package metadata before scripts/feeds install indexes it.
# The current ImmortalWrt tree exports RustBinPackage from include/rust-package.mk.
# Modern ImmortalWrt provides rust-package.mk in the core include directory,
# not in feeds/packages/lang/rust. Remove obsolete rust/host dependencies before
# any feed installation/indexing step; otherwise package metadata parsing fails.

python3 - <<'PY'
from pathlib import Path

if not Path("include/rust-package.mk").is_file():
    raise SystemExit("::error::ImmortalWrt core include/rust-package.mk is missing")

for rel in (
    "feeds/pon_userspace/airoha-pon-daemons/Makefile",
    "feeds/pon_userspace/airoha-ponctl/Makefile",
):
    path = Path(rel)
    if not path.is_file():
        raise SystemExit(f"::error::Required PON Rust package Makefile missing: {rel}")
    text = path.read_text(encoding="utf-8")
    old_include = "include $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk"
    new_include = "include $(INCLUDE_DIR)/rust-package.mk"
    skip_download = "PKG_SKIP_DOWNLOAD:=1"
    if text.count(old_include) == 1:
        text = text.replace(old_include, skip_download + "\n" + new_include, 1)
    elif text.count(new_include) == 1:
        if text.count(skip_download) == 0:
            text = text.replace(new_include, skip_download + "\n" + new_include, 1)
    else:
        raise SystemExit(f"::error::Unrecognized or ambiguous Rust include in {rel}")
    if text.count(new_include) != 1 or text.count(skip_download) != 1:
        raise SystemExit(f"::error::Core Rust helper/offline mode metadata invalid in {rel}")

    old_runtime_dep = "DEPENDS:=$(RUST_ARCH_DEPENDS)"
    new_runtime_dep = "DEPENDS:=$(RUST_PKG_DEPENDS)"
    if text.count(old_runtime_dep) == 1:
        text = text.replace(old_runtime_dep, new_runtime_dep, 1)
    elif text.count(new_runtime_dep) != 1:
        raise SystemExit(f"::error::Rust runtime dependency is missing or ambiguous in {rel}")

    if rel.endswith("airoha-pon-daemons/Makefile"):
        old_release = "PKG_RELEASE:=5"
        new_release = "PKG_RELEASE:=6"
        if old_release in text:
            if text.count(old_release) != 1:
                raise SystemExit(f"::error::Unexpected package release count in {rel}")
            text = text.replace(old_release, new_release, 1)
        elif new_release not in text:
            raise SystemExit(f"::error::Unexpected daemon package release in {rel}")

    obsolete_dep = "PKG_BUILD_DEPENDS:=rust/host"
    dep_lines = [line for line in text.splitlines(keepends=True)
                 if line.strip() != obsolete_dep]
    if len(dep_lines) != len(text.splitlines(keepends=True)):
        text = "".join(dep_lines)
    if "rust/host" in text:
        raise SystemExit(f"::error::Obsolete rust/host dependency remains in {rel}")
    if new_include not in text:
        raise SystemExit(f"::error::Core rust-package.mk include missing in {rel}")

    path.write_text(text, encoding="utf-8")
    print(f"[OK] Corrected Rust package metadata: {rel}")

luci_pkg = Path("feeds/pon_userspace/luci-app-pon/Makefile")
if not luci_pkg.is_file():
    raise SystemExit("::error::Required PON LuCI Makefile missing")
luci_text = luci_pkg.read_text(encoding="utf-8")
if "PKG_RELEASE:=6" in luci_text:
    if luci_text.count("PKG_RELEASE:=6") != 1:
        raise SystemExit("::error::Unexpected luci-app-pon package release count")
    luci_text = luci_text.replace("PKG_RELEASE:=6", "PKG_RELEASE:=7", 1)
elif "PKG_RELEASE:=7" not in luci_text:
    raise SystemExit("::error::Unexpected luci-app-pon package release")
luci_pkg.write_text(luci_text, encoding="utf-8")
print("[OK] Bumped luci-app-pon package release to 7")
PY

# Re-index and install the corrected package Makefiles before dependent steps.
./scripts/feeds install -p pon_userspace -f
# The feed installer may leave an already-installed package directory stale.
# Mirror the corrected metadata into the installed package tree and assert both copies.
python3 - <<'PY'
from pathlib import Path

for name in ("airoha-pon-daemons", "airoha-ponctl"):
    for root in (Path("feeds/pon_userspace"), Path("package/feeds/pon_userspace")):
        path = root / name / "Makefile"
        if not path.is_file():
            raise SystemExit(f"::error::Installed PON Rust package Makefile missing: {path}")
        text = path.read_text(encoding="utf-8")
        old_include = "include $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk"
        new_include = "include $(INCLUDE_DIR)/rust-package.mk"
        skip_download = "PKG_SKIP_DOWNLOAD:=1"
        if text.count(old_include) == 1:
            text = text.replace(old_include, skip_download + "\n" + new_include, 1)
        elif text.count(new_include) == 1:
            if text.count(skip_download) == 0:
                text = text.replace(new_include, skip_download + "\n" + new_include, 1)
        else:
            raise SystemExit(f"::error::Rust helper include missing or ambiguous in {path}")
        lines = [line for line in text.splitlines(keepends=True)
                 if line.strip() != "PKG_BUILD_DEPENDS:=rust/host"]
        text = "".join(lines)
        old_runtime_dep = "DEPENDS:=$(RUST_ARCH_DEPENDS)"
        new_runtime_dep = "DEPENDS:=$(RUST_PKG_DEPENDS)"
        if text.count(old_runtime_dep) == 1:
            text = text.replace(old_runtime_dep, new_runtime_dep, 1)
        elif text.count(new_runtime_dep) != 1:
            raise SystemExit(f"::error::Rust runtime dependency is missing or ambiguous in {path}")
        if (
            "rust/host" in text
            or text.count("include $(INCLUDE_DIR)/rust-package.mk") != 1
            or text.count("PKG_SKIP_DOWNLOAD:=1") != 1
            or text.count("DEPENDS:=$(RUST_PKG_DEPENDS)") != 1
        ):
            raise SystemExit(f"::error::PON Rust metadata not corrected in {path}")
        path.write_text(text, encoding="utf-8")
        print(f"[OK] Verified corrected Rust metadata: {path}")
PY

if [ -d "./feeds/pon_drivers" ] && [ -f "$TOP_DIR/patches/05-pon-drivers-xgpon-rx-mbi-recovery.patch" ]; then
    XPON_SRC="./feeds/pon_drivers/airoha-xpon/src/airoha-xpon-xgpon.c"
    if ! grep -Fq "static unsigned int rx_mbi_threshold = 3;" "$XPON_SRC" 2>/dev/null; then
        echo "--> Applying default-enabled XG-PON RX MBI overrun recovery..."
        apply_feed_patch "./feeds/pon_drivers" "patches/05-pon-drivers-xgpon-rx-mbi-recovery.patch"
    fi
    for marker in \
        "static unsigned int rx_mbi_threshold = 3;" \
        "module_param(rx_mbi_threshold, uint, 0644);" \
        "atomic_cmpxchg(&xpon->mac_restart_pending, 0," \
        "mod_delayed_work(system_wq, &xpon->link_work, 0)"; do
        grep -Fq "$marker" "$XPON_SRC" || {
            echo "::error::PON MBI default recovery marker missing: $marker" >&2
            exit 1
        }
    done
    ./scripts/feeds install -p pon_drivers -f
fi

if [ -d "./feeds/pon_drivers" ] && [ -f "$TOP_DIR/patches/01-pon-drivers-epon-laser-recovery.patch" ]; then
    echo "--> Applying EN7572 burst laser latch recovery and EPON LLID reopen patch..."
    if ! grep -q "EN7572_READY_CONFIRM" "./feeds/pon_drivers/airoha-pon-frontends/src/airoha-en7572.c" 2>/dev/null; then
        apply_feed_patch "./feeds/pon_drivers" "patches/01-pon-drivers-epon-laser-recovery.patch"
    fi
    for marker in \
        "EN7572_READY_CONFIRM" \
        "airoha_xpon_reopen_work" \
        "reopen_holding" \
        "registration_epoch"; do
        grep -R -q "$marker" ./feeds/pon_drivers/airoha-pon-frontends/src ./feeds/pon_drivers/airoha-xpon/src || {
            echo "::error::PON EPON recovery marker missing: $marker" >&2
            exit 1
        }
    done
    # Package release bumps are kept out of the driver patch: the feed Makefiles
    # are installed/re-indexed independently and must be updated explicitly here.
    python3 - <<'PY'
from pathlib import Path

releases = {
    "feeds/pon_drivers/airoha-pon-frontends/Makefile": ("PKG_RELEASE:=14", "PKG_RELEASE:=15"),
    "feeds/pon_drivers/airoha-xpon/Makefile": ("PKG_RELEASE:=72", "PKG_RELEASE:=73"),
}
for rel, (old, new) in releases.items():
    path = Path(rel)
    if not path.is_file():
        raise SystemExit(f"::error::PON driver Makefile missing: {rel}")
    text = path.read_text(encoding="utf-8")
    if old in text:
        if text.count(old) != 1:
            raise SystemExit(f"::error::Unexpected package release count in {rel}")
        text = text.replace(old, new, 1)
    elif new not in text:
        raise SystemExit(f"::error::Unexpected package release in {rel}")
    path.write_text(text, encoding="utf-8")
    print(f"[OK] Bumped {rel} to {new.split(':=', 1)[1]}")
PY
    ./scripts/feeds install -p pon_drivers -f
fi

# Keep EPON recovery constants anchored to the pinned driver's stable
# recovery-timing block; the current PON05 patch no longer adds a header constant.
python3 - <<'PY'
from pathlib import Path

header = Path("feeds/pon_drivers/airoha-xpon/src/airoha-xpon-private.h")
source = header.read_text(encoding="utf-8")
anchor = "#define AIROHA_XPON_FULL_REINIT_PERIOD 5\n"
definitions = {
    "AIROHA_XPON_REOPEN_DISCHARGE_MS": "1000",
    "AIROHA_XPON_REOPEN_MIN_MS": "5000",
    "AIROHA_XPON_REOPEN_RETRY_MS": "30000",
    "AIROHA_XPON_REOPEN_RELOAD_AT": "3",
    "AIROHA_XPON_TX_DARK_MS": "5000",
}
if source.count(anchor) != 1:
    raise SystemExit("::error::Stable xPON recovery anchor missing/ambiguous for EPON reopen overlay")

import re
missing = []
for name, expected in definitions.items():
    matches = re.findall(
        rf"^\s*#define\s+{re.escape(name)}\s+(\S+)\s*$",
        source,
        flags=re.MULTILINE,
    )
    if len(matches) > 1:
        raise SystemExit(f"::error::Duplicate EPON reopen constant: {name}")
    if matches:
        if matches[0] != expected:
            raise SystemExit(
                f"::error::Unexpected value for {name}: {matches[0]} (expected {expected})"
            )
    else:
        missing.append(name)

if missing:
    addition_by_name = {
        "AIROHA_XPON_REOPEN_DISCHARGE_MS": "/* A real line close/open is the measured recovery for a wedged EPON LLID epoch. */\n#define AIROHA_XPON_REOPEN_DISCHARGE_MS 1000\n",
        "AIROHA_XPON_REOPEN_MIN_MS": "/* Floor and retry backoff prevent an unrecoverable line from flapping continuously. */\n#define AIROHA_XPON_REOPEN_MIN_MS       5000\n",
        "AIROHA_XPON_REOPEN_RETRY_MS": "#define AIROHA_XPON_REOPEN_RETRY_MS     30000\n",
        "AIROHA_XPON_REOPEN_RELOAD_AT": "/* Escalate to an optical frontend firmware reload on the third unsuccessful reopen. */\n#define AIROHA_XPON_REOPEN_RELOAD_AT    3\n",
        "AIROHA_XPON_TX_DARK_MS": "/* A gate still dark after the measured warm-up interval is treated as wedged. */\n#define AIROHA_XPON_TX_DARK_MS          5000\n",
    }
    addition = "".join(addition_by_name[name] for name in definitions if name in missing)
    source = source.replace(anchor, anchor + "\n" + addition, 1)
    header.write_text(source, encoding="utf-8")

final_source = header.read_text(encoding="utf-8")
for name, expected in definitions.items():
    matches = re.findall(
        rf"^\s*#define\s+{re.escape(name)}\s+(\S+)\s*$",
        final_source,
        flags=re.MULTILINE,
    )
    if matches != [expected]:
        raise SystemExit(f"::error::EPON reopen constant invalid after overlay: {name}={matches}")
print("[OK] EPON reopen constants validated; only missing definitions were added")
PY



# 6. 集成 XG-PON O5 ranging ACK 修复与共享组播 GEM RX 门控。
# PON09 必须先于 PON10：后者的 PLOAM 修改以 PON09 输出为基线。
if [ -d "./feeds/pon_drivers" ] && [ -f "$TOP_DIR/patches/09-pon-drivers-xgpon-o5-ranging-ack-fix.patch" ]; then
    XPON_PLOAM="./feeds/pon_drivers/airoha-xpon/src/airoha-xpon-ploam.c"
    # TX_SYNC_READY is already used by the baseline TX-arm path; it is not
    # an idempotence marker for the O5 ranging patch. Detect the O5-specific
    # bounded poll instead, otherwise the patch is silently skipped.
    if ! grep -q "sync_ret" "$XPON_PLOAM" 2>/dev/null; then
        echo "--> Applying XG-PON O5 ranging ACK / PIK index fix..."
        apply_feed_patch "./feeds/pon_drivers" "patches/09-pon-drivers-xgpon-o5-ranging-ack-fix.patch"
    fi
    for marker in \
        "AIROHA_XGPON_CUR_PIK_INDEX" \
        "sync_ret" \
        "readl_poll_timeout(" \
        "AIROHA_XGPON_TX_SYNC_READY" \
        "usleep_range(250, 400)"; do
        grep -Fq "$marker" "$XPON_PLOAM" || {
            echo "::error::XG-PON O5 ranging marker missing: $marker" >&2
            exit 1
        }
    done
fi

if [ -d "./feeds/pon_drivers" ] && [ -f "$TOP_DIR/patches/10-pon-drivers-multicast-gem-rx-gate.patch" ]; then
    XPON_PLOAM="./feeds/pon_drivers/airoha-xpon/src/airoha-xpon-ploam.c"
    XPON_CONTROL="./feeds/pon_drivers/airoha-xpon/src/airoha-xpon-control.c"
    XPON_MAIN="./feeds/pon_drivers/airoha-xpon/src/airoha-xpon-main.c"
    XPON_PRIVATE="./feeds/pon_drivers/airoha-xpon/src/airoha-xpon-private.h"

    if ! grep -q "multicast_gem_rx_show" "$XPON_CONTROL" 2>/dev/null; then
        echo "--> Applying multicast GEM RX gate (including bridge-aware subscription detection)..."
        apply_feed_patch "./feeds/pon_drivers" "patches/10-pon-drivers-multicast-gem-rx-gate.patch"
    fi

    # Do not switch the live IPTV path to AUTO until runtime validation with
    # pon0.69 / rtp2httpd is complete. Keep the safe compatibility default ON.
    python3 - <<'PY'
from pathlib import Path

def replace_once(path, old, new, marker, label):
    source = path.read_text(encoding="utf-8")
    old_count = source.count(old)
    marker_count = source.count(marker)
    if marker_count == 1:
        if old_count not in (0, 1):
            raise SystemExit(f"::error::Unexpected duplicate {label} anchor in {path}")
        return
    if marker_count != 0 or old_count != 1:
        raise SystemExit(
            f"::error::Unexpected {label} insertion state in {path}: "
            f"anchor={old_count}, marker={marker_count}"
        )
    path.write_text(source.replace(old, new, 1), encoding="utf-8")

ploam = Path("feeds/pon_drivers/airoha-xpon/src/airoha-xpon-ploam.c")
private = Path("feeds/pon_drivers/airoha-xpon/src/airoha-xpon-private.h")
main = Path("feeds/pon_drivers/airoha-xpon/src/airoha-xpon-main.c")

source = ploam.read_text(encoding="utf-8")
old = """\t\tsync_ret = readl_poll_timeout(
\t\t\txpon->xgpon_base + AIROHA_XGPON_DBG_RESYNC, resync,
\t\t\tresync & AIROHA_XGPON_TX_SYNC_READY, 10, 3000);
\t\txpon->lifecycle = AIROHA_XPON_OPERATIONAL;"""
new = """\t\tsync_ret = readl_poll_timeout(
\t\t\txpon->xgpon_base + AIROHA_XGPON_DBG_RESYNC, resync,
\t\t\tresync & AIROHA_XGPON_TX_SYNC_READY, 10, 3000);
\t\tif (sync_ret) {
\t\t\t/* Do not advertise O5 while the TX timing engine is unsynchronized. */
\t\t\tairoha_xpon_set_onu_state(xpon, AIROHA_XGPON_O4);
\t\t\tdev_warn(xpon->dev,
\t\t\t\t "PLOAM: TX sync timeout after ranging (EqD=0x%08x, err=%d); staying in O4\\n",
\t\t\t\t eqd, sync_ret);
\t\t\treturn sync_ret;
\t\t}
\t\txpon->lifecycle = AIROHA_XPON_OPERATIONAL;"""
replace_once(
    ploam, old, new, "staying in O4",
    "O5 TX_SYNC_READY timeout guard"
)

# Validate only after the PON10 overlay has inserted the O4 rollback. PON09
# supplies the bounded poll; PON10's local overlay adds the failure guard.
source = ploam.read_text(encoding="utf-8")
start = source.find("sync_ret = readl_poll_timeout(")
if start < 0:
    raise SystemExit("::error::O5 TX_SYNC_READY bounded poll not found")
end = source.find("xpon->lifecycle = AIROHA_XPON_OPERATIONAL;", start)
if end < 0:
    raise SystemExit("::error::O5 operational transition not found after TX sync poll")
block = source[start:end]
required = (
    "if (sync_ret)",
    "airoha_xpon_set_onu_state(xpon, AIROHA_XGPON_O4);",
    "return sync_ret;",
)
if any(token not in block for token in required):
    raise SystemExit("::error::O5 TX sync timeout does not safely return to O4")
print("[OK] O5 ranging bounded poll and timeout-to-O4 guard validated")

# PON01 inserts reopen_work at the same struct member position used by
# upstream PON10 for mcast_work. Integrate the multicast member after it
# explicitly, rather than relying on a fragile three-way hunk merge.
replace_once(
    private,
    "#define AIROHA_XPON_MAX_DATA_PATHS 32\n",
    "#define AIROHA_XPON_MAX_DATA_PATHS 32\n\n"
    "enum airoha_xpon_mcast_gem_mode {\n"
    "\tAIROHA_XPON_MCAST_GEM_OFF = 0,\n"
    "\tAIROHA_XPON_MCAST_GEM_ON = 1,\n"
    "\tAIROHA_XPON_MCAST_GEM_AUTO = 2,\n"
    "};\n",
    "enum airoha_xpon_mcast_gem_mode",
    "multicast GEM mode enum"
)
replace_once(
    private,
    "\tu8 tcont;\n\tbool configured;\n};",
    "\tu8 tcont;\n\tbool configured;\n"
    "\t/* Hardware RX gate for shared downstream multicast GEMs (Class 281). */\n"
    "\tu8 multicast_gem_mode;\n"
    "\tbool multicast_gem_active;\n"
    "\tunsigned long multicast_idle_since;\n"
    "\tunsigned int multicast_gem_toggles;\n};",
    "multicast_gem_mode",
    "multicast GEM data-path state"
)
replace_once(
    private,
    "\tstruct delayed_work reopen_work;\n",
    "\tstruct delayed_work reopen_work;\n"
    "\t/* Polls PON netdev and upper-bridge memberships to gate multicast GEMs. */\n"
    "\tstruct delayed_work mcast_work;\n",
    "struct delayed_work mcast_work;",
    "multicast GEM work member"
)
replace_once(
    private,
    "#define AIROHA_XPON_LINK_POLL_MS         250\n",
    "#define AIROHA_XPON_LINK_POLL_MS         250\n"
    "#define AIROHA_XPON_MCAST_POLL_MS        100\n"
    "#define AIROHA_XPON_MCAST_IDLE_CLOSE_MS  5000\n",
    "AIROHA_XPON_MCAST_IDLE_CLOSE_MS",
    "multicast GEM polling constants"
)
replace_once(
    private,
    "void airoha_xpon_retry_data_paths(struct airoha_xpon *xpon);\n",
    "void airoha_xpon_retry_data_paths(struct airoha_xpon *xpon);\n"
    "const char *airoha_xpon_mcast_gem_mode_name(u8 mode);\n"
    "u8 airoha_xpon_default_mcast_gem_mode(void);\n"
    "int airoha_xpon_set_multicast_gem_mode(struct airoha_xpon *xpon, u8 mode);\n"
    "void airoha_xpon_mcast_work(struct work_struct *work);\n",
    "void airoha_xpon_mcast_work(struct work_struct *work);",
    "multicast GEM declarations"
)

# PON01 adds its own delayed worker init/cancellation and removal barriers.
# Keep both work items initialized and drained, with independent checks.
replace_once(
    main,
    "\tcancel_delayed_work_sync(&xpon->link_work);\n",
    "\tcancel_delayed_work_sync(&xpon->link_work);\n"
    "\tcancel_delayed_work_sync(&xpon->mcast_work);\n",
    "\tcancel_delayed_work_sync(&xpon->mcast_work);",
    "multicast GEM stop cancellation"
)
replace_once(
    main,
    "\tINIT_DELAYED_WORK(&xpon->reopen_work, airoha_xpon_reopen_work);\n",
    "\tINIT_DELAYED_WORK(&xpon->reopen_work, airoha_xpon_reopen_work);\n"
    "\tINIT_DELAYED_WORK(&xpon->mcast_work, airoha_xpon_mcast_work);\n",
    "INIT_DELAYED_WORK(&xpon->mcast_work, airoha_xpon_mcast_work);",
    "multicast GEM work initialization"
)
replace_once(
    main,
    "\tatomic_set(&xpon->epon.register_request_count, 0);\n",
    "\tatomic_set(&xpon->epon.register_request_count, 0);\n"
    "\txpon->data_path.multicast_gem_mode =\n"
    "\t\tairoha_xpon_default_mcast_gem_mode();\n",
    "airoha_xpon_default_mcast_gem_mode();",
    "multicast GEM default mode initialization"
)
replace_once(
    main,
    "\tWRITE_ONCE(xpon->removing, true);\n"
    "\tcancel_delayed_work_sync(&xpon->reopen_work);\n",
    "\tWRITE_ONCE(xpon->removing, true);\n"
    "\tcancel_delayed_work_sync(&xpon->reopen_work);\n"
    "\tcancel_delayed_work_sync(&xpon->mcast_work);\n",
    "\tWRITE_ONCE(xpon->removing, true);\n"
    "\tcancel_delayed_work_sync(&xpon->reopen_work);\n"
    "\tcancel_delayed_work_sync(&xpon->mcast_work);\n",
    "multicast GEM remove cancellation"
)

makefile = Path("feeds/pon_drivers/airoha-xpon/Makefile")
mk = makefile.read_text(encoding="utf-8")
old_release, new_release = "PKG_RELEASE:=73", "PKG_RELEASE:=74"
if mk.count(old_release) == 1:
    mk = mk.replace(old_release, new_release, 1)
elif mk.count(new_release) != 1:
    raise SystemExit("::error::Unexpected airoha-xpon package release; expected 73 or 74")
makefile.write_text(mk, encoding="utf-8")

main_source = main.read_text(encoding="utf-8")
private_source = private.read_text(encoding="utf-8")
if main_source.count("cancel_delayed_work_sync(&xpon->mcast_work);") != 2:
    raise SystemExit("::error::mcast_work must be drained in controller_stop and remove")
if main_source.count("INIT_DELAYED_WORK(&xpon->mcast_work, airoha_xpon_mcast_work);") != 1:
    raise SystemExit("::error::mcast_work initialization is missing or duplicated")
remove_body = main_source.split("static void airoha_xpon_remove", 1)[1]
remove_cancel = remove_body.find("cancel_delayed_work_sync(&xpon->mcast_work);")
controller_unregister = remove_body.find("airoha_eth_pon_unregister_controller")
if remove_cancel < 0 or controller_unregister < 0 or remove_cancel > controller_unregister:
    raise SystemExit("::error::remove() must drain mcast_work before controller unregister")
if private_source.count("struct delayed_work mcast_work;") != 1:
    raise SystemExit("::error::mcast_work member is missing or duplicated")
for path, marker in [
    (private, "enum airoha_xpon_mcast_gem_mode"),
    (private, "struct delayed_work mcast_work;"),
    (private, "AIROHA_XPON_MCAST_IDLE_CLOSE_MS"),
    (private, "void airoha_xpon_mcast_work(struct work_struct *work);"),
    (main, "INIT_DELAYED_WORK(&xpon->mcast_work, airoha_xpon_mcast_work);"),
    (main, "cancel_delayed_work_sync(&xpon->mcast_work);"),
    (ploam, "staying in O4"),
]:
    if marker not in path.read_text(encoding="utf-8"):
        raise SystemExit(f"::error::Multicast/O5 integration marker missing: {marker}")
if mk.count("PKG_RELEASE:=74") != 1:
    raise SystemExit("::error::airoha-xpon package release bump missing")
print("[OK] PON10 driver integration merged with local PON01/PON05 structures")
PY

    for marker in \
        "multicast_gem_rx_show" \
        "multicast_gem_active_show" \
        "netdev_walk_all_upper_dev_rcu" \
        "INIT_DELAYED_WORK(&xpon->mcast_work" \
        "cancel_delayed_work_sync(&xpon->mcast_work" \
        "AIROHA_XPON_MCAST_GEM_ON"; do
        grep -R -F -q "$marker" "$XPON_PLOAM" "$XPON_CONTROL" "$XPON_MAIN" "$XPON_PRIVATE" || {
            echo "::error::Multicast GEM gate marker missing: $marker" >&2
            exit 1
        }
    done
    grep -Fq 'static int multicast_gem_rx = AIROHA_XPON_MCAST_GEM_ON;' "$XPON_PLOAM" || {
        echo "::error::Multicast GEM default must remain ON pending runtime validation" >&2
        exit 1
    }
    grep -Fqx 'PKG_RELEASE:=74' "./feeds/pon_drivers/airoha-xpon/Makefile" || {
        echo "::error::airoha-xpon package release bump missing" >&2
        exit 1
    }
    ./scripts/feeds install -p pon_drivers -f
fi

# 6.1 Reject PON line modes that the AN7581 MAC does not implement safely.
# XG-PON / XGS-PON / 10G-EPON remain enabled; GPON and 1G-EPON must not be selectable.
if [ -d "./feeds/pon_drivers" ] && [ -f "$TOP_DIR/patches/13-pon-drivers-reject-unsupported-modes.patch" ]; then
    XPON_MODE="./feeds/pon_drivers/airoha-xpon/src/airoha-xpon-mode.c"
    if ! grep -Fq "PON line mode %s is not supported by this driver build" "$XPON_MODE" 2>/dev/null; then
        echo "--> Applying AN7581 unsupported GPON / EPON-1G mode guard..."
        apply_feed_patch "./feeds/pon_drivers" "patches/13-pon-drivers-reject-unsupported-modes.patch"
    fi

    python3 - <<'PY'
from pathlib import Path

path = Path("feeds/pon_drivers/airoha-xpon/src/airoha-xpon-mode.c")
source = path.read_text(encoding="utf-8")
entries = {}
for entry in source.split("\n\t},"):
    for name in ("gpon", "xgpon", "xgspon", "epon-1g", "epon-10g-1g", "epon-10g-10g"):
        if f'.name = "{name}"' in entry:
            if name in entries:
                raise SystemExit(f"::error::Duplicate PON mode entry: {name}")
            entries[name] = entry
required = {"gpon", "xgpon", "xgspon", "epon-1g", "epon-10g-1g", "epon-10g-10g"}
if set(entries) != required:
    raise SystemExit(f"::error::Unexpected PON mode table: {sorted(entries)}")
for name in ("gpon", "epon-1g"):
    if ".mac_supported = true" in entries[name]:
        raise SystemExit(f"::error::Unsupported mode is still enabled: {name}")
for name in ("xgpon", "xgspon", "epon-10g-1g", "epon-10g-10g"):
    if ".mac_supported = true" not in entries[name]:
        raise SystemExit(f"::error::Supported mode was unexpectedly disabled: {name}")
setter = source.split("int airoha_xpon_set_mode_locked", 1)[-1]
if "if (!next->mac_supported)" not in setter or "return -EOPNOTSUPP;" not in setter:
    raise SystemExit("::error::Unsupported PON modes are not rejected at mode-set time")

makefile = Path("feeds/pon_drivers/airoha-xpon/Makefile")
mk = makefile.read_text(encoding="utf-8")
if mk.count("PKG_RELEASE:=74") == 1:
    mk = mk.replace("PKG_RELEASE:=74", "PKG_RELEASE:=76", 1)
elif mk.count("PKG_RELEASE:=76") != 1:
    raise SystemExit("::error::Unexpected airoha-xpon release; expected 74 or 76")
makefile.write_text(mk, encoding="utf-8")
print("[OK] PON mode table validated: XG-PON/XGS-PON/10G-EPON enabled; GPON/1G-EPON blocked")
print("[OK] airoha-xpon package release set to 76")
PY
    grep -Fq "PON line mode %s is not supported by this driver build" "$XPON_MODE" || {
        echo "::error::PON unsupported-mode guard is missing" >&2
        exit 1
    }
    ./scripts/feeds install -p pon_drivers -f
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/02-pon-userspace-loid-padding-wire-view.patch" ]; then
    echo "--> Applying LOID padding & wire byte preview patch to pon_userspace..."
    apply_feed_patch "./feeds/pon_userspace" "patches/02-pon-userspace-loid-padding-wire-view.patch"
    # The PON Rust metadata overlay runs before feed indexing, so do not patch
    # this Makefile through a stale Git index. Apply the pon-reopen install
    # integration directly and idempotently after the source patch.
    python3 - <<'PY'
from pathlib import Path

path = Path("feeds/pon_userspace/airoha-ponctl/Makefile")
source = path.read_text(encoding="utf-8")
old_release = "PKG_RELEASE:=1"
new_release = "PKG_RELEASE:=2"
if old_release in source:
    if source.count(old_release) != 1:
        raise SystemExit("::error::Unexpected airoha-ponctl package release count")
    source = source.replace(old_release, new_release, 1)
elif new_release not in source:
    raise SystemExit("::error::Unexpected airoha-ponctl package release")

anchor = "\t$(INSTALL_BIN) ./files/pon.init $(1)/etc/init.d/pon\n"
addition = (
    "\t$(INSTALL_BIN) ./files/pon-reopen.init $(1)/etc/init.d/pon-reopen\n"
    "\t$(INSTALL_DIR) $(1)/usr/libexec\n"
    "\t$(INSTALL_BIN) ./files/pon-reopen $(1)/usr/libexec/pon-reopen\n"
)
if addition not in source:
    if source.count(anchor) != 1:
        raise SystemExit("::error::Unable to locate airoha-ponctl install anchor")
    source = source.replace(anchor, anchor + addition, 1)
path.write_text(source, encoding="utf-8")
if "PKG_RELEASE:=2" not in source or addition not in source:
    raise SystemExit("::error::airoha-ponctl pon-reopen install overlay verification failed")
print("[OK] Applied airoha-ponctl release and pon-reopen install overlay")
PY
    grep -q "pub enum LoidPadding" "./feeds/pon_userspace/airoha-pon-daemons/src/src/config.rs"
    grep -q "pub fn loid_field" "./feeds/pon_userspace/airoha-pon-daemons/src/src/config.rs"
    ./scripts/feeds install -p pon_userspace -f
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/03-pon-userspace-iptv-bridge-mac-fix.patch" ]; then
    echo "--> Applying IPTV bridge MAC flipping root-fix patch to pon_userspace..."
    apply_feed_patch "./feeds/pon_userspace" "patches/03-pon-userspace-iptv-bridge-mac-fix.patch"
    ./scripts/feeds install -p pon_userspace -f
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/07-pon-userspace-ctc-preserve-all-vlans.patch" ]; then
    if ! grep -q "MAX_VLAN_OBJECTS" "./feeds/pon_userspace/airoha-pon-daemons/src/src/oam/ctc.rs" 2>/dev/null; then
        echo "--> Applying CTC OAM preserve-all-VLANs patch (upstream pon-userspace PR #14)..."
        apply_feed_patch "./feeds/pon_userspace" "patches/07-pon-userspace-ctc-preserve-all-vlans.patch"
    fi
    ./scripts/feeds install -p pon_userspace -f
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/08-pon-userspace-huawei-omci-me.patch" ]; then
    if ! grep -q "CLASS_VENDOR_65346" "./feeds/pon_userspace/airoha-pon-daemons/src/src/omci/schema.rs" 2>/dev/null; then
        echo "--> Applying Huawei OLT OMCI vendor ME & ANI-G patch (upstream pon-userspace PR #17)..."
        apply_feed_patch "./feeds/pon_userspace" "patches/08-pon-userspace-huawei-omci-me.patch"
    fi
    ./scripts/feeds install -p pon_userspace -f
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/14-pon-userspace-patch14-me332-reboot-lifecycle.patch" ]; then
    XPON_MIB="./feeds/pon_userspace/airoha-pon-daemons/src/src/omci/mib.rs"
    XPON_OMCI="./feeds/pon_userspace/airoha-pon-daemons/src/src/omci/mod.rs"
    XPON_STATUS="./feeds/pon_userspace/airoha-ponctl/src/src/status.rs"
    XPON_LUCI_STATUS="./feeds/pon_userspace/luci-app-pon/htdocs/luci-static/resources/view/pon/status.js"

    if ! grep -Fq "apply_enhanced_security_updates_atomic" "$XPON_MIB" 2>/dev/null \
        || ! grep -Fq "schedule_system_reboot" "$XPON_OMCI" 2>/dev/null \
        || ! grep -Fq "missing_optical_channels_are_not_synthesized" "$XPON_STATUS" 2>/dev/null; then
        echo "--> Applying Patch 14: transactional OMCI ME 332, deferred ONU-G reboot and DDMI validity tests..."
        apply_feed_patch "./feeds/pon_userspace" "patches/14-pon-userspace-patch14-me332-reboot-lifecycle.patch"
    fi

    for marker in \
        "apply_enhanced_security_updates_atomic" \
        "pending_reboot: bool" \
        "reboot_scheduled: bool" \
        "fn handle_reboot" \
        "cancel_pending_reboot" \
        "schedule_system_reboot" \
        "missing_optical_channels_are_not_synthesized" \
        "voltage_volts" \
        "tx_bias_ma"; do
        grep -R -Fq "$marker" ./feeds/pon_userspace/airoha-pon-daemons/src/src/omci ./feeds/pon_userspace/airoha-ponctl/src/src/status.rs || {
            echo "::error::Patch 14 userspace marker missing: $marker" >&2
            exit 1
        }
    done
    # The daemon runtime changed; bump its package release so cached packages cannot mask Patch 14.
    python3 - <<'PY'
from pathlib import Path

for root in (Path("feeds/pon_userspace"), Path("package/feeds/pon_userspace")):
    path = root / "airoha-pon-daemons/Makefile"
    if not path.is_file():
        raise SystemExit(f"::error::Required PON daemon package Makefile missing: {path}")
    source = path.read_text(encoding="utf-8")
    old_release = "PKG_RELEASE:=6"
    new_release = "PKG_RELEASE:=7"
    if source.count(old_release) == 1:
        source = source.replace(old_release, new_release, 1)
    elif source.count(new_release) != 1:
        raise SystemExit(f"::error::Unexpected airoha-pon-daemons package release in {path}")
    path.write_text(source, encoding="utf-8")
    print(f"[OK] Bumped airoha-pon-daemons package release to 7: {path}")

for root in (Path("feeds/pon_userspace"), Path("package/feeds/pon_userspace")):
    path = root / "luci-app-pon/Makefile"
    if not path.is_file():
        raise SystemExit(f"::error::Required PON LuCI package Makefile missing: {path}")
    source = path.read_text(encoding="utf-8")
    old_release = "PKG_RELEASE:=7"
    new_release = "PKG_RELEASE:=8"
    if source.count(old_release) == 1:
        source = source.replace(old_release, new_release, 1)
    elif source.count(new_release) != 1:
        raise SystemExit(f"::error::Unexpected luci-app-pon package release in {path}")
    path.write_text(source, encoding="utf-8")
    print(f"[OK] Bumped luci-app-pon package release to 8: {path}")
PY
    for marker in "voltage_volts" "tx_bias_ma"; do
        grep -Fq "$marker" "$XPON_LUCI_STATUS" || {
            echo "::error::Patch 14 LuCI optical diagnostic field missing: $marker" >&2
            exit 1
        }
    done
    ./scripts/feeds install -p pon_userspace -f
fi

# Rebase the LOID identity/wire-byte integration onto the newer pinned PON userspace.
# These files also receive upstream active-serial, Huawei CTC and ALCL HGU changes,
# so merge the small local behaviors by explicit, guarded transformations.
python3 - <<'PY'
from pathlib import Path

def replace_once(path, old, new, label):
    source = path.read_text(encoding="utf-8")
    count = source.count(old)
    if count == 1:
        source = source.replace(old, new, 1)
    elif count == 0 and new in source:
        pass
    else:
        raise SystemExit(
            f"::error::Unexpected {label} anchor count in {path}: {count}"
        )
    path.write_text(source, encoding="utf-8")

# OAM configuration: retain active serial/Huawei fields and add explicit LOID padding.
oam_config = Path("feeds/pon_userspace/airoha-pon-daemons/src/src/oam/config.rs")
replace_once(
    oam_config,
    "use crate::config::Section;",
    "use crate::config::{LoidPadding, Section};",
    "OAM LOID config import",
)
replace_once(
    oam_config,
    "    pub loid_password: Vec<u8>,\n    pub ge_ports: u8,",
    "    pub loid_password: Vec<u8>,\n    /// CTC AUTH_RESPONSE has historically right-aligned the LOID by default.\n    pub loid_padding: LoidPadding,\n    pub ge_ports: u8,",
    "OAM LOID config field",
)
replace_once(
    oam_config,
    "            loid_password: Vec::new(),\n            ge_ports: 1,",
    "            loid_password: Vec::new(),\n            loid_padding: LoidPadding::Leading,\n            ge_ports: 1,",
    "OAM LOID config default",
)
replace_once(
    oam_config,
    "        config.validate()?;",
    "        config.loid_padding =\n            LoidPadding::from_option(section.option(\"loid_padding\"), config.loid_padding);\n\n        config.validate()?;",
    "OAM LOID config parser",
)
fixed_right = """pub fn fixed_width_right(value: &[u8], width: usize) -> Vec<u8> {
    let mut output = vec![0; width];
    let copied = value.len().min(width);
    output[width - copied..].copy_from_slice(&value[..copied]);
    output
}

"""
oam_text = oam_config.read_text(encoding="utf-8")
if fixed_right in oam_text:
    oam_text = oam_text.replace(fixed_right, "", 1)
elif "pub fn fixed_width_right" in oam_text:
    raise SystemExit("::error::Unexpected fixed_width_right implementation in OAM config")
oam_config.write_text(oam_text, encoding="utf-8")

# OAM CTC: use one helper for real packet serialization and the status API.
ctc = Path("feeds/pon_userspace/airoha-pon-daemons/src/src/oam/ctc.rs")
replace_once(
    ctc,
    "use super::config::{fixed_width, fixed_width_right, OamConfig};",
    "use super::config::{fixed_width, OamConfig};\nuse crate::config::loid_field;",
    "OAM CTC LOID import",
)
replace_once(
    ctc,
    "response.bytes(&fixed_width_right(&config.loid, 24));",
    "response.bytes(&loid_field(&config.loid, 24, config.loid_padding));",
    "CTC LOID wire serialization",
)
onu_helper = """/// Exact CTC ONU serial/identity bytes returned to the OLT and reported to LuCI.
pub fn onu_sn(
    config: &OamConfig,
    source_mac: [u8; 6],
    _selected_version: Option<u8>,
) -> Vec<u8> {
    if let Some(block) = config.identity_block.as_ref() {
        return block.to_vec();
    }
    if !config.huawei_compat {
        return config.onu_serial(source_mac).to_vec();
    }

    // Huawei CTC identity layout: SN(8), MAC(6), pad(2), HW(6), pad(3),
    // SW(13), pad(2), region(14). The default remains opt-in.
    let mut value = Vec::with_capacity(54);
    value.extend_from_slice(&config.onu_serial(source_mac));
    value.extend_from_slice(&source_mac);
    value.extend_from_slice(&[0, 0]);
    value.extend_from_slice(&fixed_width(&config.hardware_version, 6));
    value.extend_from_slice(&[0, 0, 0]);
    value.extend_from_slice(&fixed_width(&config.software_version, 13));
    value.extend_from_slice(&[0, 0]);
    value.extend_from_slice(&fixed_width(&config.region_code, 14));
    value
}

"""
replace_once(
    ctc,
    "const NO_RESOURCE: u8 = 0x87;\n",
    "const NO_RESOURCE: u8 = 0x87;\n\n" + onu_helper,
    "CTC ONU serial helper insertion",
)
ctc_text = ctc.read_text(encoding="utf-8")
start = ctc_text.find("            LEAF_ONU_SN if object.is_none() => {")
end = ctc_text.find("            LEAF_FIRMWARE_VERSION if object.is_none() => {", start)
if start < 0 or end < 0:
    wanted = "            LEAF_ONU_SN if object.is_none() => Ok(onu_sn(config, source_mac, self.selected_version)),\n"
    if wanted not in ctc_text:
        raise SystemExit("::error::Unable to locate CTC ONU serial GET arm")
else:
    new_arm = "            LEAF_ONU_SN if object.is_none() => Ok(onu_sn(config, source_mac, self.selected_version)),\n"
    ctc_text = ctc_text[:start] + new_arm + ctc_text[end:]
    ctc.write_text(ctc_text, encoding="utf-8")
replace_once(
    ctc,
    "fn hex_bytes(value: &[u8]) -> String {",
    "pub(crate) fn hex_bytes(value: &[u8]) -> String {",
    "CTC status hex helper visibility",
)
ctc_text = ctc.read_text(encoding="utf-8")
if "fixed_width_right" in ctc_text:
    raise SystemExit("::error::Legacy fixed_width_right reference remains in CTC source")
for marker in ("pub fn onu_sn(", "response.bytes(&loid_field(", "pub(crate) fn hex_bytes("):
    if marker not in ctc_text:
        raise SystemExit(f"::error::CTC LOID/status marker missing: {marker}")

# OMCI identity config: maintain ALCL HGU support while adding configurable LOID padding.
omci_config = Path("feeds/pon_userspace/airoha-pon-daemons/src/src/omci/config.rs")
replace_once(
    omci_config,
    "use crate::config::Section;",
    "use crate::config::{LoidPadding, Section};",
    "OMCI LOID config import",
)
replace_once(
    omci_config,
    "    pub loid_password: Vec<u8>,\n    pub operator_id: Vec<u8>,",
    "    pub loid_password: Vec<u8>,\n    /// OMCI LOID attributes historically left-align the value.\n    pub loid_padding: LoidPadding,\n    pub operator_id: Vec<u8>,",
    "OMCI LOID config field",
)
replace_once(
    omci_config,
    "            loid_password: Vec::new(),\n            operator_id: b\"CTC\".to_vec(),",
    "            loid_password: Vec::new(),\n            loid_padding: LoidPadding::Trailing,\n            operator_id: b\"CTC\".to_vec(),",
    "OMCI LOID config default",
)
replace_once(
    omci_config,
    "        config\n    }\n\n    pub fn onu_g_serial",
    "        config.loid_padding =\n            LoidPadding::from_option(section.option(\"loid_padding\"), config.loid_padding);\n\n        config\n    }\n\n    pub fn onu_g_serial",
    "OMCI LOID config parser",
)

# Verify the local status API receives the same active identity and padding config used by the agent.
oam_mod = Path("feeds/pon_userspace/airoha-pon-daemons/src/src/oam/mod.rs").read_text(encoding="utf-8")
if "config.active_serial_number = active_serial_number(interface)?;" not in oam_mod:
    raise SystemExit("::error::Upstream active serial-number handling was lost")
if "config.clone(),\n        source_mac," not in oam_mod:
    raise SystemExit("::error::StatusHub is not receiving the active OAM identity config")
print("[OK] Rebased LOID wire serialization and status identity on pinned PON userspace")
PY




# PON multicast GEM policy: preserve current IPTV behavior by default;
# AUTO/OFF remain explicit operator choices exposed in /etc/config/pon and LuCI.
python3 - <<'PY'
from pathlib import Path

def replace_once(path, old, new, marker, label):
    source = path.read_text(encoding="utf-8")
    old_count = source.count(old)
    marker_count = source.count(marker)
    if marker_count == 1:
        if old_count not in (0, 1):
            raise SystemExit(f"::error::Unexpected duplicate {label} anchor in {path}")
        return
    if marker_count != 0 or old_count != 1:
        raise SystemExit(
            f"::error::Unexpected {label} insertion state in {path}: "
            f"anchor={old_count}, marker={marker_count}"
        )
    path.write_text(source.replace(old, new, 1), encoding="utf-8")

root = Path("feeds/pon_userspace")
config = root / "airoha-ponctl/files/pon.config"
init = root / "airoha-ponctl/files/pon.init"
luci = root / "luci-app-pon/htdocs/luci-static/resources/view/pon/config.js"

for path in (config, init, luci):
    if not path.is_file():
        raise SystemExit(f"::error::Required PON multicast integration file missing: {path}")

replace_once(
    config,
    "\toption reopen_on_boot '1'\n",
    "\toption reopen_on_boot '1'\n"
    "\t# Keep shared IPTV multicast GEMs enabled until AUTO has been validated.\n"
    "\toption multicast_gem_rx 'on'\n",
    "option multicast_gem_rx 'on'",
    "PON config multicast default",
)

helper = """apply_multicast_gem_rx() {
\tlocal device="$1"
\tlocal setting="$2"
\tlocal dev_path="/sys/class/net/$device/xpon/multicast_gem_rx"
\tlocal mod_path="/sys/module/airoha_xpon/parameters/multicast_gem_rx"
\tlocal mod_val

\tcase "$setting" in
\t''|default) setting="on" ;;
\toff|0|no|false) setting="off" ;;
\ton|1|yes|true) setting="on" ;;
\tauto|2) setting="auto" ;;
\t*)
\t\tlogger -t pon "invalid multicast_gem_rx '$setting' for '$device': use on, auto or off"
\t\treturn 1
\t\t;;
\tesac

\tcase "$setting" in
\toff) mod_val="0" ;;
\ton) mod_val="1" ;;
\tauto) mod_val="2" ;;
\tesac

\tif [ -w "$dev_path" ]; then
\t\tprintf '%s\\n' "$setting" > "$dev_path" || {
\t\t\tlogger -t pon "failed to apply multicast_gem_rx='$setting' on $dev_path"
\t\t\treturn 1
\t\t}
\telif [ -w "$mod_path" ]; then
\t\tprintf '%s\\n' "$mod_val" > "$mod_path" || {
\t\t\tlogger -t pon "failed to stage multicast_gem_rx='$mod_val' on $mod_path"
\t\t\treturn 1
\t\t}
\telse
\t\tlogger -t pon "xPON multicast GEM sysfs is not ready for $device; setting will apply on reload"
\tfi
\treturn 0
}

"""
replace_once(
    init,
    "apply_line() {\n",
    helper + "apply_line() {\n",
    "apply_multicast_gem_rx() {",
    "PON init helper insertion",
)
replace_once(
    init,
    "local device mode serial registration macaddr current wanted state",
    "local device mode serial registration macaddr current wanted state mcast_gem",
    "local device mode serial registration macaddr current wanted state mcast_gem",
    "PON init local multicast value",
)
replace_once(
    init,
    '\tconfig_get macaddr "$section" macaddr\n',
    '\tconfig_get macaddr "$section" macaddr\n'
    '\tconfig_get mcast_gem "$section" multicast_gem_rx on\n',
    'config_get mcast_gem "$section" multicast_gem_rx on',
    "PON init multicast UCI read",
)
replace_once(
    init,
    '\t# start_mac() latches dev_addr into the EPON address table on ndo_open,',
    '\tapply_multicast_gem_rx "$device" "$mcast_gem" || return 1\n\n'
    '\t# start_mac() latches dev_addr into the EPON address table on ndo_open,',
    'apply_multicast_gem_rx "$device" "$mcast_gem"',
    "PON init multicast application",
)

marker = "o.description = _('Used only by XG-PON and XGS-PON PLOAM registration; EPON registers with the PON MAC address.');"
selector = """o.description = _('Used only by XG-PON and XGS-PON PLOAM registration; EPON registers with the PON MAC address.');

\t\to = s.option(form.ListValue, 'multicast_gem_rx',
\t\t\t_('Multicast GEM RX Gate'),
\t\t\t_('Hardware receive gate for shared XG-PON multicast GEMs (for example IPTV GEM 4095). On preserves existing IPTV forwarding. Auto opens when multicast membership is detected on the PON interface or an upper bridge, then closes after 5 seconds idle. Validate rtp2httpd/bridge playback before selecting Auto.'));
\t\to.value('on', _('On (compatibility default; always receive)'));
\t\to.value('auto', _('Auto (open on local multicast membership)'));
\t\to.value('off', _('Off (block shared multicast GEMs)'));
\t\to.default = 'on';
\t\to.rmempty = false;
\t\to.depends('mode', '');
\t\t o.depends('mode', 'xgpon');
\t\t o.depends('mode', 'xgspon');""".replace("\t\t o.depends", "\t\to.depends");
replace_once(
    luci,
    marker,
    selector,
    "form.ListValue, 'multicast_gem_rx'",
    "PON LuCI multicast selector",
)

def bump_release(path, old_release, new_release):
    p = root / path
    text = p.read_text(encoding="utf-8")
    old = "PKG_RELEASE:=" + old_release
    new = "PKG_RELEASE:=" + new_release
    if text.count(old) == 1:
        text = text.replace(old, new, 1)
    elif text.count(new) != 1:
        raise SystemExit(f"::error::Unexpected package release in {p}")
    p.write_text(text, encoding="utf-8")

bump_release("airoha-ponctl/Makefile", "2", "3")
bump_release("luci-app-pon/Makefile", "7", "8")

checks = {
    config: ("option multicast_gem_rx 'on'",),
    init: (
        "apply_multicast_gem_rx()",
        'config_get mcast_gem "$section" multicast_gem_rx on',
        'apply_multicast_gem_rx "$device" "$mcast_gem"',
        'auto|2) setting="auto"',
    ),
    luci: (
        "form.ListValue, 'multicast_gem_rx'",
        "o.default = 'on'",
        "Auto opens when multicast membership is detected",
    ),
}
for path, markers in checks.items():
    text = path.read_text(encoding="utf-8")
    for marker in markers:
        if text.count(marker) != 1:
            raise SystemExit(
                f"::error::PON multicast marker count in {path}: "
                f"{marker!r} -> {text.count(marker)}"
            )
print("[OK] PON UCI, init-script and LuCI multicast GEM controls are installed exactly once")
PY
./scripts/feeds install -p pon_userspace -f
# 6.1 修复 LuCI Web 刷写系统在大配置保留压缩超过 5 秒时过早重连刷新页面问题
if [ -d "./feeds/luci" ] && [ -f "$TOP_DIR/patches/04-luci-flash-wait-offline-before-reconnect.patch" ]; then
    if ! grep -q "waitOfflineThenReconnect" "./feeds/luci/modules/luci-mod-system/htdocs/luci-static/resources/view/system/flash.js" 2>/dev/null; then
        echo "--> Applying LuCI flash wait-offline-before-reconnect patch..."
        (cd feeds/luci && git apply --check "$TOP_DIR/patches/04-luci-flash-wait-offline-before-reconnect.patch" && git apply "$TOP_DIR/patches/04-luci-flash-wait-offline-before-reconnect.patch")
    fi
    ./scripts/feeds install -p luci -f luci-mod-system
fi

# 6.2 修复 rtp2httpd init 脚本在未设置可选布尔字段时触发 BusyBox ash "out of range" 警告
RTP2HTTPD_INIT="./feeds/packages/net/rtp2httpd/files/rtp2httpd.init"
if [ -f "$RTP2HTTPD_INIT" ] && grep -q '\[ "\$val" -eq "1" \]' "$RTP2HTTPD_INIT"; then
    echo "--> Patching rtp2httpd init boolean comparisons..."
    sed -i \
        -e 's/\[ "\$val" -eq "1" \]/[ "${val:-0}" = "1" ]/' \
        -e 's/\[ "\$enabled" -eq "1" \]/[ "${enabled:-0}" = "1" ]/' \
        "$RTP2HTTPD_INIT"
    ./scripts/feeds install -p packages -f rtp2httpd || true
fi

# 6.3 禁用 Rust host 编译期 download-ci-llvm，并针对 aarch64 仅编 AArch64;X86 LLVM 后端（冷编译提速 ~75%）
RUST_MAKEFILE="./feeds/packages/lang/rust/Makefile"
if [ -f "$RUST_MAKEFILE" ]; then
    if grep -q 'llvm\.download-ci-llvm=true' "$RUST_MAKEFILE"; then
        echo "--> Disabling rust download-ci-llvm to avoid upstream CI artifact 404..."
        sed -i 's/llvm\.download-ci-llvm=true/llvm.download-ci-llvm=false/g' "$RUST_MAKEFILE"
    fi
    if ! grep -q 'llvm\.targets=AArch64;X86' "$RUST_MAKEFILE" && grep -q 'llvm\.download-ci-llvm=false' "$RUST_MAKEFILE"; then
        echo "--> Restricting host Rust LLVM targets to AArch64;X86 on aarch64..."
        python3 - "$RUST_MAKEFILE" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
txt = p.read_text(encoding="utf-8")
old = "\t--set=llvm.download-ci-llvm=false \\\n"
new = (
    "\t--set=llvm.download-ci-llvm=false \\\n"
    "\t$(if $(CONFIG_aarch64),'--set=llvm.targets=AArch64;X86' '--set=llvm.experimental-targets=') \\\n"
)
if txt.count(old) == 1:
    p.write_text(txt.replace(old, new, 1), encoding="utf-8")
else:
    print(f"Warning: unexpected anchor count ({txt.count(old)}) in {p}", file=sys.stderr)
PY
    fi
fi

# 6.4 修复 openwrt/video Qt5 Kconfig 的反向依赖循环
# qt5base-gui 的 linuxfb 平台插件会 select qt5base-gui；DRM/OpenGL 选项
# 再 depends on qt5base-gui 会形成 select -> depends 的递归依赖。
QT5_CONFIG_IN="./feeds/video/frameworks/qt5/qt5base/Config.in"
if [ -f "$QT5_CONFIG_IN" ]; then
    python3 - "$QT5_CONFIG_IN" <<'PY'
import sys
from pathlib import Path

p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")

# DRM bool option: remove only the package guard that participates in the
# linuxfb -> qt5base-gui select cycle. Keep its type and default unchanged.
drm = '''config BUILD_qt5base-gui_DRM
    bool "Include DRM support"
    depends on PACKAGE_qt5base-gui
    default y
'''
drm_fixed = '''config BUILD_qt5base-gui_DRM
    bool "Include DRM support"
    default y
'''
if drm in s:
    s = s.replace(drm, drm_fixed, 1)
elif drm_fixed not in s:
    raise SystemExit("Error: unexpected Qt5 DRM option layout; refusing unsafe Kconfig edit")

# OpenGL choice: remove its package guard to avoid the same recursive
# dependency pattern while preserving the choice and its default.
choice = '''choice
    prompt "Which OpenGL variant to use"
    default BUILD_qt5base-gui_OPENGL_NONE
    depends on PACKAGE_qt5base-gui
'''
choice_fixed = '''choice
    prompt "Which OpenGL variant to use"
    default BUILD_qt5base-gui_OPENGL_NONE
'''
if choice in s:
    s = s.replace(choice, choice_fixed, 1)
elif choice_fixed not in s:
    raise SystemExit("Error: unexpected Qt5 OpenGL choice layout; refusing unsafe Kconfig edit")

p.write_text(s, encoding="utf-8")
print("[OK] Qt5 DRM and OpenGL recursive dependency guards corrected")
PY
fi

# 7. 规避 Airoha 架构下非必要 feed 循环依赖 (如无用的 squeezelite 音频)
if [ -L "./package/feeds/packages/squeezelite" ]; then
    rm -f "./package/feeds/packages/squeezelite"
fi


# 8. Sync the requested LuCI applications with the reviewed AN758X reference.
# These scripts pin package sources and apply their matching runtime/i18n fixes.
export GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$PWD}"
bash "$GITHUB_WORKSPACE/scripts/replace-luci-app-adguardhome.sh"
python3 "$GITHUB_WORKSPACE/scripts/patch-luci-dashboard-temperature-zh.py" \
    "$PWD/feeds/luci/modules/luci-mod-dashboard/po/zh_Hans/dashboard.po"
bash "$GITHUB_WORKSPACE/scripts/prepare-luci-app-pon-status.sh"
bash "$GITHUB_WORKSPACE/scripts/prepare-luci-app-pppoe-relay.sh"
bash "$GITHUB_WORKSPACE/scripts/prepare-odhcpd.sh"
bash "$GITHUB_WORKSPACE/scripts/prepare-zerotier.sh"
python3 "$GITHUB_WORKSPACE/scripts/patch-luci-base-zh.py" "$PWD/feeds/luci"


# 9. Re-index all feeds after importing pinned/local LuCI sources and fail
# before Kconfig if any requested app, translation, or diagnostic tool is absent.
rm -f tmp/.packageinfo tmp/.targetinfo
rm -f tmp/info/.scan-packageinfo.stamp tmp/info/.scan-targetinfo.stamp
rm -f tmp/.config-package.in tmp/.config-target.in
# Capture the final post-install package metadata scan. Rust host-tool and Qt6
# warnings here indicate a real stale dependency in the final indexed tree.
bash "$GITHUB_WORKSPACE/scripts/prepare-package-scan.sh"
if grep -Eq "WARNING: Makefile .* has a (build )?dependency on '(rust/host|qt6base-[^']+)'" /tmp/ponwrt-prepare-tmpinfo.log; then
    echo "::error::Stale rust/host or disabled Qt6 feed dependency remains in the final package index" >&2
    exit 1
fi
[ -s tmp/.packageinfo ] || { echo "::error::tmp/.packageinfo was not generated"; exit 1; }
for pkg in \
    luci-mod-dashboard luci-i18n-dashboard-zh-cn \
    luci-app-ramfree luci-i18n-ramfree-zh-cn \
    luci-app-mwan3 luci-app-upnp luci-app-autoreboot \
    luci-app-watchcat watchcat luci-app-zerotier zerotier \
    luci-app-smartdns smartdns luci-app-adguardhome adguardhome \
    luci-app-pppoe-relay luci-i18n-pppoe-relay-zh-cn \
    luci-theme-argon luci-app-pon luci-app-pon-status luci-i18n-pon-zh-cn \
    bind-dig tcpdump ip-bridge mtd openssh-sftp-server; do
    grep -qx "Package: $pkg" tmp/.packageinfo || {
        echo "::error::Required package source is not indexed: $pkg"
        grep -n -A6 -B2 "$pkg" tmp/.packageinfo || true
        exit 1
    }
done
echo "[OK] All requested LuCI apps, Chinese catalogs and diagnostic tools are indexed."

echo "=== [PonWrt-ZN504] Build preparation complete ==="
