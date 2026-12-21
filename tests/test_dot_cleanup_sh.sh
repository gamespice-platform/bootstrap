#!/usr/bin/env bash
# The dot-* -> gs-* rename left addons/dot_* beside addons/gs_* in existing checkouts. A link
# pass removes one the game no longer asks for, keeps what it asks for, tracks or has
# uncommitted, never follows a link, and forgets it in .godot. Runs bootstrap.sh, and
# bootstrap.ps1 where pwsh exists, against local bare remotes; nothing leaves $T.
set -u
H="$(cd "$(dirname "$0")/.." && pwd)"
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $sh: $1"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bs/tools" "$T/remote" "$T/gs-cloud/tools"
cp "$H/bootstrap.sh" "$H/bootstrap.ps1" "$T/bs/"
cp "$H"/tools/*.ps1 "$H/tools/install-valve-hooks.sh" "$T/bs/tools/"
printf 'import sys\nsys.exit(0)\n' > "$T/gs-cloud/tools/check_valve_files.py"
g() { git -c user.email=t@t -c user.name=t -c init.defaultBranch=main "$@"; }

mk() { # <repo> <setup in the seed>
    g init -q --bare "$T/remote/$1.git"
    g clone -q "$T/remote/$1.git" "$T/seed-$1" 2>/dev/null
    (cd "$T/seed-$1" && eval "$2")
    g -C "$T/seed-$1" add -A -f && g -C "$T/seed-$1" commit -q -m one && g -C "$T/seed-$1" push -q origin HEAD:main 2>/dev/null
    git -C "$T/remote/$1.git" symbolic-ref HEAD refs/heads/main
}
mk gs-lib "for a in link copy asked tracked dirty clean; do mkdir -p addons/gs_\$a && echo 'extends Node' > addons/gs_\$a/a.gd; done"
# dot_tracked is committed by the game; dot_asked is still on its list.
mk game-x "printf '/addons/gs_link\n/addons/gs_copy\n/addons/gs_asked\n/addons/dot_asked\n/addons/gs_tracked\n/addons/gs_dirty\n/addons/gs_clean\n' > .gitignore
    mkdir -p addons/dot_tracked && echo t > addons/dot_tracked/t.gd && echo '[app]' > project.godot"
printf 'game-x\t%s\ngs-lib\t%s\n' "$T/remote/game-x.git" "$T/remote/gs-lib.git" > "$T/bs/projects.tsv"

run() { # <projects dir>; $sh picks the script
    local cmd=(./bs/bootstrap.sh)
    [ "$sh" = sh ] || cmd=(pwsh -NoProfile -NonInteractive -File ./bs/bootstrap.ps1)
    (cd "$T" && env GS_PROJECTS="$1" GS_CLOUD="$T/gs-cloud" GS_NATIVES=none GS_STORES_FROM=none NO_COLOR=1 GS_JOBS=1 timeout 300 "${cmd[@]}" 2>&1)
}

shells=sh
if command -v pwsh >/dev/null 2>&1; then shells='sh ps1'; else echo 'test_dot_cleanup (ps1): skipped (no pwsh)'; fi
# dot_asked is on the list and has no source, so every link pass reports it and exits non-zero.
for sh in $shells; do
    P="$T/$sh"; run "$P" >/dev/null
    a="$P/game-x/addons"; check 'first sync links' '[ -f "$a/gs_copy/a.gd" ]'
    # What earlier runs left behind.
    for n in copy asked dirty clean other; do mkdir -p "$a/dot_$n"; echo old > "$a/dot_$n/a.gd"; done
    mkdir -p "$T/outside-$sh"; echo keep > "$T/outside-$sh/k"; ln -s "$T/outside-$sh" "$a/dot_link"
    g -C "$a/dot_dirty" init -q
    g -C "$a/dot_clean" init -q; g -C "$a/dot_clean" add -A; g -C "$a/dot_clean" commit -q -m c
    c="$P/game-x/.godot"; mkdir -p "$c"; echo x > "$c/uid_cache.bin"
    printf 'res://addons/dot_copy/a.gdextension\nres://addons/gs_copy/a.gdextension\n' > "$c/extension_list.cfg"
    echo '"path": "res://addons/dot_copy/a.gd"' > "$c/global_script_class_cache.cfg"
    out="$(run "$P")"

    check 'copy removed'                 '[ ! -e "$a/dot_copy" ]'
    check 'link removed'                 '[ ! -e "$a/dot_link" ] && [ ! -L "$a/dot_link" ]'
    check 'link not followed'            '[ -f "$T/outside-$sh/k" ]'
    check 'clean repo removed'           '[ ! -e "$a/dot_clean" ]'
    check 'one line per removal'         '[ "$(printf "%s\n" "$out" | grep -c "removed stale addons/dot_")" -eq 3 ]'
    check 'asked-for dot_ kept'          '[ -f "$a/dot_asked/a.gd" ]'
    check 'tracked dot_ kept'            '[ -f "$a/dot_tracked/t.gd" ]'
    check 'uncommitted work kept'        '[ -f "$a/dot_dirty/a.gd" ]'
    check 'no gs_ twin asked: kept'      '[ -f "$a/dot_other/a.gd" ]'
    check 'gs_ still linked'             '[ -f "$a/gs_copy/a.gd" ] && [ -f "$a/gs_link/a.gd" ]'
    check 'uid cache dropped'            '[ ! -e "$c/uid_cache.bin" ]'
    check 'class cache dropped'          '[ ! -e "$c/global_script_class_cache.cfg" ]'
    check 'dead library unlisted'        '! grep -q dot_copy "$c/extension_list.cfg" && grep -q "res://addons/gs_copy/" "$c/extension_list.cfg"'
done

# -Export: stale dot_* libraries and folders leave the build output, nothing else does.
for sh in $shells; do
    o="$T/build-$sh"; mkdir -p "$o/dot_net_native" "$o/gs_net_native"; touch "$o/dot_sim.dll" "$o/gs_sim.dll" "$o/dot_net_native/n.dll"
    if [ "$sh" = sh ]; then
        out="$(say() { echo "$1 $2"; }; eval "$(sed -n '/^drop_stale_build_files()/,/^}/p' "$H/bootstrap.sh")"; drop_stale_build_files game-x "$o")"
    else
        out="$(F="$H/bootstrap.ps1" O="$o" pwsh -NoProfile -NonInteractive -Command '
            $ast = [Management.Automation.Language.Parser]::ParseFile($env:F, [ref]$null, [ref]$null)
            foreach ($f in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
                if ($f.Name -in "Remove-Tree", "Remove-StaleBuildFiles") { Invoke-Expression $f.Extent.Text } }
            function Say ($n, $m, $c) { "$n $m" }
            Remove-StaleBuildFiles game-x $env:O' 2>&1)"
    fi
    check 'stale build files removed'  '[ ! -e "$o/dot_sim.dll" ] && [ ! -e "$o/dot_net_native" ]'
    check 'gs_ build files kept'       '[ -f "$o/gs_sim.dll" ] && [ -d "$o/gs_net_native" ]'
    check 'one line per build removal' '[ "$(printf "%s\n" "$out" | grep -c "removed stale build file dot_")" -eq 2 ]'
done

echo "test_dot_cleanup_sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
