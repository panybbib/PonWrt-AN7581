#!/usr/bin/env bash
set -euo pipefail

WRAPPER="$(cd "$(dirname "$0")" && pwd)/zero-fuzz-patch-wrapper.sh"
ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/src"

# OpenWrt's prerequisite probe must be able to query the wrapped patch version.
ZERO_FUZZ_AUDIT_DIR="$ROOT/audit-version" \
ZERO_FUZZ_REAL_PATCH=/usr/bin/patch "$WRAPPER" --version > /dev/null

# An exact-context patch must apply without creating an audit miss.
printf 'keep\nold\n' > "$ROOT/src/exact.c"
cat > "$ROOT/exact.patch" <<'PATCH'
--- a/exact.c
+++ b/exact.c
@@ -1,2 +1,2 @@
 keep
-old
+new
PATCH
ZERO_FUZZ_AUDIT_DIR="$ROOT/audit-exact" \
ZERO_FUZZ_REAL_PATCH=/usr/bin/patch \
PATCH_SOURCE=exact-test.patch \
  "$WRAPPER" -f -p1 -d "$ROOT/src" < "$ROOT/exact.patch" > "$ROOT/exact.log" 2>&1
grep -qx 'new' <(tail -n 1 "$ROOT/src/exact.c")
if find "$ROOT/audit-exact" -mindepth 1 -maxdepth 1 -type d -name "[0-9]*" -print -quit | grep -q .; then
  echo "strictly applicable patch unexpectedly produced an audit record" >&2
  exit 1
fi

# The first file applies strictly, while the second needs fuzz=1. The wrapper
# must roll back the partial strict application, replay both files, and save
# before/after sources plus the reject hunk for a reproducible patch rewrite.
cat > "$ROOT/src/a.c" <<'SOURCE'
head
one
middle
old
end
SOURCE
cat > "$ROOT/src/b.c" <<'SOURCE'
prefix
function
old value
last
suffix
SOURCE
cat > "$ROOT/fuzzy.patch" <<'PATCH'
--- a/a.c
+++ b/a.c
@@ -1,4 +1,4 @@
 head
-one
+ONE
 middle
 old
 end
--- a/b.c
+++ b/b.c
@@ -1,4 +1,4 @@
 oldprev
 function
-old value
+new value
 last
PATCH
ZERO_FUZZ_AUDIT_DIR="$ROOT/audit-fuzzy" \
ZERO_FUZZ_REAL_PATCH=/usr/bin/patch \
PATCH_SOURCE=fuzzy-test.patch \
  "$WRAPPER" -f -p1 -d "$ROOT/src" < "$ROOT/fuzzy.patch" > "$ROOT/fuzzy.log" 2>&1
grep -q '^ZERO_FUZZ_AUDIT_MISS patch=fuzzy-test.patch fallback_status=0$' "$ROOT/fuzzy.log"
printf 'head\nONE\nmiddle\nold\nend\n' | cmp - "$ROOT/src/a.c"
printf 'prefix\nfunction\nnew value\nlast\nsuffix\n' | cmp - "$ROOT/src/b.c"
test -s "$ROOT/audit-fuzzy/00001/before/a.c"
test -s "$ROOT/audit-fuzzy/00001/before/b.c"
test -s "$ROOT/audit-fuzzy/00001/after/a.c"
test -s "$ROOT/audit-fuzzy/00001/after/b.c"
test -s "$ROOT/audit-fuzzy/00001/rejects/b.c.rej"
grep -qx 'strict=fail' "$ROOT/audit-fuzzy/00001/result.txt"
grep -qx 'fallback_status=0' "$ROOT/audit-fuzzy/00001/result.txt"

# When quilt does not export the current patch name, resolve it from the live
# target/linux/prepare log line emitted immediately before patch is invoked.
printf 'Applying /repo/target/linux/airoha/patches-6.18/sample.patch using plaintext: \n' > "$ROOT/prepare.log"
printf 'keep\nold\n' > "$ROOT/src/from-log.c"
cat > "$ROOT/from-log.patch" <<'PATCH'
--- a/from-log.c
+++ b/from-log.c
@@ -1,2 +1,2 @@
 keep
-old
+new
PATCH
ZERO_FUZZ_AUDIT_DIR="$ROOT/audit-from-log" \\
ZERO_FUZZ_REAL_PATCH=/usr/bin/patch \\
ZERO_FUZZ_PREPARE_LOG="$ROOT/prepare.log" \\
  "$WRAPPER" -f -p1 -d "$ROOT/src" < "$ROOT/from-log.patch" > "$ROOT/from-log.log" 2>&1
grep -qx '/repo/target/linux/airoha/patches-6.18/sample.patch' "$ROOT/audit-from-log/invocations.log"

echo "[OK] zero-fuzz wrapper strict pass, source attribution and rollback/fallback tests passed"
