#!/usr/bin/env bash
# gpu.sh RUN_IMPORT: an import that leaves .import outputs missing is retried, then the job is given back (75), never run on a partial import.
set -u
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
python3 -I - "$here/../tools/gpu.sh" "$T/ri.sh" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = s.index("RUN_IMPORT='") + len("RUN_IMPORT='")
body = s[a:s.index("exit 3'\n", a)] + "exit 3"
open(sys.argv[2], "w").write(body.replace("'\"$PARSE_REPORT\"'", "true"))
PY
mkdir -p "$T/proj/.godot/imported"; cd "$T/proj" || exit 1
echo x > a.glb; printf 'dest_files=["res://.godot/imported/a.scn"]\n' > a.glb.import
cat > "$T/godot" <<'EOS'
#!/bin/bash
n=$(cat ../cnt 2>/dev/null || echo 0); echo $((n+1)) > ../cnt
[ "$n" -ge "${OKAT:-1}" ] && echo y > .godot/imported/a.scn
touch .godot/global_script_class_cache.cfg
EOS
chmod +x "$T/godot"; fail=0
run() { rm -f ../cnt .godot/imported/a.scn .godot/global_script_class_cache.cfg; OKAT=$1 bash -c "$(cat "$T/ri.sh")" run-import "$PWD" "$T/godot" "$T/log" 'Parse Error' 2>/dev/null; }
run 1; rc=$?; [ $rc = 0 ] && [ "$(cat ../cnt)" = 2 ] && echo "ok retry heals" || { echo "FAIL retry heals rc=$rc"; fail=1; }
run 9; rc=$?; [ $rc = 75 ] && [ "$(cat ../cnt)" = 3 ] && echo "ok gives back after 3" || { echo "FAIL give back rc=$rc"; fail=1; }
exit $fail
