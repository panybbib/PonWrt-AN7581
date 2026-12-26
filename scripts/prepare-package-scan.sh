#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIG_FILES=(configs/an7581.config configs/release.config)
for config in "${CONFIG_FILES[@]}"; do
    [[ -s "$config" ]] || {
        echo "::error::Required package-selection config is missing: $config" >&2
        exit 1
    }
done

# The source packages remain installed and available. Only optional VAAPI /
# OpenGL dependencies are omitted from this metadata scan because none of
# their package outputs or feature options is selected in the router profile.
SELECTED_MEDIA_RE='^(CONFIG_PACKAGE_(ffmpeg|ffprobe|libffmpeg[^=]*|gst1-[^=]*|gstreamer1[^=]*|libgst1[^=]*)|CONFIG_FFMPEG_VAAPI)=(y|m)$'
if grep -En "$SELECTED_MEDIA_RE" "${CONFIG_FILES[@]}"; then
    echo "::error::A FFmpeg/GStreamer package or VAAPI feature is selected; refusing scan-only dependency suppression" >&2
    exit 1
fi

FFMPEG_MAKEFILE="feeds/packages/multimedia/ffmpeg/Makefile"
GST_MAKEFILE="feeds/packages/multimedia/gst1-plugins-base/Makefile"
for makefile in "$FFMPEG_MAKEFILE" "$GST_MAKEFILE"; do
    [[ -f "$makefile" ]] || {
        echo "::error::Expected multimedia Makefile is missing: $makefile" >&2
        exit 1
    }
done

# Confirm the installed feed links resolve to the audited feed sources.
# This prevents editing a same-named repository-owned package by accident.
[[ -L package/feeds/packages/ffmpeg ]] &&
    [[ "$(readlink -f package/feeds/packages/ffmpeg)" == "$(readlink -f feeds/packages/multimedia/ffmpeg)" ]] || {
    echo "::error::FFmpeg feed package link is missing or points to another source" >&2
    exit 1
}
[[ -L package/feeds/packages/gst1-plugins-base ]] &&
    [[ "$(readlink -f package/feeds/packages/gst1-plugins-base)" == "$(readlink -f feeds/packages/multimedia/gst1-plugins-base)" ]] || {
    echo "::error::GStreamer base feed package link is missing or points to another source" >&2
    exit 1
}

BACKUP_DIR="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ponwrt-package-scan.XXXXXX")"
cp -p "$FFMPEG_MAKEFILE" "$BACKUP_DIR/ffmpeg.Makefile"
cp -p "$GST_MAKEFILE" "$BACKUP_DIR/gst1-plugins-base.Makefile"

restore_makefiles() {
    local restore_status=0
    if [[ -f "$BACKUP_DIR/ffmpeg.Makefile" ]]; then
        cp -p "$BACKUP_DIR/ffmpeg.Makefile" "$FFMPEG_MAKEFILE" || restore_status=1
    fi
    if [[ -f "$BACKUP_DIR/gst1-plugins-base.Makefile" ]]; then
        cp -p "$BACKUP_DIR/gst1-plugins-base.Makefile" "$GST_MAKEFILE" || restore_status=1
    fi
    if [[ -d "$BACKUP_DIR" ]]; then
        rm -rf "$BACKUP_DIR" || restore_status=1
    fi
    return "$restore_status"
}
trap restore_makefiles EXIT

python3 - "$FFMPEG_MAKEFILE" "$GST_MAKEFILE" <<'PY'
from pathlib import Path
import sys

ffmpeg = Path(sys.argv[1])
gst = Path(sys.argv[2])

ffmpeg_text = ffmpeg.read_text(encoding="utf-8")
ffmpeg_anchor = "\t+FFMPEG_VAAPI:libva \\\n"
if ffmpeg_text.count(ffmpeg_anchor) != 1:
    raise SystemExit(
        "::error::FFmpeg VAAPI dependency anchor changed; refusing an unsafe scan overlay"
    )
ffmpeg.write_text(ffmpeg_text.replace(ffmpeg_anchor, "", 1), encoding="utf-8")

gst_text = gst.read_text(encoding="utf-8")
replacements = (
    ("+libmesa +libwayland +libgudev", "+libgudev"),
    ("+libgraphene +libjpeg +libpng", "+libjpeg +libpng"),
)
for old, new in replacements:
    if gst_text.count(old) != 1:
        raise SystemExit(
            f"::error::GStreamer dependency anchor changed or duplicated: {old!r}"
        )
    gst_text = gst_text.replace(old, new, 1)
gst.write_text(gst_text, encoding="utf-8")
print("[OK] Applied temporary FFmpeg VAAPI and GStreamer OpenGL dependency scan overlay")
PY

# Retain original source contents and timestamps. The generated package index
# is the only artifact that sees the temporary metadata-only dependency view.
set +e
make -s prepare-tmpinfo OPENWRT_BUILD= 2>&1 | tee /tmp/ponwrt-prepare-tmpinfo.log
scan_status=("${PIPESTATUS[@]}")
set -e
restore_makefiles
trap - EXIT

if [[ "${scan_status[0]:-1}" -ne 0 || "${scan_status[1]:-1}" -ne 0 ]]; then
    echo "::error::prepare-tmpinfo failed while scanning the filtered optional multimedia dependencies" >&2
    exit 1
fi

if grep -Eq "WARNING: Makefile .* has a (build )?dependency on '(libva|libmesa|libwayland|libgraphene)'" /tmp/ponwrt-prepare-tmpinfo.log; then
    echo "::error::Disabled multimedia dependency warnings remain after the scan-only overlay" >&2
    exit 1
fi

[[ -s tmp/.packageinfo ]] || {
    echo "::error::tmp/.packageinfo was not generated" >&2
    exit 1
}

echo "[OK] FFmpeg/GStreamer sources and original Makefiles retained; disabled optional dependencies omitted from this metadata scan only."
