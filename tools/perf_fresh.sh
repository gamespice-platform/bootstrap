#!/usr/bin/env bash
# Nightly perf runs measure origin/main, never a dev checkout. Nightly does `cd <PerfGame.repoPath> && <perfScript> args --out F`;
# point repoPath at a dedicated detached worktree (tools/perf_fresh.sh --setup) and perfScript at this script, and every run
# fetches origin and moves that worktree to origin/main before it execs the game's own tools/perf.sh.
#   perf_fresh.sh --setup <source-checkout> <worktree-dir>   once per game: the detached worktree under ~/wt
#   perf_fresh.sh [perf.sh args]                             in the worktree: fetch, reset to origin/main, hv local tools/perf.sh
# PERF_FRESH_REF (default origin/main) names another ref. A dirty worktree is reset: nobody edits it.
set -euo pipefail
if [[ ${1:-} == --setup ]]; then
	[[ $# == 3 ]] || { echo "usage: perf_fresh.sh --setup <source-checkout> <worktree-dir>" >&2; exit 2; }
	src=$2 dir=$3
	[[ $dir == */wt/* ]] || { echo "perf_fresh: the worktree goes under ~/wt, not $dir" >&2; exit 2; }
	git -C "$src" fetch -q origin
	[[ -e $dir ]] || git -C "$src" worktree add -q --detach "$dir" "${PERF_FRESH_REF:-origin/main}"
	echo "perf_fresh: $dir at $(git -C "$dir" rev-parse --short=12 HEAD)"
	exit 0
fi
ref=${PERF_FRESH_REF:-origin/main}
git rev-parse --git-dir >/dev/null 2>&1 || { echo "perf_fresh: $PWD is not a git worktree" >&2; exit 2; }
git fetch -q origin
git reset -q --hard "$ref"
git clean -qfd -e .godot -e addons -e maps/imported -e worlds -e worlds_dm
# The bench refuses a tree that lacks a link its main checkout has (a different world). Mirror the main checkout's untracked top-level
# symlinks (model-library, pbr-library, ...), which the clean above removes and git does not track.
main=$(cd "$(git rev-parse --git-common-dir)/.." && pwd)
if [[ $main != "$PWD" ]]; then
	for l in "$main"/*; do
		[[ -L $l ]] || continue
		n=$(basename "$l")
		git ls-files --error-unmatch "$n" >/dev/null 2>&1 && continue
		[[ -e $n || -L $n ]] || ln -s "$(readlink -f "$l")" "$n"
	done
fi
echo "perf_fresh: $(basename "$PWD") at $(git rev-parse --short=12 HEAD) ($ref)" >&2
[[ -f tools/perf.sh ]] || { echo "perf_fresh: no tools/perf.sh at $ref" >&2; exit 3; }
# The worktree has no addon links: hv links them (and the pinned natives) before it runs the game's own thin preset, which sends the bench to its GPU box.
exec "${HV:-/home/gamedev/bin/hv}" "$PWD" local bash tools/perf.sh "$@"
