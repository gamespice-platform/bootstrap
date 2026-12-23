#!/usr/bin/env bash
# A capture never renders on an incomplete import (2026-12-23: one 900 s try with nothing checked cut cold Fatal Contact
# copies off): it is seeded from other copies of the game, resumed, and fails loudly. A fake home and engine, no box.
set -u
root=$(cd "$(dirname "$0")/.." && pwd); src=$root/tools/gpu.sh
fail=0
ck() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail+1)); fi; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
body() { sed -n "/^read -r -d '' $1 <<'EOF'/,/^EOF\$/p" "$src" | sed '1d;$d'; }
export HOME=$tmp/home; g=$HOME/gpu; mkdir -p "$g/bin" "$tmp/bin"; : >"$g/.gate"
{ body GUARD_FN; echo 'person_here() { return 1; }'; body REMOTE_SHOT; } >"$tmp/shot.sh"
for t in xvfb-run Xvfb ffmpeg vulkaninfo; do printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/$t"; done
# The engine: an import writes up to $PER missing outputs ($BAD never) and exits $IRC, or 124 while some are left.
cat >"$g/bin/godot" <<'SH'
#!/bin/bash
case " $* " in *" --import "*) ;; *) echo render >>"$HOME/log"; exit 0 ;; esac
n=0 left=0
for i in *.png.import; do
	o=$(sed -n 's/^dest_files=\["res:\/\/\(.*\)"\]/\1/p' "$i"); [ -e "$o" ] && continue
	[ "$i" != "${BAD:-}.import" ] || continue
	[ $n -lt "${PER:-99}" ] || { left=1; continue; }
	mkdir -p .godot/imported; echo mine >"$o"; echo mine >"${o%.ctex}.md5"; n=$((n+1))
done
echo "import $n" >>"$HOME/log"; [ $left = 0 ] || exit 124; exit "${IRC:-0}"
SH
chmod +x "$tmp/bin"/* "$g/bin/godot"; export PATH=$tmp/bin:$PATH
export GPU_MIN_DISK_GB=0 GPU_FAKE_AVAIL_GB=64 GPU_ADAPT_MODE=0 GPU_PLAN=0
h() { printf '%s' "$1" | md5sum | cut -c1-32; }
# proj <dir under ~/gpu> <config/name> [params]: a project with three textures, none imported.
proj() {
	local d=$g/$1 a; mkdir -p "$d"; printf 'config/name="%s"\n' "$2" >"$d/project.godot"
	for a in a b c; do
		echo "$a" >"$d/$a.png"
		printf '[remap]\nimporter="texture"\nuid="uid://%s"\n[deps]\ndest_files=["res://.godot/imported/%s.png-%s.ctex"]\n[params]\n%s\n' "$a" "$a" "$(h "$a")" "${3:-mode=0}" >"$d/$a.png.import"
	done
}
# full <dir> [assets]: those outputs exist there, with the text "donor".
full() { local a; mkdir -p "$g/$1/.godot/imported"; for a in ${2:-a b c}; do echo donor >"$g/$1/.godot/imported/$a.png-$(h $a).ctex"; echo donor >"$g/$1/.godot/imported/$a.png-$(h $a).md5"; done; }
run() { : >"$HOME/log"; out=$(bash "$tmp/shot.sh" run "$1" 0 5 60 godot x 2>&1); log=$(tr '\n' ' ' <"$HOME/log"); }
out_of() { cat "$g/shot/$1/.godot/imported/$2.png-$(h "$2").ctex" 2>/dev/null; }

proj shot/cold Cold; run cold
ck "a cold copy imports, then renders ($log)" '[ "$log" = "import 3 render " ] && [[ $out == *__GPU_SHOT_RC=0* ]] && [ -e "$g/shot/cold/.godot/.gpu-shot-imported" ]'
proj shot/slow Slow; PER=1 run slow
ck "an import that is cut off resumes until it is complete ($log)" '[ "$log" = "import 1 import 1 import 1 render " ]'
proj shot/cut Cut; PER=1 GPU_SHOT_IMPORT_TRIES=2 run cut
ck "one still cut off after its tries renders nothing ($log)" '[ "$log" = "import 1 import 1 " ] && [[ $out != *__GPU_SHOT_RC=* && $out == *__GPU_SHOT_NO_IMPORT ]] && [ ! -e "$g/shot/cut/.godot/.gpu-shot-imported" ]'
ck "and says so, with the asset" '[[ $out == *"ERROR the import of cut "* && $out == *"not imported: c.png"* ]]'
run cut; ck "the next capture resumes it ($log)" '[ "$log" = "import 1 render " ]'
proj shot/bad Bad; BAD=b.png run bad
ck "an asset that never imports stops after a second try ($log)" '[ "$log" = "import 2 import 0 " ] && [[ $out == *"not imported: b.png"* ]]'
proj shot/rc Rc; IRC=1 run rc
ck "an engine that fails with every output there does not render either ($log)" '[[ $log != *render* && $out == *"rc=1, 0 outputs missing"* ]]'
ck "no lane place or capture record is left" '[ -z "$(ls "$g/shot.ahead")" ] && flock -n "$g/shotimport.1.lock" true'

proj shot/part Game; full shot/part "a b"; proj ws/x/x Game; full ws/x/x; : >"$g/ws/x/x/.godot/global_script_class_cache.cfg"
touch -d '1 hour ago' "$g/ws/x/x/.godot/imported"
proj shot/new Game; run new
ck "a cold copy takes a complete copy's outputs first ($log)" '[ "$log" = "import 0 render " ] && [ "$(out_of new c)" = donor ] && [[ $out == *"seeded 3 of 3 missing imports from ws/x/x"* ]]'
ck "with their .md5, so Godot checks the source" '[ -e "$g/shot/new/.godot/imported/a.png-$(h a).md5" ]'
proj shot/other Game mode=1; run other
ck "other import settings are not taken ($log)" '[ "$log" = "import 3 render " ] && [ "$(out_of other a)" = mine ]'
proj shot/game2 Game2; run game2
ck "nor another game's outputs ($log)" '[ "$log" = "import 3 render " ]'
rm -rf "$g/shot"/{new,other}; : >"$g/ws/x/x/.godot/.gpu-import-incomplete"; proj shot/new Game; run new
ck "a copy that is importing gives nothing; an incomplete one gives what it has ($log)" '[ "$log" = "import 1 render " ] && [ "$(out_of new a)$(out_of new c)" = donormine ]'
rm -f "$g/ws/x/x/.godot/.gpu-import-incomplete"; rm -rf "$g/shot"/{new,part}; proj shot/new Game
for a in a b c; do sed -i "s/$(h $a)/$(h x$a)/" "$g/ws/x/x/$a.png.import"; for e in ctex md5; do mv "$g/ws/x/x/.godot/imported/$a.png-$(h $a).$e" "$g/ws/x/x/.godot/imported/$a.png-$(h x$a).$e"; done; done
run new; ck "outputs the donor's import named differently come with its .import ($log)" '[ "$log" = "import 0 render " ] && cmp -s "$g/shot/new/a.png.import" "$g/ws/x/x/a.png.import"'
ck "dev02 gives up on it at once, exit 70" 'grep -q "__GPU_SHOT_NO_IMPORT \]\]; then exit 70" "$src"'
exit $((fail>0))
