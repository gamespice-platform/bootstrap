#!/usr/bin/env bash
# root-janitor.sh: keeps the root disk of a build box (ph-tmc-dev) free. janitor.sh only watches the ~/gpu disk.
# Removes only rebuildable things that have been idle: cargo target dirs, node_modules / .next in build workspaces,
# docker build cache, dangling images, old npm cache, journal. Never touches databases, deployed stacks or checkouts' sources.
# Install as root: /usr/local/sbin/root-janitor, cron hourly. DRY_RUN=1 only prints.
set -u
SOFT=${SOFT:-75}; HARD=${HARD:-85}; DRY=${DRY_RUN:-0}
LOG=${LOG:-/var/log/root-janitor.log}; HEALTH=${HEALTH:-/var/log/root-janitor.health}
exec 9>/run/root-janitor.lock; flock -n 9 || exit 0
used() { df --output=pcent / | tail -1 | tr -dc 0-9; }
say() { echo "$(date +%F\ %T) $*" | tee -a "$LOG"; }
snap=$(for p in /proc/[0-9]*; do { readlink "$p/cwd"; readlink "$p/exe"; tr '\0' '\n' < "$p/cmdline"; } 2>/dev/null; done)
busy() { grep -qF -- "$1" <<<"$snap"; }
touched() { [ -n "$(find "$1" -xdev -mmin -"$2" -print -quit 2>/dev/null)" ]; }
# a shared node_modules is live while a recently changed workspace symlinks to it
linked() { local l; while IFS= read -r l; do
	[ "$(readlink -f "$l")" = "$1" ] && [ -n "$(find "$(dirname "$l")" -maxdepth 1 -mmin -"$2" -print -quit)" ] && return 0
done <<<"$links"; return 1; }
WORK=(/home/christian/phws /home/christian/build /home/christian/scratch /home/gamedev/build /home/gamedev/wt /home/gamedev/phws
	/home/core/build /home/core/pb/_nm /home/core/pb/learn-build /home/core/pb/website-city-verify /home/core/pb/website-city-adsense)
CACHES=(/home/christian/.cache/gs-sim-target /home/gamedev/.cache/gs-sim-target)
sweep() { # sweep <idle hours>
	local min=$(($1 * 60)) d roots=() r
	for r in "${WORK[@]}" "${CACHES[@]}"; do [ -d "$r" ] && roots+=("$r"); done
	links=$(find "${roots[@]}" -xdev -maxdepth 4 -type l -name node_modules 2>/dev/null)
	while IFS= read -r d; do
		[ -d "$d" ] || continue
		# "target" is only a build dir if cargo says so
		[ "${d##*/}" = target ] && [ ! -f "$d/CACHEDIR.TAG" ] && [ ! -f "$d/.rustc_info.json" ] && continue
		# never a toolchain's own modules: only a project's (package.json beside it)
		case "$d" in */lib/node_modules|*/emsdk/*|*/_node*|*/node-v*) continue ;; esac
		[ "${d##*/}" = node_modules ] && [ ! -f "${d%/*}/package.json" ] && continue
		touched "$d" "$min" && continue
		busy "$d" && continue
		[ "${d##*/}" = node_modules ] && { busy "${d%/node_modules}" && continue; linked "$d" "$min" && continue; }
		say "rm $d ($(du -sh "$d" 2>/dev/null | cut -f1), idle >$1 h)"
		[ "$DRY" = 1 ] || rm -rf --one-file-system -- "$d"
	done < <(
		find "${roots[@]}" -xdev -type d \( -name target -o -name node_modules -o -name '.next' -o -name '.next-*' \) -prune -print 2>/dev/null
		for r in "${CACHES[@]}"; do find "$r" -mindepth 1 -maxdepth 1 -type d 2>/dev/null; done)
}
before=$(used)
age=48; [ "$before" -ge "$SOFT" ] && age=24; [ "$before" -ge "$HARD" ] && age=6
sweep "$age"
if [ "$DRY" != 1 ]; then
	docker builder prune -af --filter until=$((age))h >/dev/null 2>&1
	docker image prune -f >/dev/null 2>&1
	journalctl --vacuum-size=500M >/dev/null 2>&1
	find /home/*/.npm/_cacache -xdev -type f -mtime +7 -delete 2>/dev/null
fi
after=$(used)
{ echo "time: $(date -Is)"; echo "root: ${after}% used (was ${before}%)"; } > "$HEALTH"
if [ "$after" -ge "$HARD" ]; then
	say "WARNING / still ${after}% used; biggest:"
	du -xh --max-depth=3 /home /var 2>/dev/null | sort -rh | head -15 | tee -a "$LOG" >> "$HEALTH"
fi
chmod 644 "$HEALTH"; tail -n 2000 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
