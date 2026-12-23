#!/usr/bin/env bash
# A capture's import holds a place in its own lane, never a render slot (2026-12-23: two imports left the GPU idle with
# renders queued), and the lane is bounded by a cap, disk, RAM and CPU headroom. A fake home, no box, no ssh.
set -u
root=$(cd "$(dirname "$0")/.." && pwd); src=$root/tools/gpu.sh
fail=0
ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail+1)); fi; }
tmp=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$tmp"' EXIT
body() { sed -n "/^read -r -d '' $1 <<'EOF'/,/^EOF\$/p" "$src" | sed '1d;$d'; }
export HOME=$tmp/home; g=$HOME/gpu; mkdir -p "$g/bin" "$tmp/bin"; : >"$g/.gate"
{ body GUARD_FN; echo 'person_here() { return 1; }'; body REMOTE_SHOT; } >"$tmp/shot.sh"
for t in xvfb-run Xvfb ffmpeg vulkaninfo; do printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/$t"; done
# The engine: an import lasts until $HOME/go.<project> exists; anything else is a render until $HOME/end.<project>.
cat >"$g/bin/godot" <<'SH'
#!/bin/sh
p=$(basename "$PWD"); k=go; case " $* " in *" --import "*) echo i >>"$HOME/log.$p" ;; *) echo r >>"$HOME/log.$p"; k=end ;; esac
n=0; while [ ! -e "$HOME/$k.$p" ] && [ $n -lt 300 ]; do sleep 0.1; n=$((n+1)); done
SH
chmod +x "$tmp/bin"/* "$g/bin/godot"; export PATH=$tmp/bin:$PATH
export GPU_MIN_DISK_GB=0 GPU_FAKE_AVAIL_GB=64 GPU_SHOT_RESERVE_GB=4 GPU_ADAPT_MODE=1 GPU_PLAN=1 GPU_FAIR_POLL_S=1
export GPU_FAKE_THREADS=16 GPU_FAKE_LOAD=1 GPU_FAKE_CPU=5 GPU_FAKE_GPU=99 GPU_FAKE_VRAM=99
proj() { mkdir -p "$g/shot/$1"; [ "${2:-}" != warm ] || { mkdir -p "$g/shot/$1/.godot/imported"; echo data >"$g/shot/$1/.godot/imported/a.ctex"; }; }
start() { ( exec bash "$tmp/shot.sh" run "$1" 0 5 60 godot x ) >"$tmp/out.$1" 2>&1 & }
probe() { bash "$tmp/shot.sh" probe "$1" 0 1 60 godot 2>&1 | tail -1; }
until_() { local n=0; until eval "$1"; do sleep 0.1; n=$((n+1)); [ $n -lt 150 ] || return 1; done; }
busy() { ! flock -n "$1" true; }
in_() { grep -q "$2" "$HOME/log.$1" 2>/dev/null; }

for p in a b c d; do proj $p; done; proj w warm
start a; until_ 'in_ a i'; start b; until_ 'in_ b i'
ck "two first imports hold two lane places" 'busy $g/shotimport.1.lock && busy $g/shotimport.2.lock'
ck "and no render slot" '! busy $g/shot.1.lock && ! busy $g/shot.2.lock'
r=$(probe c); ck "a third first import is kept out, with who holds the lane ($r)" '[[ $r == "BUSY import lane: 2 of 3 taken: a (import, "*b\ \(import* ]]'
start w; until_ 'in_ w i'; touch "$HOME/go.w"
ck "a short import still gets the last place, and renders while the two import" 'until_ "in_ w r" && busy $g/shot.1.lock && busy $g/shotimport.1.lock && busy $g/shotimport.2.lock'
touch "$HOME/go.a"; until_ 'in_ a r'
ck "both render slots are taken by renders" 'busy $g/shot.1.lock && busy $g/shot.2.lock'
touch "$HOME/go.b"; until_ '! busy $g/shotimport.2.lock'; sleep 0.5
ck "a third render waits: two slots, as before" '! in_ b r && ! busy $g/shotimport.1.lock'
r=$(probe c); ck "with both slots taken one more capture may import ahead ($r)" '[ "$r" = OK ]'
start c; until_ 'in_ c i'
r=$(probe d); ck "but not without limit ($r)" '[[ $r == "BUSY both shot slots: "*"(render, "* ]]'
touch "$HOME/end.w"
ck "a freed slot goes to the waiting render" 'until_ "in_ b r"'
touch "$HOME"/{go.c,end.a,end.b,end.c}; wait
ck "every capture ends with its tool's exit code" '[ "$(grep -l "__GPU_SHOT_RC=0" "$tmp"/out.[abcw] | wc -l)" = 4 ]'
ck "nothing is left held" '[ -z "$(ls "$g/shot.ahead")" ] && ! busy $g/shotimport.1.lock && ! busy $g/shot.1.lock'

export GPU_ADAPT_RAMP_S=0
r=$(GPU_FAKE_AVAIL_GB=6 probe c); ck "too little RAM above the reserve refuses ($r)" '[[ $r == "BUSY import lane: 6G RAM free, needs 7G" ]]'
r=$(GPU_MIN_DISK_GB=99999999 probe c); ck "so does a full disk ($r)" '[[ $r == "BUSY only "*"disk free"* ]]'
r=$(GPU_FAKE_CPU=99 probe c); ck "the only import needs no CPU headroom ($r)" '[ "$r" = OK ]'
( exec flock "$g/shotimport.1.lock" sleep 60 ) & until_ 'busy $g/shotimport.1.lock'
r=$(GPU_FAKE_CPU=99 probe c); ck "a second one does ($r)" '[[ $r == "BUSY import lane: no CPU headroom"* ]]'
r=$(probe c); ck "a busy GPU does not refuse an import ($r)" '[ "$r" = OK ]'
r=$(GPU_FAKE_CPU=99 GPU_ADAPT_MODE=0 probe c); ck "without adaptive admission the cap, disk and RAM remain ($r)" '[ "$r" = OK ]'
r=$(GPU_SHOT_IMPORT_SLOTS=1 probe w); ck "GPU_SHOT_IMPORT_SLOTS caps the lane ($r)" '[[ $r == "BUSY import lane: 1 of 1 taken"* ]]'
r=$(GPU_SHOT_IMPORT_SLOTS=1 GPU_PLAN=0 bash "$tmp/shot.sh" run w 0 1 60 godot x 2>&1 | tail -1); ck "a run that cannot get a place goes back to the queue ($r)" '[[ $r == "BUSY import lane: "* ]]'
exit $((fail>0))
