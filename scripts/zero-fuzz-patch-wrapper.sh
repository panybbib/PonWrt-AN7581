#!/usr/bin/env bash
set -u
AUDIT_ROOT="${ZERO_FUZZ_AUDIT_DIR:-}"
REAL_PATCH="${ZERO_FUZZ_REAL_PATCH:-/usr/bin/patch}"
if [[ -z "$AUDIT_ROOT" ]]; then
  exec "$REAL_PATCH" --fuzz=0 "$@"
fi
# Build-system prerequisite probes call patch --version/--help without patch input.
for arg in "$@"; do
  case "$arg" in
    --version|--help)
      exec "$REAL_PATCH" --fuzz=0 "$@"
      ;;
  esac
done
TARGET_DIR="."
args=("$@")
for ((i=0; i<${#args[@]}; i++)); do
  if [[ "${args[$i]}" == "-d" && $((i+1)) -lt ${#args[@]} ]]; then
    TARGET_DIR="${args[$((i+1))]}"
  fi
done
mkdir -p "$AUDIT_ROOT"
PATCH_SOURCE="${PATCH_SOURCE:-${QUILT_PATCH_FILE:-${QUILT_PATCH:-unknown}}}"
if [[ "$PATCH_SOURCE" == "unknown" && -n "${ZERO_FUZZ_PREPARE_LOG:-}" && -f "$ZERO_FUZZ_PREPARE_LOG" ]]; then
  PATCH_SOURCE="$(sed -n 's/^Applying \(.*\.patch\) using plaintext:.*$/\1/p' "$ZERO_FUZZ_PREPARE_LOG" | tail -n 1)"
  PATCH_SOURCE="${PATCH_SOURCE:-unknown}"
fi
printf '%s\n' "$PATCH_SOURCE" >> "$AUDIT_ROOT/invocations.log"
TMP_ENTRY="$(mktemp -d "${TMPDIR:-/tmp}/zero-fuzz-call.XXXXXX")"
PATCH_FILE="$TMP_ENTRY/input.patch"
STRICT_LOG="$TMP_ENTRY/strict.log"
FALLBACK_LOG="$TMP_ENTRY/fallback.log"
cat > "$PATCH_FILE"
mapfile -t REL_PATHS < <(awk '
  /^\+\+\+ / { p=$2; if (p != "/dev/null") { sub(/^[ab]\//,"",p); if (p !~ /^\// && p !~ /(^|\/)\.\.(\/|$)/) print p; } }
  /^--- / { p=$2; if (p != "/dev/null") { sub(/^[ab]\//,"",p); if (p !~ /^\// && p !~ /(^|\/)\.\.(\/|$)/) print p; } }
' "$PATCH_FILE" | awk '!seen[$0]++')
printf '%s\n' "$TARGET_DIR" > "$TMP_ENTRY/target-dir.txt"
printf '%s\n' "${REL_PATHS[@]}" > "$TMP_ENTRY/paths.txt"
printf '%s\n' "${PATCH_SOURCE:-unknown}" > "$TMP_ENTRY/patch-source.txt"
mkdir -p "$TMP_ENTRY/before" "$TMP_ENTRY/after" "$TMP_ENTRY/rejects"
for rel in "${REL_PATHS[@]}"; do
  src="$TARGET_DIR/$rel"
  if [[ -f "$src" ]]; then
    mkdir -p "$TMP_ENTRY/before/$(dirname "$rel")"
    cp -p "$src" "$TMP_ENTRY/before/$rel"
    : > "$TMP_ENTRY/before/$(dirname "$rel")/.$(basename "$rel").exists"
  else
    mkdir -p "$TMP_ENTRY/before/$(dirname "$rel")"
    : > "$TMP_ENTRY/before/$(dirname "$rel")/.$(basename "$rel").absent"
  fi
done
set +e
"$REAL_PATCH" --fuzz=0 "${args[@]}" < "$PATCH_FILE" > "$STRICT_LOG" 2>&1
strict_status=$?
set -e
if [[ $strict_status -eq 0 ]]; then
  cat "$STRICT_LOG"
  rm -rf "$TMP_ENTRY"
  exit 0
fi
for rel in "${REL_PATHS[@]}"; do
  rej="$TARGET_DIR/$rel.rej"
  if [[ -f "$rej" ]]; then
    mkdir -p "$TMP_ENTRY/rejects/$(dirname "$rel")"
    cp -p "$rej" "$TMP_ENTRY/rejects/$rel.rej"
  fi
done
for rel in "${REL_PATHS[@]}"; do
  src="$TARGET_DIR/$rel"
  exists_marker="$TMP_ENTRY/before/$(dirname "$rel")/.$(basename "$rel").exists"
  absent_marker="$TMP_ENTRY/before/$(dirname "$rel")/.$(basename "$rel").absent"
  rm -f "$src.rej"
  if [[ -f "$exists_marker" ]]; then
    mkdir -p "$(dirname "$src")"
    cp -p "$TMP_ENTRY/before/$rel" "$src"
  elif [[ -f "$absent_marker" ]]; then
    rm -f "$src"
  fi
done
set +e
"$REAL_PATCH" "${args[@]}" < "$PATCH_FILE" > "$FALLBACK_LOG" 2>&1
fallback_status=$?
set -e
seqno=1
while ! mkdir "$AUDIT_ROOT/$(printf '%05d' "$seqno")" 2>/dev/null; do
  seqno=$((seqno + 1))
done
ENTRY="$AUDIT_ROOT/$(printf '%05d' "$seqno")"
cp -a "$TMP_ENTRY"/. "$ENTRY"/
printf 'strict=fail\nstrict_status=%s\nfallback_status=%s\n' "$strict_status" "$fallback_status" > "$ENTRY/result.txt"
printf 'ZERO_FUZZ_AUDIT_MISS patch=%s fallback_status=%s\n' "${PATCH_SOURCE:-unknown}" "$fallback_status"
if [[ $fallback_status -ne 0 ]]; then
  cat "$STRICT_LOG" >&2
  cat "$FALLBACK_LOG" >&2
  rm -rf "$TMP_ENTRY"
  exit "$fallback_status"
fi
for rel in "${REL_PATHS[@]}"; do
  src="$TARGET_DIR/$rel"
  if [[ -f "$src" ]]; then
    mkdir -p "$ENTRY/after/$(dirname "$rel")"
    cp -p "$src" "$ENTRY/after/$rel"
  fi
done
cat "$STRICT_LOG" >&2
cat "$FALLBACK_LOG"
rm -rf "$TMP_ENTRY"
exit 0
