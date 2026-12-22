#!/usr/bin/env bash
# gpu.sh failed-copy counts (gpu-copyfail-stale-1): they block a box for the submission that failed, never for a later one.
# The real functions and offer's filter block are cut out of tools/gpu.sh. No boxes needed.
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
src=$here/tools/gpu.sh
h=$(mktemp -d)
trap 'rm -rf "$h"' EXIT
fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }
fns=$(sed -n '/^job_hash() /p;/^submission_id() /p;/^copyfail_[a-z]*() /p' "$src")
filter=$(sed -n '/^		blocked=0$/,/^		rm -f .*gpu-blocked/p' "$src")
[[ $fns == *submission_id* && $filter == *copyfail_count* ]] || { echo "FAIL could not cut the functions out of $src"; exit 1; }
printf 'set -euo pipefail\n%s\n' "$fns" >"$h/fns.sh"
# one `gpu.sh offer`: a child process of the submitter (heavy), printing the boxes still offered
printf '. %q\norder="ph staging02"\nset -- ./game.sh test x\n%s\necho $order\n' "$h/fns.sh" "$filter" >"$h/offer.sh"
printf '. %q\n"copyfail_$1" ph ./game.sh test x\n' "$h/fns.sh" >"$h/op.sh"
export HEAVY_DIR=$h PROJ_DIR=$h/proj TMPDIR=$h H=$h
# a submitter: one long-lived shell that runs several offers
submit() { bash -c "$1"$'\n:'; }
fails() { echo "for i in $(seq -s ' ' "$1"); do bash \$H/op.sh bump; done"; }

out=$(submit "$(fails 4); bash \$H/offer.sh" | xargs)
[[ $out == "ph staging02" ]] && ok "4 failed copies: still offered" || bad "4 fails: $out"
out=$(submit "$(fails 5); bash \$H/offer.sh; bash \$H/offer.sh" | xargs)
[[ $out == "staging02 staging02" ]] && ok "5 failed copies: the box is blocked for the rest of this submission" || bad "5 fails: $out"
out=$(submit 'bash $H/offer.sh')
[[ $out == "ph staging02" ]] && ok "a new submission of the same job is offered the box again" || bad "new submission: $out"
for f in "$h"/gpu-copyfail.ph.*; do old=${f%.*}; break; done
echo 9 >"$old"
out=$(submit 'bash $H/offer.sh')
[[ $out == "ph staging02" ]] && ok "a count file left in the old per-job name is ignored" || bad "old-format file: $out"
rm -f "$h"/gpu-copyfail.*
out=$(submit "$(fails 5); bash \$H/op.sh reset; bash \$H/offer.sh")
[[ $out == "ph staging02" ]] && ok "a successful copy resets the count" || bad "reset: $out"
exit $fail
