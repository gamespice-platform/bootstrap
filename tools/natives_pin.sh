#!/usr/bin/env bash
# natives_pin.sh: an addon exactly as a project pins it, native library included.
#
#   natives_pin.sh <repo> <tag> <addon> [libdir]   prints the pinned addon directory
#   natives_pin.sh gs-sim main gs_sim              the same for main's newest green build (refs/natives/main), no tag needed
#   natives_pin.sh --project <dir>                 prints "<addon> <pinned dir>" per pin in <dir>/.gitignore
#   natives_pin.sh --link <dir>                    relinks <dir>/addons/<addon> to its pin, exit 1 when it still loads another tag
#
# A project pins a native release in .gitignore ("# bootstrap-natives: gs-sim v0.2.34").
# bootstrap.sh unpacks that release into the ONE shared checkout, so the library there is
# whichever pin was fetched last, and hv/gpu.sh then ship that library to every box. This
# tool keys on the pin instead: <cache>/<repo>/<tag>/addons/<addon> holds the addon's files
# at <tag> (git archive from the local checkout) plus the release's linux-x86_64 library,
# checksum-checked as bootstrap.sh checks it, and the stamp "<tag> linux-x86_64".
# The directory is built once and never changed, so two worktrees pinning different tags
# never share a library. Exit status is nonzero when the pin cannot be built.
#
# Tag "main" (hv's HV_NATIVES=main): gs-sim's CI publishes the natives of each green main commit at refs/natives/main
# (COMMIT, SHA256SUMS.natives, one zip per platform; bootstrap.sh reads the same files). The directory is
# <cache>/<repo>/main-<commit>.<checksum>/addons/<addon>, its files at that commit, and the stamp starts with that id.
# The id itself is accepted as a tag once built, which holds one build over several runs while main moves on.
#
# GS_NATIVES_CACHE replaces /home/gamedev/.cache/gs-natives; GS_NATIVES_BASE and
# PROJECTS_DIR mean what they mean in bootstrap.sh.
set -euo pipefail

CACHE="${GS_NATIVES_CACHE:-/home/gamedev/.cache/gs-natives}"
PROJECTS_DIR="${PROJECTS_DIR:-/home/gamedev/godot}"
PLAT=linux-x86_64

TMP=""
die() { echo "natives_pin: $*" >&2; [ -n "$TMP" ] && rm -rf "$TMP"; exit 1; }

# One "<repo> <tag> <addon> <libdir>" per pin, read as bootstrap.sh's natives_for reads it:
# the pin line names the repository, the /addons/ line after it names the addon.
pins_of() {
    local gi="$1/.gitignore"
    [ -f "$gi" ] || return 0
    awk '/^# bootstrap-natives: /{r=$3; t=$4; l=($5=="" ? "bin" : $5); sub("/$","",l); next}
         r!="" && /^# bootstrap-/{next}
         r!="" && /^\/addons\//{a=$0; sub("^/addons/","",a); sub("/$","",a); print r, t, a, l}
         {r=""}' "$gi"
}

# Sets main_id, main_commit and main_base from the repository's refs/natives/main.
main_build() {
    local repo="$1" remote sha want
    if [ -n "${GS_NATIVES_BASE:-}" ]; then remote="$GS_NATIVES_BASE/$repo"; main_base="$remote/raw"
    else remote="https://github.com/gamespice-platform/${repo#gs-}"; main_base="https://raw.githubusercontent.com/gamespice-platform/${repo#gs-}"; fi
    sha="$(git ls-remote "$remote" refs/natives/main | cut -f1)" || die "could not read refs/natives/main of $repo"
    [ -n "$sha" ] || die "$repo publishes no natives of main (refs/natives/main)"
    main_base="$main_base/$sha"
    main_commit="$(curl -fsSL "$main_base/COMMIT")" || die "no COMMIT at $main_base"
    [[ "$main_commit" =~ ^[0-9a-f]{40}$ ]] || die "$main_base/COMMIT is not a commit"
    want="$(curl -fsSL "$main_base/SHA256SUMS.natives" | awk -v p="-$PLAT.zip" 'substr($2, length($2)-length(p)+1)==p {print $1; exit}')"
    [ -n "$want" ] || die "$repo main has no $PLAT library"
    main_id="main-${main_commit:0:12}.${want:0:8}"
}

pin() {
    local repo="$1" tag="$2" addon="$3" libdir="${4:-bin}" ref="refs/tags/$2" src="$PROJECTS_DIR/$1"
    local main_id="" main_commit="" main_base=""
    if [ "$tag" = main ]; then
        main_build "$repo"; tag="$main_id"; ref="$main_commit"
        # The newest green build can be older than main while CI runs: say so, a suite for newer Rust would test the old one.
        if git -c 'safe.directory=*' -C "$src" fetch -q origin main 2>/dev/null \
            && ! git -c 'safe.directory=*' -C "$src" diff --quiet "$main_commit" FETCH_HEAD -- rust "addons/$addon" 2>/dev/null; then
            echo "natives_pin: WARNING $repo main is ahead of its newest green natives (${main_commit:0:12}); CI is running or red" >&2
        fi
    fi
    local dest="$CACHE/$repo/$tag/addons/$addon"
    if [ -f "$dest/$libdir/.natives-$PLAT" ]; then echo "$dest"; return 0; fi
    [ -d "$src/.git" ] || [ -f "$src/.git" ] || die "$src is not a checkout"
    local git=(git -c 'safe.directory=*' -C "$src")
    if [ -n "$main_id" ]; then
        "${git[@]}" cat-file -e "$ref^{commit}" 2>/dev/null || "${git[@]}" fetch -q origin main 2>/dev/null || true
        "${git[@]}" cat-file -e "$ref^{commit}" 2>/dev/null || die "$src has no commit $ref"
    elif ! "${git[@]}" rev-parse -q --verify "$ref" >/dev/null; then
        "${git[@]}" fetch -q origin "refs/tags/$tag:refs/tags/$tag" || die "$repo has no tag $tag"
    fi
    local base sums want file got tmp os="${PLAT%-*}"
    if [ -n "$main_id" ]; then base="$main_base"
    elif [ -n "${GS_NATIVES_BASE:-}" ]; then base="$GS_NATIVES_BASE/$repo/releases/download/$tag"
    else base="https://github.com/gamespice-platform/${repo#gs-}/releases/download/$tag"; fi
    tmp="$(mktemp -d "$CACHE/.build.XXXXXX" 2>/dev/null || { mkdir -p "$CACHE" && mktemp -d "$CACHE/.build.XXXXXX"; })"
    TMP="$tmp"
    "${git[@]}" archive "$ref" "addons/$addon" | tar -x -C "$tmp" || die "git archive $repo $tag addons/$addon failed"
    sums="$(curl -fsSL "$base/SHA256SUMS.natives")" || die "no $repo $tag natives at $base"
    read -r want file <<< "$(awk -v p="-$PLAT.zip" 'substr($2, length($2)-length(p)+1)==p {print $1, $2; exit}' <<< "$sums")"
    [ -n "$file" ] || die "$repo $tag has no $PLAT library"
    curl -fsSL -o "$tmp/$file" "$base/$file" || die "could not download $base/$file"
    got="$(sha256sum "$tmp/$file" | cut -d' ' -f1)"
    [ "$got" = "$want" ] || die "$file checksum mismatch ($got, release says $want)"
    python3 -m zipfile -e "$tmp/$file" "$tmp" || die "could not unpack $file"
    rm -f "$tmp/$file"
    # gs-sim's layout is <libdir>/<platform>/; gs-net's is Godot-named files (lib.linux.*.x86_64.so).
    [ -n "$(ls -A "$tmp/addons/$addon/$libdir/$PLAT" 2>/dev/null)" ] \
        || [ -n "$(ls "$tmp/addons/$addon/$libdir/"*."$os".* 2>/dev/null)" ] \
        || die "$file has no $PLAT library under addons/$addon/$libdir"
    chmod -R a+rX "$tmp"
    echo "$tag $PLAT" > "$tmp/addons/$addon/$libdir/.natives-$PLAT"
    mkdir -p "$(dirname "$dest")"
    # Another run may have built it meanwhile: the first rename wins, both are the same tag.
    mv -T "$tmp/addons/$addon" "$dest" 2>/dev/null || [ -f "$dest/$libdir/.natives-$PLAT" ] || die "could not place $dest"
    rm -rf "$tmp"; TMP=""
    echo "$dest"
}

# --link: what hv does before a run, for callers that go round hv (gs_game_frozen_bench.sh runs gpu.sh directly, and a
# worktree's links are copies of the main checkout's, which sat on gs-sim v0.2.12 while the pin said v0.2.45: the export
# bundled the old library and the Rust server tick never ran). A missing link or a link into the shared checkout or another
# tag's cache directory is relinked to this pin's; a link into a private build (~/wt) is kept. Then the stamp must match.
if [ "${1:-}" = --link ]; then
    [ -n "${2:-}" ] || die "usage: natives_pin.sh --link <dir>"
    dir="$2"; bad=0
    while read -r repo tag addon libdir; do
        [ -n "$repo" ] || continue
        link="$dir/addons/$addon"
        cur="$(readlink -f "$link" 2>/dev/null || true)"
        # No stamp on the current target = built here or tracked in git (gs-net): not fetched, nothing to compare (as hv).
        if [ -e "$link" ] && [ ! -f "$cur/$libdir/.natives-$PLAT" ]; then continue; fi
        case "$cur" in
            /home/*/wt/*) ;;
            *) if [ ! -e "$link" ] || [ -L "$link" ]; then
                   want="$(pin "$repo" "$tag" "$addon" "$libdir")"
                   [ "$(readlink "$link" 2>/dev/null)" = "$want" ] || { mkdir -p "$dir/addons"; ln -sfn "$want" "$link"; echo "natives_pin: $link -> $want (pinned $tag)" >&2; }
                   cur="$want"
               fi ;;
        esac
        have="$(cut -d' ' -f1 "$cur/$libdir/.natives-$PLAT" 2>/dev/null || true)"
        case "$cur" in /home/*/wt/*) have="${have%%+*}" ;; esac
        if [ "$have" != "$tag" ]; then echo "natives_pin: $link loads $repo '${have:-no stamp}' but $dir pins $tag" >&2; bad=1; fi
    done < <(pins_of "$dir")
    exit $bad
fi

if [ "${1:-}" = --project ]; then
    [ -n "${2:-}" ] || die "usage: natives_pin.sh --project <dir>"
    while read -r repo tag addon libdir; do
        [ -n "$repo" ] || continue
        echo "$addon $(pin "$repo" "$tag" "$addon" "$libdir")"
    done < <(pins_of "$2")
else
    [ $# -ge 3 ] || die "usage: natives_pin.sh <repo> <tag> <addon> [libdir] | --project <dir>"
    pin "$@"
fi
