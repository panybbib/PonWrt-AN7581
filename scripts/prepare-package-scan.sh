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
SELECTED_MEDIA_RE='^(CONFIG_PACKAGE_(ffmpeg|ffprobe|libffmpeg[^=]*|gst1-[^=]*|gstreamer1[^=]*|libgst1[^=]*|libgstreamer1)|CONFIG_FFMPEG_VAAPI)=(y|m)'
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

# Apply the metadata-only dependency view only for feed sources currently
# linked into package/. During the first feeds-install scan neither link exists.
ACTIVE_MAKEFILES=()
OVERLAY_ARGS=()
BACKUP_FILES=()
BACKUP_DIR=""

if [[ -L package/feeds/packages/ffmpeg ]]; then
    [[ "$(readlink -f package/feeds/packages/ffmpeg)" == "$(readlink -f feeds/packages/multimedia/ffmpeg)" ]] || {
        echo "::error::FFmpeg feed package link points to an unexpected source" >&2
        exit 1
    }
    ACTIVE_MAKEFILES+=("$FFMPEG_MAKEFILE")
    OVERLAY_ARGS+=(ffmpeg "$FFMPEG_MAKEFILE")
elif [[ -e package/feeds/packages/ffmpeg ]]; then
    echo "::error::FFmpeg package path exists but is not the expected feed symlink" >&2
    exit 1
fi

if [[ -L package/feeds/packages/gst1-plugins-base ]]; then
    [[ "$(readlink -f package/feeds/packages/gst1-plugins-base)" == "$(readlink -f feeds/packages/multimedia/gst1-plugins-base)" ]] || {
        echo "::error::GStreamer base package link points to an unexpected source" >&2
        exit 1
    }
    ACTIVE_MAKEFILES+=("$GST_MAKEFILE")
    OVERLAY_ARGS+=(gstreamer "$GST_MAKEFILE")
elif [[ -e package/feeds/packages/gst1-plugins-base ]]; then
    echo "::error::GStreamer base package path exists but is not the expected feed symlink" >&2
    exit 1
fi

restore_makefiles() {
    local restore_status=0
    local i
    for i in "\${!ACTIVE_MAKEFILES[@]}"; do
        cp -p "\${BACKUP_FILES[$i]}" "\${ACTIVE_MAKEFILES[$i]}" || restore_status=1
    done
    if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
        rm -rf "$BACKUP_DIR" || restore_status=1
    fi
    return "$restore_status"
}

if (( \${#ACTIVE_MAKEFILES[@]} > 0 )); then
    BACKUP_DIR="$(mktemp -d "\${RUNNER_TEMP:-\${TMPDIR:-/tmp}}/ponwrt-package-scan.XXXXXX")"
    for i in "\${!ACTIVE_MAKEFILES[@]}"; do
        BACKUP_FILES[$i]="$BACKUP_DIR/\${i}.Makefile"
        cp -p "\${ACTIVE_MAKEFILES[$i]}" "\${BACKUP_FILES[$i]}"
    done
    trap restore_makefiles EXIT

    python3 - "\${OVERLAY_ARGS[@]}" <<'PY'
from pathlib import Path
import sys

args = sys.argv[1:]
if len(args) % 2:
    raise SystemExit("::error::Invalid multimedia scan overlay arguments")

for kind, raw_path in zip(args[0::2], args[1::2]):
    path = Path(raw_path)
    source = path.read_text(encoding="utf-8")

    if kind == "ffmpeg":
        anchor = "\t+FFMPEG_VAAPI:libva \\\n"
        if source.count(anchor) != 1:
            raise SystemExit(
                "::error::FFmpeg VAAPI dependency anchor changed; refusing an unsafe scan overlay"
            )
        source = source.replace(anchor, "", 1)
    elif kind == "gstreamer":
        replacements = (
            ("+libmesa +libwayland +libgudev", "+libgudev"),
            ("+libgraphene +libjpeg +libpng", "+libjpeg +libpng"),
        )
        for old, new in replacements:
            if source.count(old) != 1:
                raise SystemExit(
                    f"::error::GStreamer dependency anchor changed or duplicated: {old!r}"
                )
            source = source.replace(old, new, 1)
    else:
        raise SystemExit(f"::error::Unknown multimedia scan overlay: {kind}")

    path.write_text(source, encoding="utf-8")
    print(f"[OK] Applied temporary {kind} optional-dependency scan overlay")
PY
else
    echo "[INFO] No FFmpeg/GStreamer feed links are installed yet; running the initial package scan without media overlays."
fi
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

# Apply the metadata-only dependency view only for feed sources currently
# linked into package/. During the first feeds-install scan neither link exists.
ACTIVE_MAKEFILES=()
OVERLAY_ARGS=()
BACKUP_FILES=()
BACKUP_DIR=""

if [[ -L package/feeds/packages/ffmpeg ]]; then
    [[ "$(readlink -f package/feeds/packages/ffmpeg)" == "$(readlink -f feeds/packages/multimedia/ffmpeg)" ]] || {
        echo "::error::FFmpeg feed package link points to an unexpected source" >&2
        exit 1
    }
    ACTIVE_MAKEFILES+=("$FFMPEG_MAKEFILE")
    OVERLAY_ARGS+=(ffmpeg "$FFMPEG_MAKEFILE")
elif [[ -e package/feeds/packages/ffmpeg ]]; then
    echo "::error::FFmpeg package path exists but is not the expected feed symlink" >&2
    exit 1
fi

if [[ -L package/feeds/packages/gst1-plugins-base ]]; then
    [[ "$(readlink -f package/feeds/packages/gst1-plugins-base)" == "$(readlink -f feeds/packages/multimedia/gst1-plugins-base)" ]] || {
        echo "::error::GStreamer base package link points to an unexpected source" >&2
        exit 1
    }
    ACTIVE_MAKEFILES+=("$GST_MAKEFILE")
    OVERLAY_ARGS+=(gstreamer "$GST_MAKEFILE")
elif [[ -e package/feeds/packages/gst1-plugins-base ]]; then
    echo "::error::GStreamer base package path exists but is not the expected feed symlink" >&2
    exit 1
fi

restore_makefiles() {
    local restore_status=0
    local i
    for i in "\${!ACTIVE_MAKEFILES[@]}"; do
        cp -p "\${BACKUP_FILES[$i]}" "\${ACTIVE_MAKEFILES[$i]}" || restore_status=1
    done
    if [[ -n "$BACKUP_DIR" && -d "$BACKUP_DIR" ]]; then
        rm -rf "$BACKUP_DIR" || restore_status=1
    fi
    return "$restore_status"
}

if (( \${#ACTIVE_MAKEFILES[@]} > 0 )); then
    BACKUP_DIR="$(mktemp -d "\${RUNNER_TEMP:-\${TMPDIR:-/tmp}}/ponwrt-package-scan.XXXXXX")"
    for i in "\${!ACTIVE_MAKEFILES[@]}"; do
        BACKUP_FILES[$i]="$BACKUP_DIR/\${i}.Makefile"
        cp -p "\${ACTIVE_MAKEFILES[$i]}" "\${BACKUP_FILES[$i]}"
    done
    trap restore_makefiles EXIT

    python3 - "\${OVERLAY_ARGS[@]}" <<'PY'
from pathlib import Path
import sys

args = sys.argv[1:]
if len(args) % 2:
    raise SystemExit("::error::Invalid multimedia scan overlay arguments")

for kind, raw_path in zip(args[0::2], args[1::2]):
    path = Path(raw_path)
    source = path.read_text(encoding="utf-8")

    if kind == "ffmpeg":
        anchor = "\t+FFMPEG_VAAPI:libva \\\n"
        if source.count(anchor) != 1:
            raise SystemExit(
                "::error::FFmpeg VAAPI dependency anchor changed; refusing an unsafe scan overlay"
            )
        source = source.replace(anchor, "", 1)
    elif kind == "gstreamer":
        replacements = (
            ("+libmesa +libwayland +libgudev", "+libgudev"),
            ("+libgraphene +libjpeg +libpng", "+libjpeg +libpng"),
        )
        for old, new in replacements:
            if source.count(old) != 1:
                raise SystemExit(
                    f"::error::GStreamer dependency anchor changed or duplicated: {old!r}"
                )
            source = source.replace(old, new, 1)
    else:
        raise SystemExit(f"::error::Unknown multimedia scan overlay: {kind}")

    path.write_text(source, encoding="utf-8")
    print(f"[OK] Applied temporary {kind} optional-dependency scan overlay")
PY
else
    echo "[INFO] No FFmpeg/GStreamer feed links are installed yet; running the initial package scan without media overlays."
fi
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
