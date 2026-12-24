#!/usr/bin/env bash
# --start-menu <game> runs the start scene inside the game's own checkout (so untagged game work shows) with no user
# argument (gs_native_start.gd takes any as "skip the menu"); a game without the scene or start.json is refused.
set -u
H="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $1"; fi; }
RED=''; YLW=''; CYN=''; DIM=''; GRN=''; OFF=''
PROJECTS_DIR="$T/proj"; g="$PROJECTS_DIR/game-menu"
mkdir -p "$g/addons/gs_menu/launch" "$g/game" "$PROJECTS_DIR/mg-plain"
touch "$g/addons/gs_menu/launch/gs_native_start.tscn"; echo '{}' > "$g/game/start.json"
printf '#!/bin/sh\necho "$*" >> "%s/calls"\n' "$T" > "$T/godot"; chmod +x "$T/godot"
games() { printf '%s\n' game-menu mg-plain; }
alias_target() { [ "$1" = short ] && echo game-menu; }
find_godot() { echo "$T/godot"; }
hide_map_folders() { echo hide >> "$T/calls"; }
restore_map_folders() { echo restore >> "$T/calls"; }
maps_fetched_at_runtime() { return 0; }
list_games() { :; }
eval "$(sed -n '/^play_game() {/,/^# --- The web client/p' "$H/bootstrap.sh")"

for name in game-menu menu short; do
    : > "$T/calls"; ( game_start_menu "$name" ) >/dev/null 2>&1
    check "$name: starts" "[ $? = 0 ]"
    check "$name: imports, then the scene in the game's project, no user argument" \
        '[ "$(sed -n 2,3p "$T/calls")" = "--headless --path $g --import
--path $g res://addons/gs_menu/launch/gs_native_start.tscn" ]'
    check "$name: map folders hidden first, restored last" '[ "$(sed -n 1p "$T/calls") $(tail -1 "$T/calls")" = "hide restore" ]'
done
: > "$T/calls"; ( play_game game-menu ) >/dev/null 2>&1
check '--play is unchanged' 'grep -qx -- "--path $g -- --offline" "$T/calls"'
: > "$T/calls"; ( game_start_menu plain ) >/dev/null 2>&1
check 'a game without a start menu is refused' "[ $? = 2 ] && [ ! -s '$T/calls' ]"
( game_start_menu ) >/dev/null 2>&1
check 'no game is refused' "[ $? = 2 ]"
check 'the PowerShell script starts the same scene' 'grep -q "startScene = .res://addons/gs_menu/launch/gs_native_start.tscn" "$H/bootstrap.ps1" && grep -q "Play-Game \$StartMenu \$script:startScene" "$H/bootstrap.ps1"'
echo "start menu: $pass passed, $fail failed"
[ "$fail" = 0 ]
