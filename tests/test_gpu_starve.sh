#!/usr/bin/env bash
# tools/gpu_starve.sh: flags from canned box answers (a stub ssh), two runs in a row, --show and --hours. No boxes needed.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail=0
has() { # <name> <pattern> <text>
	if grep -q -- "$2" <<< "$3"; then echo "ok   $1"; else echo "FAIL $1: no [$2] in: $3"; fail=$((fail + 1)); fi; }
hasnt() { if grep -q -- "$2" <<< "$3"; then echo "FAIL $1: [$2] in: $3"; fail=$((fail + 1)); else echo "ok   $1"; fi; }
mkdir -p "$t/bin" "$t/box"
cat > "$t/bin/ssh" <<STUB
#!/bin/bash
for a in "\$@"; do case \$a in gamedev@*) h=\${a#*@}; h=\${h%%.*} ;; esac; done
[ -e "$t/box/\$h" ] || exit 255
cat "$t/box/\$h"
STUB
chmod +x "$t/bin/ssh"
export PATH=$t/bin:$PATH STARVE_DIR=$t/state GPU_SUITE_BOXES="ph staging"
run() { "$here/tools/gpu_starve.sh" "$@" 2>&1; }
twice() { rm -f "$t/state/starve.pending"; run >/dev/null; run; }
box() { printf '%s\n' "${@:2}" > "$t/box/$1"; }
three="wait suite.a
wait suite.b
wait suite.c"
busy="util 30 80 50 - - 40 0"
calm="util 30 40 40 5 2 1 0"

out=$(run --show); has "no state yet is a FLAG" '^FLAG detector' "$out"
box ph-tmc-dev "util 30 45 40 - - 12 0" "excl 0 0" "want 0" "$three"; box staging "$busy" "excl 0 0" "want 0" "$three"
out=$(run); rc=$?
has "first sight is only a watch" '^watch ph idle-capacity' "$out"; has "a watch exits 0" 0 "$rc"
has "a suite waiting on two boxes counts once" ' 3 suites waiting' "$out"
has "percentages per box" 'box ph: cpu 45% ram 40% gpu - vram -' "$out"
out=$(run); rc=$?
has "second run flags" '^FLAG ph idle-capacity' "$out"; has "a FLAG exits 1" 1 "$rc"; hasnt "a full box is not idle" 'staging idle' "$out"
out=$(run --show); has "--show exits 1 on a FLAG" 1 "$?"; has "--show prints it" '^FLAG ph' "$out"
box ph-tmc-dev "util 30 45 40 - - 12 0" "excl 0 0" "want 0" "$three" "psi /proc/pressure/io 55.0"
hasnt "pressure explains it" idle-capacity "$(twice)"
box ph-tmc-dev "util 30 45 40 - - 12 0" "excl 0 0" "want 0" "wait suite.a copies" "wait suite.b copies" "wait suite.c"
out=$(twice); hasnt "the copy cap explains it" 'ph idle-capacity' "$out"; has "and is named" 'refused by rule: 2 copies' "$out"
box ph-tmc-dev "$busy" "excl 0 0" "want 0"
for why in "closed gate" "closed exclusive" person; do
	box staging "$calm" "excl 0 0" "want 0" "$three" "$why"; hasnt "$why explains it" idle-capacity "$(twice)"
done
box staging "$calm" "excl 1 100" "want 1" "$three" "plan 400"
hasnt "a box with a start planned soon is not idle" FLAG "$(twice)"
box staging "$calm" "excl 1 100" "want 1" "$three" "plan 900"
has "one planned far off leaves room for suites" 'FLAG staging idle-capacity' "$(twice)"
box staging "$calm" "excl 1 100" "want 1" "$three" "plan 120"
has "GPU idle, GPU job waiting, suites refused (plan)" 'FLAG staging gpu-blocked.*planned in 120' "$(twice)"
box staging "$calm" "excl 1 100" "want 1" "$three" "closed gate"
has "GPU idle, GPU job waiting, suites refused (gate)" 'FLAG staging gpu-blocked.*gate is closed' "$(twice)"
box staging "util 30 40 40 60 50 1 0" "excl 1 100" "want 1" "$three" "closed gate"
hasnt "a busy GPU is not blocked" gpu-blocked "$(twice)"
box staging "util 30 12 40 0 2 0 1" "excl 0 0" "want 0" "closed exclusive" "closed gate"
has "an exclusive job that uses nothing" 'FLAG staging excl-idle' "$(twice)"
box staging "util 30 80 40 0 2 9 0" "excl 1 700" "want 1"
hasnt "a full CPU explains an idle GPU" gpu-idle "$(twice)"
box staging "util 30 92 40 50 2 9 0" "excl 0 0" "want 0"
has "overload by CPU" 'FLAG staging overload' "$(twice)"
box staging "util 30 80 40 50 2 9 0" "excl 0 0" "want 0" "psi /proc/pressure/cpu 28.1" "oom 2 zz (peak_mb=6144 oom_kill=1) ./game.sh"
out=$(twice); has "overload by stalls" 'FLAG staging overload.*28% of the time' "$out"; has "a suite killed at its cap" 'FLAG staging oom.* 2 zz' "$out"
box staging "$calm" "excl 1 700" "want 1"
out=$(twice); has "idle GPU with a waiting job" '^FLAG staging gpu-idle' "$out"; hasnt "700 s is not yet excl-wait" excl-wait "$out"
box staging "util 30 40 40 80 50 1 0" "excl 1 1300" "want 1"
out=$(twice); has "a long exclusive wait" '^FLAG staging excl-wait' "$out"; hasnt "a busy GPU is not idle" gpu-idle "$out"
box staging "$calm" "excl 0 0" "want 0" "slot suite.1 dead" "slot suite.2 12000 someone" "slot suite.3 60 someone"
out=$(twice); has "lock of an ended job" 'FLAG staging stale-lock: suite.1' "$out"; has "lock held too long" 'stale-lock: suite.2 held for 200' "$out"; hasnt "a young lock" 'suite.3' "$out"
box staging "util 900 - 0 - - 0 0" "excl 0 0" "want 0"
has "the sampler stopped" 'FLAG staging no-samples' "$(twice)"
box staging io; has "disk error" 'FLAG staging io' "$(twice)"
rm "$t/box/staging"; has "no ssh" 'FLAG staging down' "$(twice)"
box staging "$calm" "excl 0 0" "want 0"
out=$(run); rc=$?; hasnt "a healthy run clears the flags" FLAG "$out"; has "and exits 0" 0 "$rc"
run --show >/dev/null; has "--show exits 0 when healthy" 0 "$?"
touch -d '30 minutes ago' "$t/state/starve.state"; has "a stale state is a FLAG" 'FLAG detector: the state is 30' "$(run --show)"
has "--hours averages per box" '^ph .*cpu [0-9]*% ram' "$(run --hours 1)"
has "the desktop rule is still in gpu.sh" 'person_here() {' "$(sed -n '/^person_here() {/,/^}/p' "$here/tools/gpu.sh")"
[[ $fail == 0 ]] && echo "all passed" || { echo "$fail failed"; exit 1; }
