#!/usr/bin/env bash
# Give a game a Nightly PerfGame row plus its fresh-checkout perf worktree, on the shared presets (no per-game bench code).
#   perf_game_register.sh <slug> "<Display name>" <source-checkout> [template-slug]
# Does: perf_fresh.sh --setup <source-checkout> ~/wt/perf-game-<slug>; then `nightly perf game add` with the template game's
# budgets, routing and perfScript (default template: prop-hunt) and repoPath = that worktree. Re-running updates the row.
# The game itself only needs its thin tools/perf.sh (PERF_GAME=<name>) on origin/main.
set -euo pipefail
[[ $# -ge 3 ]] || { echo "usage: perf_game_register.sh <slug> <name> <source-checkout> [template-slug]" >&2; exit 2; }
slug=$1 name=$2 src=$3 tpl=${4:-prop-hunt}
dir=/home/gamedev/wt/perf-game-$slug
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/perf_fresh.sh" --setup "$src" "$dir"
git -C "$dir" cat-file -e origin/main:tools/perf.sh 2>/dev/null || { echo "perf_game_register: $slug has no tools/perf.sh on origin/main" >&2; exit 3; }
json=$(nightly perf game show "$tpl" --json)
field() { python3 -I -c 'import json,sys; v=json.load(sys.stdin)[sys.argv[1]]; print(v if isinstance(v,str) else json.dumps(v))' "$1" <<<"$json"; }
verb=add
nightly perf game show "$slug" >/dev/null 2>&1 && verb=set
nightly perf game "$verb" --id "$slug" --name "$name" --repo "$(basename "$src")" --repo-path "$dir" --engine godot --platforms native,web \
	--budgets "$(field budgets)" --routing "$(field routing)" --script "$(field perfScript)"
