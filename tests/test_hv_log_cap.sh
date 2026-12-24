#!/usr/bin/env bash
# hv's hv_guard ends a job whose output passes HV_LOG_MAX_MB (2026-12-24: a script error in a loop left a 38.7 GB file).
# hv lives in nightly-env (installed as /home/gamedev/bin/hv); until it has the change, tools/patches/hv-log-cap.patch is
# applied to a copy of the installed one, which also proves that the patch still fits.
set -u
here=$(cd "$(dirname "$0")/.." && pwd); hv=${HV_BIN:-/home/gamedev/bin/hv}
[ -r "$hv" ] || { echo "skip: no $hv"; exit 0; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
expect() { if [[ $3 == *"$2"* ]]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [${3:0:400}]"; fail=$((fail + 1)); fi; }
cp "$hv" "$t/hv"
if grep -q HV_LOG_MAX_MB "$t/hv"; then echo "ok   the installed hv has the cap"
elif patch -s "$t/hv" "$here/tools/patches/hv-log-cap.patch"; then echo "ok   the patch fits the installed hv"
else echo "FAIL the patch does not fit $hv"; exit 1; fi
bash -n "$t/hv" || fail=$((fail + 1))
grep '^hv_desc() ' "$t/hv" > "$t/fn"; sed -n '/^hv_guard() {/,/^}/p' "$t/hv" >> "$t/fn"
export HV_TMPDIR=$t/logs
guard() { timeout 60 bash -c '. "$1"; shift; hv_guard "$@"' _ "$t/fn" "$@" 2>&1; }
# 8 MB, then it stays alive: an endless `yes` writes many GB to /tmp (RAM) between two 5 s looks.
HV_LOG_MAX_MB=2 guard bash -c 'echo $$ > "$0"; yes "SCRIPT ERROR: Nonexistent function skeleton in base Nil" | head -c 8000000; exec tail -f /dev/null' "$t/pid" > "$t/out"; rc=$?
expect "a flood ends with 67" 67 "$rc"
msg=$(tail -n 4 "$t/out" | cut -c1-300)
expect "it says which setting" "HV_LOG_MAX_MB=2, 0 = no limit" "$msg"
expect "and which line repeats" "SCRIPT ERROR: Nonexistent function skeleton in base Nil (" "$msg"
expect "no guard file is left" "0 left" "$(ls "$t/logs" | wc -l) left"
kill -0 "$(cat "$t/pid")" 2>/dev/null; expect "the job is gone" 1 "$?"
out=$(HV_LOG_MAX_MB=2 guard bash -c 'echo fine; exit 3'); rc=$?; expect "a normal job keeps its exit code and output" "3 fine" "$rc $out"
# It has to live past one 5 s look of the guard.
HV_LOG_MAX_MB=0 guard bash -c 'head -c 4000000 /dev/zero | tr "\0" "x"; sleep 7' > "$t/out"; rc=$?
expect "0 = no limit" "0 4000000" "$rc $(tr -dc x < "$t/out" | wc -c)"
[ "$fail" = 0 ] && echo "all passed" || echo "$fail failed"
exit "$fail"
