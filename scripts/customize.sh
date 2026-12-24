#!/usr/bin/env bash
set -euo pipefail

# PonWrt Custom Package & Architecture Integration Script
# Integrates:
# - QWRT Recommended: Airoha PPE / EIP-93, CPUFreq, RAMFree, Diskman, TTYD, FileTransfer
# - QWRT Optional: Samba4, GecoosAC, WOL Ultra
# - Kahen Essence: Temperature RPC (/sbin/tempinfo), Footstrap Theme, Clean Feeds
# - LeoooChen Essence: Line-rate PPPoE / XG-PON offload & High Throughput Buffers
# - Honk eBPF: Zero-copy transparent proxy (Tailscale core removed; runtime dependencies retained)

echo "=== [PonWrt] Preparing build dependencies and custom packages ==="
# Pin and stage the reviewed per-client HQoS LuCI application from the AN7581 reference.
# The package is adapted to open-source TC interfaces; CPU/IFB must never toggle PPE offload.
HQOS_REPO="https://github.com/coolsnowwolf/luci"
HQOS_COMMIT="aa40a0548aa587a67f3750e729bfaad47c158bdd"
HQOS_SOURCE_DIR="$PWD/tmp/hqos-luci-source"
HQOS_DEST="$PWD/package/custom/luci-app-hqos"
rm -rf "$HQOS_SOURCE_DIR" "$HQOS_DEST"
git clone --filter=blob:none --no-checkout --depth=1 "$HQOS_REPO" "$HQOS_SOURCE_DIR"
git -C "$HQOS_SOURCE_DIR" fetch --depth=1 origin "$HQOS_COMMIT"
git -C "$HQOS_SOURCE_DIR" sparse-checkout init --cone
git -C "$HQOS_SOURCE_DIR" sparse-checkout set applications/luci-app-hqos
git -C "$HQOS_SOURCE_DIR" checkout --detach FETCH_HEAD
[ "$(git -C "$HQOS_SOURCE_DIR" rev-parse HEAD)" = "$HQOS_COMMIT" ] || { echo "::error::HQoS source commit mismatch"; exit 1; }
mkdir -p package/custom
cp -a "$HQOS_SOURCE_DIR/applications/luci-app-hqos" "$HQOS_DEST"
python3 "$GITHUB_WORKSPACE/scripts/patch-hqos-package.py" --package "$HQOS_DEST"
CUSTOM_FEED_LINE="src-link custom $PWD/package/custom"
if grep -qE '^src-link[[:space:]]+custom[[:space:]]+' feeds.conf.default; then
    grep -qxF "$CUSTOM_FEED_LINE" feeds.conf.default || { echo "::error::Unexpected custom feed path"; exit 1; }
else
    printf '%s\n' "$CUSTOM_FEED_LINE" >> feeds.conf.default
fi
./scripts/feeds update custom
./scripts/feeds install -f -p custom luci-app-hqos
[ -L package/feeds/custom/luci-app-hqos ] || { echo "::error::HQoS custom feed link missing"; exit 1; }
[ "$(readlink -f package/feeds/custom/luci-app-hqos)" = "$(readlink -f "$HQOS_DEST")" ] || { echo "::error::HQoS package resolves to wrong feed provider"; exit 1; }
echo "[OK] HQoS pinned source staged and indexed; hardware Flow Offload remains protected."


# 1. 确保 luci-app-airoha-npu (NPU/PPE SoC 状态监控) 处于可用状态
if [ ! -d "./package/luci-app-airoha-npu" ]; then
    echo "--> Cloning luci-app-airoha-npu..."
    git clone --depth 1 https://github.com/rchen14b/luci-app-airoha-npu.git ./package/luci-app-airoha-npu
else
    echo "[OK] luci-app-airoha-npu is present"
fi

# 2. 清理历史遗留 Momo 组件
rm -rf ./package/luci-app-momo 2>/dev/null || true
echo "[OK] Momo package removed, Honk ready"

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

# 3.1 集成 MaoFan（猫点饭）v1.3.0 主题与仪表盘 (maofan-data + maofan-stun + luci-theme-maofan + luci-app-maofan)
MAOFAN_COMMIT="721ab754242ca4e39cacb31aaa04b3aae6328709"
MAOFAN_STAMP="./package/maofan-data/.maofan-commit"
if [ ! -d "./package/maofan-data" ] || [ ! -d "./package/maofan-stun" ] || [ ! -d "./package/luci-theme-maofan" ] || [ ! -d "./package/luci-app-maofan" ] || [ "$(cat "$MAOFAN_STAMP" 2>/dev/null || true)" != "$MAOFAN_COMMIT" ]; then
    echo "--> Importing huladabang/luci-theme-maofan@${MAOFAN_COMMIT} (v1.3.0) packages..."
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
if [ -d "./feeds/pon_drivers" ] && [ -f "$TOP_DIR/patches/01-pon-drivers-epon-laser-recovery.patch" ]; then
    echo "--> Applying EN7572 burst laser latch recovery patch to pon_drivers..."
    (cd feeds/pon_drivers && git apply --check "$TOP_DIR/patches/01-pon-drivers-epon-laser-recovery.patch" 2>/dev/null && git apply "$TOP_DIR/patches/01-pon-drivers-epon-laser-recovery.patch") || true
    ./scripts/feeds install -p pon_drivers -f || true
fi

if [ -d "./feeds/pon_drivers" ] && [ -f "$TOP_DIR/patches/05-pon-drivers-xgpon-rx-mbi-recovery.patch" ]; then
    if ! grep -q "static unsigned int rx_mbi_threshold = 10;" "./feeds/pon_drivers/airoha-xpon/src/airoha-xpon-xgpon.c" 2>/dev/null; then
        echo "--> Enabling upstream XG-PON RX MBI overrun recovery (10 events / 10 seconds)..."
        (cd feeds/pon_drivers && git apply --check "$TOP_DIR/patches/05-pon-drivers-xgpon-rx-mbi-recovery.patch" && git apply "$TOP_DIR/patches/05-pon-drivers-xgpon-rx-mbi-recovery.patch")
    fi
    ./scripts/feeds install -p pon_drivers -f
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/02-pon-userspace-loid-padding-wire-view.patch" ]; then
    echo "--> Applying LOID padding & wire byte preview patch to pon_userspace..."
    (cd feeds/pon_userspace && git apply --check "$TOP_DIR/patches/02-pon-userspace-loid-padding-wire-view.patch" 2>/dev/null && git apply "$TOP_DIR/patches/02-pon-userspace-loid-padding-wire-view.patch") || true
    ./scripts/feeds install -p pon_userspace -f || true
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/03-pon-userspace-iptv-bridge-mac-fix.patch" ]; then
    echo "--> Applying IPTV bridge MAC flipping root-fix patch to pon_userspace..."
    (cd feeds/pon_userspace && git apply --check "$TOP_DIR/patches/03-pon-userspace-iptv-bridge-mac-fix.patch" 2>/dev/null && git apply "$TOP_DIR/patches/03-pon-userspace-iptv-bridge-mac-fix.patch") || true
    ./scripts/feeds install -p pon_userspace -f || true
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/07-pon-userspace-ctc-preserve-all-vlans.patch" ]; then
    if ! grep -q "MAX_VLAN_OBJECTS" "./feeds/pon_userspace/airoha-pon-daemons/src/src/oam/ctc.rs" 2>/dev/null; then
        echo "--> Applying CTC OAM preserve-all-VLANs patch (upstream pon-userspace PR #14)..."
        (cd feeds/pon_userspace && git apply --check "$TOP_DIR/patches/07-pon-userspace-ctc-preserve-all-vlans.patch" && git apply "$TOP_DIR/patches/07-pon-userspace-ctc-preserve-all-vlans.patch")
    fi
    ./scripts/feeds install -p pon_userspace -f
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/08-pon-userspace-huawei-omci-me.patch" ]; then
    if ! grep -q "CLASS_VENDOR_65346" "./feeds/pon_userspace/airoha-pon-daemons/src/src/omci/schema.rs" 2>/dev/null; then
        echo "--> Applying Huawei OLT OMCI vendor ME & ANI-G patch (upstream pon-userspace PR #17)..."
        (cd feeds/pon_userspace && git apply --check "$TOP_DIR/patches/08-pon-userspace-huawei-omci-me.patch" && git apply "$TOP_DIR/patches/08-pon-userspace-huawei-omci-me.patch")
    fi
    ./scripts/feeds install -p pon_userspace -f
fi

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


# 8.9 Normalize PON Rust package metadata after all feed installs.
# ImmortalWrt provides rust-package.mk from the core include tree. Rust binaries
# dynamically link libstd-rust when RUST_PREFER_DYNAMIC is enabled, so their
# runtime DEPENDS must use RUST_PKG_DEPENDS. PKG_SKIP_DOWNLOAD disables the
# helper's forced Cargo --offline mode because this feed has no complete vendor tree.
python3 - <<'PY'
from pathlib import Path

files = [
    Path("feeds/pon_userspace/airoha-pon-daemons/Makefile"),
    Path("feeds/pon_userspace/airoha-ponctl/Makefile"),
]
old_include = "include $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk"
core_include = "include $(INCLUDE_DIR)/rust-package.mk"
old_dep = "DEPENDS:=$(RUST_ARCH_DEPENDS)"
new_dep = "DEPENDS:=$(RUST_PKG_DEPENDS)"
skip_download = "PKG_SKIP_DOWNLOAD:=1"

helper = Path("include/rust-package.mk")
if not helper.is_file():
    raise SystemExit("::error::ImmortalWrt core include/rust-package.mk is missing")
helper_text = helper.read_text(encoding="utf-8")
if "CARGO_PKG_ARGS = $(if $(PKG_SKIP_DOWNLOAD),,--offline)" not in helper_text:
    raise SystemExit("::error::Rust helper Cargo offline-mode contract changed; review this fix")

for path in files:
    if not path.is_file():
        raise SystemExit(f"::error::Required PON Rust package Makefile missing: {path}")

    original_text = path.read_text(encoding="utf-8")
    text = original_text
    changed = False

    # Keep the target architecture constraint and add the conditional
    # libstd-rust runtime dependency selected by the core Rust package helper.
    if text.count(old_dep) == 1:
        text = text.replace(old_dep, new_dep, 1)
        changed = True
    elif text.count(new_dep) != 1:
        raise SystemExit(
            f"::error::Expected one Rust runtime dependency expression in {path}"
        )

    lines = []
    for line in text.splitlines(keepends=True):
        if old_include in line:
            if line.strip() != old_include:
                raise SystemExit(f"::error::Unexpected legacy Rust include syntax in {path}")
            line = core_include + "\n"
            changed = True
        elif "rust-package.mk" in line and core_include not in line:
            raise SystemExit(f"::error::Unrecognized Rust helper include in {path}")

        if "rust/host" in line:
            line = line.replace("+rust/host", "").replace("rust/host", "")
            changed = True
            if line.strip() == "PKG_BUILD_DEPENDS:=":
                continue
        lines.append(line)

    text = "".join(lines)
    if text.count(core_include) != 1:
        raise SystemExit(f"::error::Expected exactly one core Rust helper include in {path}")

    # Reinsert one canonical flag immediately before the core helper include.
    # This makes rust-package.mk omit --offline so Cargo can fetch locked crates.
    skip_lines = [line for line in text.splitlines(keepends=True)
                  if line.strip() == skip_download]
    other_skip_lines = [
        line for line in text.splitlines()
        if line.strip().startswith("PKG_SKIP_DOWNLOAD") and line.strip() != skip_download
    ]
    if other_skip_lines:
        raise SystemExit(f"::error::Unexpected PKG_SKIP_DOWNLOAD value in {path}")
    if len(skip_lines) > 1:
        raise SystemExit(f"::error::Duplicate {skip_download} in {path}")

    lines = [line for line in text.splitlines(keepends=True)
             if line.strip() != skip_download]
    include_index = next(
        (i for i, line in enumerate(lines) if line.strip() == core_include),
        None,
    )
    if include_index is None:
        raise SystemExit(f"::error::Core Rust helper include disappeared in {path}")
    lines.insert(include_index, skip_download + "\n")
    text = "".join(lines)

    if (
        text.count(core_include) != 1
        or text.count(skip_download) != 1
        or text.count(new_dep) != 1
        or old_dep in text
        or "rust/host" in text
    ):
        raise SystemExit(f"::error::PON Rust package normalization failed: {path}")

    if text != original_text:
        path.write_text(text, encoding="utf-8")
        print(f"[OK] Enabled Cargo online fetch and normalized Rust metadata: {path}")
    else:
        print(f"[OK] {path} already uses normalized Rust metadata and Cargo online fetch")

    # package/feeds is the indexed package entry; verify it resolves to the
    # same corrected metadata before prepare-tmpinfo refreshes package indexes.
    installed = Path("package/feeds/pon_userspace") / path.relative_to("feeds/pon_userspace")
    if not installed.is_file():
        raise SystemExit(f"::error::Installed PON package entry is missing: {installed}")
    installed_text = installed.read_text(encoding="utf-8")
    if (
        installed_text.count(core_include) != 1
        or installed_text.count(skip_download) != 1
        or installed_text.count(new_dep) != 1
        or "rust/host" in installed_text
    ):
        raise SystemExit(f"::error::Installed PON package metadata is stale: {installed}")

print("[OK] Both PON Rust packages declare libstd-rust and permit Cargo to fetch locked crates.")
PY

# 9. Re-index all feeds after importing pinned/local LuCI sources and fail
# before Kconfig if any requested app, translation, or diagnostic tool is absent.
rm -f tmp/.packageinfo tmp/.targetinfo
rm -f tmp/info/.scan-packageinfo.stamp tmp/info/.scan-targetinfo.stamp
rm -f tmp/.config-package.in tmp/.config-target.in
make -s prepare-tmpinfo OPENWRT_BUILD=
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
