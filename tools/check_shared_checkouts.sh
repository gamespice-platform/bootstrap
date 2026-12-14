#!/usr/bin/env bash
# Fails fast when a shared checkout a game links has diverged from origin/main.
#
#   tools/check_shared_checkouts.sh [GAME_DIR]      (default: the current directory)
#
# Why: a game's addons/ and content links point at the sibling checkouts (gs-game, gs-map, ...), and every suite parses
# against whatever those working trees hold. A checkout with local commits that are not on origin/main AND behind it
# cannot be fast-forwarded by sync_checkouts.sh (it will not discard someone's commits), so it stays old and a suite
# dies far from the cause, e.g. `Cannot find member "ORIG_SUFFIX" in base "GSGameMapRoam"` in tools/map_roam.gd
# (2026-12-14, gs-game 2 ahead / 10 behind). Run by game.sh before a suite; reads local refs only (the cron fetches).
#
# A checkout is DIVERGED when it is on main, has commits whose content is not on origin/main (git cherry '+') and is
# behind origin/main. Ahead only (work to land) or behind only (the cron fast-forwards it) pass. Exit 0 ok, 1 diverged.
# GS_ALLOW_DIVERGED=1 downgrades the failure to a warning.
set -uo pipefail
game="$(cd "${1:-.}" && pwd)"
bad=0; seen=" "
for l in "$game"/addons/*; do
  [ -L "$l" ] || continue
  t="$(readlink -f "$l")" || continue
  top="$(git -C "$t" rev-parse --show-toplevel 2>/dev/null)" || continue
  case "$seen" in *" $top "*) continue ;; esac; seen="$seen$top "
  [ "$(git -C "$top" rev-parse --abbrev-ref HEAD 2>/dev/null)" = main ] || continue
  git -C "$top" rev-parse -q --verify origin/main >/dev/null 2>&1 || continue
  behind="$(git -C "$top" rev-list --count HEAD..origin/main)"
  ahead="$(git -C "$top" cherry origin/main HEAD | grep -c '^+')"
  [ "$behind" -gt 0 ] && [ "$ahead" -gt 0 ] || continue
  bad=1
  echo "DIVERGED shared checkout $top: $ahead local commit(s) not on origin/main, $behind behind." >&2
  git -C "$top" log --format='  %h %s' origin/main..HEAD | head -5 >&2
  echo "  The suite would parse stale addon code. Land those commits (rebase onto origin/main, push ff-only), or keep them on a" >&2
  echo "  branch and then: git -C $top reset --hard origin/main   (sync_checkouts.sh already saved them under salvage/*)." >&2
done
if [ "$bad" = 1 ] && [ "${GS_ALLOW_DIVERGED:-0}" = 1 ]; then echo "GS_ALLOW_DIVERGED=1: continuing" >&2; exit 0; fi
exit "$bad"
