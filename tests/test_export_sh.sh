#!/usr/bin/env bash
# Driven by test_export.sh. Loads the export functions out of bootstrap.sh (the script
# itself cannot be sourced: it runs a sync) and checks them against a fake release.
# Run alone, it hands over to test_export.sh, which builds the fake release and calls
# back here with H, T, TAG and GS_GODOT_BASE set.
if [ -z "${H:-}" ] || [ -z "${TAG:-}" ] || [ -z "${T:-}" ]; then
    exec bash "$(cd "$(dirname "$0")" && pwd)/test_export.sh"
fi
set -u
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $1"; fi; }
bash -n "$H/bootstrap.sh"; check 'bootstrap.sh parses' "[ $? = 0 ]"
RED=''; YLW=''; CYN=''; DIM=''; GRN=''; OFF=''
SELF_DIR="$T/shboot"; PROJECTS_DIR="$T/proj"; mkdir -p "$SELF_DIR" "$PROJECTS_DIR"
games() { printf '%s\n' game-fatal-contact mg-pong game-fatal-contact-maps; }
ok() { :; }
alias_target() { case "$1" in fatal-contact|arena|game-fatal-contact) echo game-fatal-contact ;; esac; }
block="$(sed -n '/^# --- Release export /,/^# --- Modes /p' "$H/bootstrap.sh")"
check 'the export block is found' '[ -n "$block" ]'
eval "$block"
for f in resolve_game godot_tag get_export_templates set_export_preset export_natives export_runtime_natives bundle_runtime_natives export_game play_export; do
    check "function $f exists" "declare -F $f >/dev/null"
done
for flag in '--play-export) ARGS' '--list|--play|--start-menu|--start-menu-shell|--export|--play-export|' '    --export)' '    --play-export)'; do
    check "bootstrap.sh handles $flag" 'grep -qF -- "$flag" "$H/bootstrap.sh"'
done
check 'the help shows both modes' '[ "$(sed -n 3,48p "$H/bootstrap.sh" | grep -c -- "--export fc\|--play-export fc")" = 2 ]'

check 'game: short name' '[ "$(resolve_game arena)" = game-fatal-contact ]'
check 'game: another name from projects.tsv' '[ "$(resolve_game fatal-contact)" = game-fatal-contact ]'
check 'game: full name' '[ "$(resolve_game mg-pong)" = mg-pong ]'
check 'game: unknown is refused' '! resolve_game nothing >/dev/null'

check 'tag: from the file name' '[ "$(godot_tag /x/Godot_v4.7.2-stable_linux.x86_64)" = 4.7.2-stable ]'
check 'tag: a release candidate' '[ "$(godot_tag /x/Godot_v4.8-rc1_linux.x86_64)" = 4.8-rc1 ]'
printf '#!/bin/sh\necho 4.7.2.stable.official.ed1daf0bf\n' > "$T/godot"; chmod +x "$T/godot"
check 'tag: from --version' '[ "$(godot_tag "$T/godot")" = 4.7.2-stable ]'
printf '#!/bin/sh\necho nonsense\n' > "$T/notgodot"; chmod +x "$T/notgodot"
check 'tag: unreadable is refused' '! godot_tag "$T/notgodot" >/dev/null'

dest="$SELF_DIR/.godot-bin/$TAG/templates"
got="$(get_export_templates "$TAG" 2>"$T/err")"
check 'templates: returns the release template' '[ "$got" = "$dest/linux_release.x86_64" ]'
check 'templates: the template is the archive entry' '[ "$(cat "$dest/linux_release.x86_64" 2>/dev/null)" = big ]'
check 'templates: executable' '[ -x "$dest/linux_release.x86_64" ]'
check 'templates: only this platform is kept' '[ "$(ls "$dest" | wc -l)" = 1 ]'
got2="$(GS_GODOT_BASE=http://127.0.0.1:1 get_export_templates "$TAG" 2>"$T/err")"
check 'templates: a second call downloads nothing' '[ "$got2" = "$got" ] && grep -q already "$T/err"'
# A wrong checksum installs nothing.
bad=8.8.8-stable; mkdir -p "$T/rel/$bad"
cp "$T/rel/$TAG/Godot_v${TAG}_export_templates.tpz" "$T/rel/$bad/Godot_v${bad}_export_templates.tpz"
echo "$(printf '0%.0s' $(seq 128))  Godot_v${bad}_export_templates.tpz" > "$T/rel/$bad/SHA512-SUMS.txt"
check 'templates: a checksum mismatch is refused' '! get_export_templates "$bad" >/dev/null 2>"$T/err" && grep -q "checksum mismatch" "$T/err"'
check 'templates: and leaves nothing behind' '[ -z "$(ls -A "$SELF_DIR/.godot-bin/$bad/templates" 2>/dev/null)" ]'
: > "$T/rel/$bad/SHA512-SUMS.txt"
check 'templates: an unlisted archive is refused' '! get_export_templates "$bad" >/dev/null 2>"$T/err" && grep -q "no checksum" "$T/err"'
check 'templates: a missing release is refused' '! get_export_templates 7.7.7-stable >/dev/null 2>"$T/err" && grep -q "could not download" "$T/err"'

g="$T/shgame"; mkdir -p "$g"; cp "$T/game/export_presets.example.cfg" "$g/"
cfg="$g/export_presets.cfg"
set_export_preset "$g" "Linux x86_64" "/t/linux_release.x86_64"
check 'preset: written from the example' '[ -f "$cfg" ]'
check 'preset: the Linux preset has the template' '[ "$(grep -c "^custom_template/release=\"/t/linux_release.x86_64\"$" "$cfg")" = 1 ]'
check 'preset: the Windows preset is untouched' '[ "$(grep -c "^custom_template/release=\"\"$" "$cfg")" = 1 ]'
check 'preset: same line count' '[ "$(wc -l < "$cfg")" = "$(wc -l < "$g/export_presets.example.cfg")" ]'
check 'preset: the example is untouched' 'cmp -s "$g/export_presets.example.cfg" "$T/game/export_presets.example.cfg"'
set_export_preset "$g" "Linux x86_64" "/other/t"
check 'preset: an existing file is updated, not replaced' '[ "$(grep -c "^custom_template/release=\"/other/t\"$" "$cfg")" = 1 ] && [ "$(grep -c "^custom_template/release=" "$cfg")" = 2 ]'
printf '[preset.0]\nname="Linux x86_64"\n\n[preset.0.options]\nbinary_format/embed_pck=false\n' > "$cfg"
set_export_preset "$g" "Linux x86_64" "/t"
check 'preset: a missing key is added' '[ "$(tail -n1 "$cfg")" = "custom_template/release=\"/t\"" ]'
check 'preset: an unknown preset is refused' '! set_export_preset "$g" macOS /t 2>/dev/null'

mk() { printf '[preset.0]\nname="Linux x86_64"\nexclude_filter="%s"\n\n[preset.0.options]\ncustom_template/release=""\n[preset.1]\nname="Windows x86_64"\nexclude_filter="%s"\n' "$1" "${2-$1}" > "$cfg"; }
mkdir -p "$g/maps/imported"
mk "docs/*, my/own/*" "tools/*"
set_export_preset "$g" "Linux x86_64" /t 2>"$T/err"
check 'filters: both missing patterns are appended, the user patterns kept' 'grep -qxF "exclude_filter=\"docs/*, my/own/*, maps/imported/*, maps/imported_dm/*\"" "$cfg"'
check 'filters: every preset gets them' '[ "$(grep -c "maps/imported_dm/\*" "$cfg")" = 2 ] && grep -qxF "exclude_filter=\"tools/*, maps/imported/*, maps/imported_dm/*\"" "$cfg"'
check 'filters: one line says so' '[ "$(grep -c "appended maps/imported" "$T/err")" = 1 ]'
cp "$cfg" "$T/once.cfg"; set_export_preset "$g" "Linux x86_64" /t 2>"$T/err"
check 'filters: a second run changes nothing and says nothing' 'cmp -s "$cfg" "$T/once.cfg" && ! grep -q "maps/imported" "$T/err"'
mk "docs/*, maps/imported/*"
set_export_preset "$g" "Linux x86_64" /t 2>/dev/null
check 'filters: only the missing pattern is appended' 'grep -qxF "exclude_filter=\"docs/*, maps/imported/*, maps/imported_dm/*\"" "$cfg"'
printf '[preset.0]\r\nname="Linux x86_64"\r\nexclude_filter = "docs/*,  export_presets*.cfg" \r\n\r\n[preset.0.options]\r\ncustom_template/release=""\r\n' > "$cfg"
set_export_preset "$g" "Linux x86_64" /t 2>/dev/null
cr="$(printf '\r')"
check 'filters: CRLF and odd spacing are kept, the pattern appended' 'grep -qxF "exclude_filter = \"docs/*,  export_presets*.cfg, maps/imported/*, maps/imported_dm/*\" $cr" "$cfg" && grep -q "^name=.*$cr$" "$cfg"'
printf '[preset.0]\nname="Linux x86_64"\nexclude_filter=""\n[preset.0.options]\ncustom_template/release=""\n' > "$cfg"
set_export_preset "$g" "Linux x86_64" /t 2>/dev/null
check 'filters: an empty filter gets just the patterns' 'grep -qxF "exclude_filter=\"maps/imported/*, maps/imported_dm/*\"" "$cfg"'
printf '[preset.0]\nname="Linux x86_64"\nexclude_filter=PackedStringArray("a")\n[preset.0.options]\ncustom_template/release=""\n' > "$cfg"
set_export_preset "$g" "Linux x86_64" /t 2>"$T/err"
check 'filters: a line it cannot parse is kept and gets the hint' 'grep -qxF "exclude_filter=PackedStringArray(\"a\")" "$cfg" && [ "$(grep -c "cannot read" "$T/err")" = 1 ]'
rm -rf "$g/maps"; mk "docs/*"
set_export_preset "$g" "Linux x86_64" /t 2>"$T/err"
check 'filters: a game without maps/imported is left alone' '! grep -q "maps/imported" "$cfg" && [ ! -s "$T/err" ]'
mkdir -p "$g/maps/dev"; mk "docs/*"
set_export_preset "$g" "Linux x86_64" /t 2>/dev/null
check 'filters: maps/dev alone triggers and appends only maps/dev/*' 'grep -qxF "exclude_filter=\"docs/*, maps/imported/*, maps/imported_dm/*, maps/dev/*\"" "$cfg"'
rm -rf "$g/maps"
d9="$T/dgame"; mkdir -p "$d9"; git -C "$d9" init -q
set_export_preset "$d9" "Linux x86_64" /t >/dev/null 2>&1
check 'filters: the default preset leaves out the map folders' 'grep -q "^exclude_filter=.*maps/imported/\*, maps/imported_dm/\*" "$d9/export_presets.cfg"'
mkdir -p "$T/empty"
check 'preset: no file and an unknown preset is refused' '! set_export_preset "$T/empty" macOS /t 2>/dev/null && [ ! -f "$T/empty/export_presets.cfg" ]'

# A game with no presets at all (every game but FC) gets the default one, kept out of git.
d="$T/mg-plain"; mkdir -p "$d"; git -C "$d" init -q
cfg="$d/export_presets.cfg"
check 'default: written for a game with no presets' 'set_export_preset "$d" "Linux x86_64" "/t/lin" >/dev/null && [ -f "$cfg" ]'
check 'default: one preset, the one asked for, at index 0' '[ "$(grep -c "^\[preset\.[0-9]*\]$" "$cfg")" = 1 ] && [ "$(sed -n 1,3p "$cfg" | tr "\n" "|")" = "[preset.0]||name=\"Linux x86_64\"|" ]'
check 'default: export path names the game' 'grep -qx "export_path=\"build/linux/mg-plain.x86_64\"" "$cfg"'
check 'default: the template is set once' '[ "$(grep -c "^custom_template/release=\"/t/lin\"$" "$cfg")" = 1 ] && [ "$(grep -c "^custom_template/release=" "$cfg")" = 1 ]'
check 'default: pck beside the binary, all resources' 'grep -qx "binary_format/embed_pck=false" "$cfg" && grep -qx "export_filter=\"all_resources\"" "$cfg"'
check 'default: kept out of git by info/exclude' 'git -C "$d" check-ignore -q export_presets.cfg && [ -z "$(git -C "$d" status --porcelain)" ]'
set_export_preset "$d" "Linux x86_64" "/t/lin2" >/dev/null
check 'default: a second export updates it, adds nothing' '[ "$(grep -c "^\[preset\." "$cfg")" = 2 ] && grep -qx "custom_template/release=\"/t/lin2\"" "$cfg" && [ "$(grep -c "^export_presets.cfg$" "$d/.git/info/exclude")" = 1 ]'
d2="$T/mg-ignores"; mkdir -p "$d2"; git -C "$d2" init -q; echo export_presets.cfg > "$d2/.gitignore"
set_export_preset "$d2" "Linux x86_64" /t >/dev/null
check 'default: a game that ignores it already keeps info/exclude as it was' '! grep -q export_presets "$d2/.git/info/exclude" 2>/dev/null'
# An editor-written file with only another preset (Hungario's Web) gains the default as the next index.
d3="$T/game-web"; mkdir -p "$d3"
printf '[preset.0]\n\nname="Web"\nplatform="Web"\n\n[preset.0.options]\n\ncustom_template/release=""\nhtml/export_icon=true' > "$d3/export_presets.cfg"
set_export_preset "$d3" "Linux x86_64" /t >/dev/null
check 'default: appended after another preset as preset.1' 'grep -qx "\[preset.1\]" "$d3/export_presets.cfg" && grep -qx "html/export_icon=true" "$d3/export_presets.cfg" && [ "$(grep -c "^custom_template/release=\"/t\"$" "$d3/export_presets.cfg")" = 1 ] && [ "$(grep -A30 "^\[preset.1\]" "$d3/export_presets.cfg" | grep -c "^custom_template/release=\"/t\"$")" = 1 ]'
check 'default: the other preset is untouched' '[ "$(sed -n 1,8p "$d3/export_presets.cfg" | grep -c "^custom_template/release=\"\"$")" = 1 ]'
check 'default: the Windows preset names the exe' '[ "$(default_export_preset g "Windows x86_64" 0 | grep -c "^export_path=\"build/windows/g.exe\"$\|^platform=\"Windows Desktop\"$\|^application/product_name=\"g\"$")" = 3 ]'
check 'default: an unknown preset fails' '! default_export_preset g macOS 0 >/dev/null'
default_export_preset game-x "Windows x86_64" 0 > "$T/default_windows.cfg"

check 'play args: FC gets its bots and profiler' '[ "$(export_play_args game-fatal-contact | tr "\n" " ")" = "--offline +bot_quota 8 +profiler_overlay 1 +profiler_record_seconds 60 " ]'
check 'play args: FC under its old name too' '[ "$(export_play_args game-fatal-contact | wc -l)" = 7 ]'
check 'play args: any other game only --offline' '[ "$(export_play_args mg-pong | tr "\n" " ")" = "--offline " ]'

n="$T/shn"; mkdir -p "$n/addons/a" "$n/addons/b" "$n/addons/c"
printf '[libraries]\n; linux.x86_64 = "res://no.so"\nwindows.x86_64 = "res://addons/a/a.dll"\nlinux.x86_64 = "res://addons/a/bin/linux-x86_64/liba.so"\n' > "$n/addons/a/a.gdextension"
printf '[libraries]\nlinux.debug.x86_64 = "res://addons/b/libb_debug.so"\nlinux.release.x86_64 = "res://addons/b/libb_release.so"\n' > "$n/addons/b/b.gdextension"
printf '[libraries]\nwindows.x86_64 = "res://addons/c/c.dll"\n' > "$n/addons/c/c.gdextension"
out="$(export_natives "$n" linux)"
check 'natives: one line per extension' '[ "$(printf "%s\n" "$out" | wc -l)" = 3 ]'
check 'natives: a plain platform key is read, a commented one is not' '[ "$(printf "%s\n" "$out" | sed -n 1p)" = "a.gdextension	liba.so" ]'
check 'natives: the release key is read, the debug one is not' '[ "$(printf "%s\n" "$out" | sed -n 2p)" = "b.gdextension	libb_release.so" ]'
check 'natives: no library for this platform is empty' '[ "$(printf "%s\n" "$out" | sed -n 3p)" = "c.gdextension	" ]'
check 'natives: no addons folder is nothing' '[ -z "$(export_natives "$T/empty" linux)" ]'

# A library an addon loads itself from a .cfg (GameSpice Net's) is copied beside the export by hand.
r="$T/shr"; mkdir -p "$r/addons/gs_net/native/bin" "$r/addons/other/native" "$r/addons/plain/native"
printf '[configuration]\nentry_symbol = "x_init"\n[libraries]\nlinux.debug.x86_64 = "bin/libn.linux.template_debug.x86_64.so"\nlinux.release.x86_64 = "bin/libn.linux.template_release.x86_64.so"\n' > "$r/addons/gs_net/native/gs_net_native.cfg"
echo rel > "$r/addons/gs_net/native/bin/libn.linux.template_release.x86_64.so"
printf '[configuration]\nentry_symbol = "o_init"\n[libraries]\nwindows.release.x86_64 = "bin/o.dll"\n' > "$r/addons/other/native/o.cfg"
printf '[plugin]\nname="plain"\n' > "$r/addons/plain/native/plugin.cfg"
out="$(export_runtime_natives "$r" linux)"
check 'runtime natives: only cfgs with an entry_symbol' '[ "$(printf "%s\n" "$out" | wc -l)" = 2 ]'
check 'runtime natives: the release library, path kept' '[ "$(printf "%s\n" "$out" | sed -n 1p)" = "$r/addons/gs_net/native/gs_net_native.cfg	bin/libn.linux.template_release.x86_64.so" ]'
check 'runtime natives: none for this platform is empty' '[ "$(printf "%s\n" "$out" | sed -n 2p)" = "$r/addons/other/native/o.cfg	" ]'
bo="$T/bout"; mkdir -p "$bo/o"; echo stale > "$bo/o/o.cfg"
bundle_runtime_natives "$r" linux "$bo" 2>"$T/err"
check 'runtime natives: the cfg goes into <out>/<cfg name>/' '[ -f "$bo/gs_net_native/gs_net_native.cfg" ]'
check 'runtime natives: the library beside it at the cfg path' '[ "$(cat "$bo/gs_net_native/bin/libn.linux.template_release.x86_64.so" 2>/dev/null)" = rel ]'
check 'runtime natives: the debug library is not copied' '[ ! -e "$bo/gs_net_native/bin/libn.linux.template_debug.x86_64.so" ]'
check 'runtime natives: a missing one warns and leaves nothing stale' '[ ! -e "$bo/o" ] && grep -q "o: no linux x86_64 library" "$T/err"'
check 'runtime natives: the export bundles them' 'grep -q "bundle_runtime_natives \"\$dir\" linux \"\$out\"" "$H/bootstrap.sh"'

# play_export: the build is started with the profiling arguments, the caller's last.
mkdir -p "$PROJECTS_DIR/game-fatal-contact/build/linux"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/ran"\n' "$T" > "$PROJECTS_DIR/game-fatal-contact/build/linux/game-fatal-contact.x86_64"
chmod +x "$PROJECTS_DIR/game-fatal-contact/build/linux/game-fatal-contact.x86_64"
(play_export arena +bot_quota 16 --map dm_atrium) >"$T/playout" 2>&1
check 'play: the build ran with the defaults, then the caller'"'"'s' '[ "$(tr "\n" " " < "$T/ran")" = "-- --offline +bot_quota 8 +profiler_overlay 1 +profiler_record_seconds 60 +bot_quota 16 --map dm_atrium " ]'
check 'play: says where the reports land' 'grep -q "app_userdata/game-fatal-contact/profiles" "$T/playout"'
printf 'config_version=5\n[application]\nconfig/name="Fatal Contact"\nconfig/use_custom_user_dir=true\nconfig/custom_user_dir_name="game-fatal-contact"\n' > "$PROJECTS_DIR/game-fatal-contact/project.godot"
(play_export arena) >"$T/playout" 2>&1
check 'play: a custom user folder is the one named' 'grep -q "/game-fatal-contact/profiles" "$T/playout"'
mkdir -p "$PROJECTS_DIR/mg-pong"
check 'user dir: config/name names the default folder' '[ "$(printf "[application]\nconfig/name=\"Zed\"\n" > "$PROJECTS_DIR/mg-pong/project.godot"; XDG_DATA_HOME=/d user_data_dir mg-pong)" = /d/godot/app_userdata/Zed ]'
rm -f "$PROJECTS_DIR/game-fatal-contact/project.godot" "$PROJECTS_DIR/mg-pong/project.godot"
mkdir -p "$PROJECTS_DIR/mg-pong/build/linux"; cp "$PROJECTS_DIR/game-fatal-contact/build/linux/game-fatal-contact.x86_64" "$PROJECTS_DIR/mg-pong/build/linux/mg-pong.x86_64"
(play_export mg-pong --map x) >/dev/null 2>&1
check 'play: any other game gets no FC arguments' '[ "$(tr "\n" " " < "$T/ran")" = "-- --offline --map x " ]'
(play_export nothing) >/dev/null 2>&1
check 'play: an unknown game exits 2' "[ $? = 2 ]"
(list_games() { :; }; find_godot() { return 1; }; export_game arena) >/dev/null 2>"$T/err"
check 'export: no Godot is refused' "[ $? = 3 ] && grep -q 'Godot not found' \"\$T/err\""

# The delivered map folders are hidden from the import and the export, then put back.
mkdir -p "$PROJECTS_DIR/mg-pong" "$T/mapsrc/m1" "$T/mapsrc2/m2" "$PROJECTS_DIR/mg-pong/maps"
echo tex > "$T/mapsrc/m1/a.png"; echo tex > "$T/mapsrc2/m2/b.png"
ln -s "$T/mapsrc" "$PROJECTS_DIR/mg-pong/maps/imported"          # a link, as on Linux and with symlinks on Windows
cp -r "$T/mapsrc2" "$PROJECTS_DIR/mg-pong/maps/imported_dm"       # a copy, as a Windows checkout without link rights
cat > "$T/fakegodot" <<'FAKE'
#!/bin/sh
# records which map folders a Godot scan would see, then writes the executable on export
p=""; while [ $# -gt 0 ]; do case "$1" in --path) p="$2"; shift ;; --import) m=import ;; --export-release) m=export; out="$3"; shift 2 ;; esac; shift; done
echo "$m $(ls "$p/maps" | tr '\n' ' ')" >> "$FAKELOG"
[ "$m" = export ] && echo exe > "$out"
exit 0
FAKE
chmod +x "$T/fakegodot"
godot_tag() { echo 9.9.9-stable; }; get_export_templates() { echo /t; }; set_export_preset() { return 0; }
export_natives() { :; }; export_runtime_natives() { :; }; bundle_runtime_natives() { return 0; }
find_godot() { echo "$T/fakegodot"; }; list_games() { :; }
export FAKELOG="$T/godotlog"; : > "$FAKELOG"
GS_IMPORT_MAPS= export_game mg-pong >/dev/null 2>"$T/err"; rc=$?
check 'maps hidden: the export succeeds' '[ "$rc" = 0 ] && [ -s "$PROJECTS_DIR/mg-pong/build/linux/mg-pong.x86_64" ]'
check 'maps hidden: the import sees no map folder' '[ "$(grep "^import" "$FAKELOG")" = "import " ]'
check 'maps hidden: the export sees none either' '[ "$(grep "^export" "$FAKELOG")" = "export " ]'
check 'maps hidden: the link is back' '[ -L "$PROJECTS_DIR/mg-pong/maps/imported" ] && [ -f "$PROJECTS_DIR/mg-pong/maps/imported/m1/a.png" ]'
check 'maps hidden: the copy is back' '[ -f "$PROJECTS_DIR/mg-pong/maps/imported_dm/m2/b.png" ]'
check 'maps hidden: nothing is left hidden' '[ "$(ls -A "$PROJECTS_DIR/mg-pong/maps")" = "imported
imported_dm" ]'
check 'maps hidden: the maps repo got no file' '[ "$(ls -A "$T/mapsrc")" = m1 ]'
# A failed export puts them back too.
printf '#!/bin/sh\nexit 1\n' > "$T/failgodot"; chmod +x "$T/failgodot"
find_godot() { echo "$T/failgodot"; }
export_game mg-pong >/dev/null 2>&1; rc=$?
check 'maps hidden: a failed export fails' '[ "$rc" != 0 ]'
check 'maps hidden: and still puts them back' '[ -L "$PROJECTS_DIR/mg-pong/maps/imported" ] && [ -d "$PROJECTS_DIR/mg-pong/maps/imported_dm" ]'
# A crash left them hidden: the next export restores them first.
mv "$PROJECTS_DIR/mg-pong/maps/imported" "$PROJECTS_DIR/mg-pong/maps/.imported.gs-export-hidden"
restore_map_folders "$PROJECTS_DIR/mg-pong"
check 'maps hidden: a leftover is restored' '[ -L "$PROJECTS_DIR/mg-pong/maps/imported" ]'
# GS_IMPORT_MAPS=1 keeps them visible.
find_godot() { echo "$T/fakegodot"; }; : > "$FAKELOG"
GS_IMPORT_MAPS=1 export_game mg-pong >/dev/null 2>&1
check 'maps visible: GS_IMPORT_MAPS=1 leaves them for the import' '[ "$(grep "^import" "$FAKELOG")" = "import imported imported_dm " ]'
check 'maps visible: and for the export' '[ "$(grep "^export" "$FAKELOG")" = "export imported imported_dm " ]'
# A game without the folders is untouched.
mkdir -p "$PROJECTS_DIR/game-fatal-contact"; : > "$FAKELOG"
export_game fatal-contact >/dev/null 2>&1
check 'maps hidden: a game with no map folders exports' '[ -s "$PROJECTS_DIR/game-fatal-contact/build/linux/game-fatal-contact.x86_64" ] && [ ! -e "$PROJECTS_DIR/game-fatal-contact/maps" ]'
# Every game's map-pack links are hidden, from its .gitignore alone; other links are not.
LAZY_MAP_REPOS="fc-dm-maps fc-surf-dm-maps"
P="$PROJECTS_DIR/mg-pong"; rm -rf "$P/maps" "$P/build"
mkdir -p "$P/maps" "$P/world" "$P/houses/lam_a" "$P/houses/mine" "$P/props" "$P/.stores"
printf '%s\r\n' '# bootstrap-link: zz-maps/maps/custom ci' '/maps/custom/' '# bootstrap-link: zz-maps/world' '/world' \
    '# bootstrap-link: lam-maps/houses/lam_a' '/houses/lam_a' '# bootstrap-link: zz-maps/.stores' '/.stores' \
    '# bootstrap-link: gs-props/props' '/props' > "$P/.gitignore"
mkdir -p "$P/maps/custom"
check 'map packs: folders come from .gitignore' '[ "$(map_folders "$P" | grep -cxF -e maps/custom -e world -e houses/lam_a)" = 3 ] && ! map_folders "$P" | grep -qE "props|stores|mine"'
GS_IMPORT_MAPS= hide_map_folders "$P" 2>/dev/null
check 'map packs: linked folders are hidden' '[ ! -e "$P/world" ] && [ ! -e "$P/maps/custom" ] && [ ! -e "$P/houses/lam_a" ]'
check 'map packs: other folders stay' '[ -d "$P/houses/mine" ] && [ -d "$P/props" ] && [ -d "$P/.stores" ]'
restore_map_folders "$P"
check 'map packs: and come back' '[ -d "$P/world" ] && [ -d "$P/maps/custom" ] && [ -d "$P/houses/lam_a" ]'
check 'map packs: a game without a runtime fetch needs them to run' '! maps_fetched_at_runtime "$P"'
printf '%s\n' '# bootstrap-link: fc-dm-maps/maps ci' '/maps/imported_dm' > "$T/gi"; mkdir -p "$T/lazy"; cp "$T/gi" "$T/lazy/.gitignore"
check 'map packs: a game with only lazy packs runs without them' 'maps_fetched_at_runtime "$T/lazy"'
# --import (run_import) hides them too, and puts them back.
printf '#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = --path ] && { ls "$2" | tr "\\n" " " >> "$FAKELOG"; }; shift; done\n' > "$T/lsgodot"; chmod +x "$T/lsgodot"
: > "$P/project.godot"; : > "$FAKELOG"
eval "$(sed -n '/^run_import() {/,/^}/p' "$H/bootstrap.sh")"
( find_godot() { echo "$T/lsgodot"; }; games() { echo mg-pong; }; ONLY=(); JOBS=1; SELF_DIR="$H"; fail=0; GS_IMPORT_MAPS= run_import >/dev/null 2>&1 )
check 'map packs: --import does not see them' 'grep -q maps "$FAKELOG" && ! grep -qw world "$FAKELOG"'
check 'map packs: --import puts them back' '[ -d "$P/world" ] && [ -d "$P/maps/custom" ]'

# The flag loop: --export takes only its game, so later flags count; --play-export keeps the rest for the game.
loop="$(sed -n '/^while \[ \$# -gt 0 \]; do$/,/^done$/p' "$H/bootstrap.sh")"
parse() { ( ARGS=(); positional=""; unset GS_CDN_INSECURE; eval "$loop"; echo "${GS_CDN_INSECURE:-0} ${ARGS[*]}" ); }
check 'flags: --insecure after --export <game>' '[ "$(parse --export mg-pong --insecure)" = "1 --export mg-pong" ]'
check 'flags: --insecure before --export' '[ "$(parse --insecure --export mg-pong)" = "1 --export mg-pong" ]'
check 'flags: after --play-export <game> they are the game'"'"'s' '[ "$(parse --play-export mg-pong --insecure)" = "0 --play-export mg-pong --insecure" ]'

check 'docs name GS_IMPORT_MAPS\' 'grep -q GS_IMPORT_MAPS "$H/README.md" "$H"/docs/*.md'

echo "test_export (sh): $pass passed, $fail failed"
[ "$fail" = 0 ]
