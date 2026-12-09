#!/bin/bash
# check_mounts: judges a store pack mounted into a subfolder, and tracked nested project.godot files.
set -euo pipefail
H="$(cd "$(dirname "$0")/.." && pwd)"
python3 -I - "$H/tools" <<'P'
import sys; sys.path.insert(0, sys.argv[1]); import check_mounts as c
ok = lambda c_, m: (print("FAIL", m), sys.exit(1)) if not c_ else None
ok(c.judge_files("g", "addons/x/models", ["a.glb", "t.png"]) == [], "assets only is green")
ok(len(c.judge_files("g", "addons/x/models", ["a.glb", "addons/x/a.gd"])) == 1, ".gd in a subfolder mount is red")
ok(len(c.judge_files("g", "m", ["project.godot"])) == 1, "project.godot in a subfolder mount is red")
ok(c.judge_files("g", "", ["project.godot", "a.gd"]) == [], "a root mount is not judged")
ok(len(c.judge_tracked("g", ["addons/x/models/project.godot", "project.godot", "examples/p/project.godot"])) == 1, "tracked nested project.godot under addons/")
P
echo "test_check_mounts: ok"
