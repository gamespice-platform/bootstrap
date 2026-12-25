#!/usr/bin/env bash
# A splatted variable must be built with @( ... ) on the outside. "$x = if (c) { @('a') }" unrolls
# to the string 'a', and "cmd @x" then passes one argument per character (git: "Too many arguments").
cd "$(dirname "$0")/.." || exit 1
bad=0
for f in *.ps1 tools/*.ps1; do
    for v in $(grep -oE '(^|[[:space:](])@[A-Za-z_]+([[:space:])]|$)' "$f" | grep -oE '[A-Za-z_]+' | sort -u); do
        grep -nE "\\\$$v[[:space:]]*=[[:space:]]*if[[:space:]]*\(" "$f" && { echo "FAIL $f: \$$v is splatted; write \$$v = @(if ...)"; bad=1; }
    done
done
[ $bad = 0 ] && echo "ok   splatted variables are arrays"
exit $bad
