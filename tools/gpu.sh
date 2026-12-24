#!/usr/bin/env bash
#
# gpu.sh — run Godot on a real GPU: Christian's always-on laptop "staging"
# (GTX 1660 Ti, Linux Mint) or desktop "staging02" (RTX 2070, Debian), reached
# from dev02 over SSH. GPU_BOX=staging02 picks the desktop; see set_box below.
#
# dev02 has no GPU, so everything it renders goes through llvmpipe: a lightmap
# bake there takes forever and a frame time there says nothing about a player's
# machine. The 1660 Ti is roughly a typical player's card, so this is where bakes,
# real-GPU screenshots and frame timings run.
#
#   ./gpu.sh status                          GPU, load and who holds the lock, on each box
#   ./gpu.sh janitor-install [box...]        install tools/janitor.sh as ~/gpu/janitor.sh plus a 10-minute cron entry (idempotent) on each
#                                            suite box (default GPU_SUITE_BOXES): age/size based pruning of idle ws/, sib/ and caches that
#                                            never touches a locked, recently touched or process-referenced workspace
#   ./gpu.sh clean [--apply]                 list (or with --apply remove) the old ~/gpu/suite/<project>/ directories on each suite
#                                            box: suites now run in ~/gpu/ws/<project>, so those are dead copies; never touches
#                                            the <project>.lock/.ls-files/.import.log files or a project that is running
#                                            also lists/removes ws/<id> and shot/<project> copies unused for GPU_CLEAN_DAYS (default 2) days, skipping
#                                            any whose lock is held; a stage also prunes ws/shot copies unused for 2 days
#   ./gpu.sh sync <project>                  copy godot/<project> to the laptop
#   ./gpu.sh run  <project> [godot args...]  sync, then run Godot there on the 1660 Ti. A bench, a bake or any other
#                                            quiet run, and exec, get the box to themselves: the start is planned (GPU_PLAN) and suites
#                                            that end before it still run. --import and --headless runs (cpu) and browser-shot (light)
#                                            go beside the suites; GPU_RUN_CLASS=quiet|cpu|light overrides. Exclusive jobs go to the
#                                            laptop, or to the desktop when it has the shorter wait (GPU_BOX pins one,
#                                            GPU_EXCL_BOXES sets the order); pull then reads from the box run used
#                                            GPU_XORG=1 run: present through a headless Xorg on the NVIDIA card (:90) instead of Xvfb; see ensure_xorg
#                                            Vulkan on the NVIDIA card unless the args ask for gl_compatibility or opengl3 (the
#                                            browser shell's renderer); that needs GPU_XORG=1, as Xvfb's GL is Mesa's software one
#   ./gpu.sh exec <command...>               any shell command there, under the lock
#   ./gpu.sh pull <project> <path> [dir]     copy a file or folder back into dir (default: its folder here)
#   ./gpu.sh browser-shot <url> <out.png>    load a page in the laptop's Chrome (WebGL2 on the 1660 Ti), save a frame
#   ./gpu.sh cdp-run [--port N] [--serve PORT] -- <command...>
#                                            cdp for one command: waits for a box with no suite running, tunnels Chrome, runs the
#                                            command with GPU_CDP_URL set (a Playwright check connectOverCDP's to it instead of
#                                            launching SwiftShader), then closes the tunnel; exit 75 when no box frees up
#   ./gpu.sh cdp-run [--port N] [--serve PORT] -- <command...>
#                                            cdp for one command: waits for a box with no suite running, tunnels Chrome, runs the
#                                            command with GPU_CDP_URL set (a Playwright check connectOverCDP's to it instead of
#                                            launching SwiftShader), then closes the tunnel; exit 75 when no box frees up
#   ./gpu.sh cdp [port]                      Chrome there with its DevTools port tunnelled to localhost:<port>
#                                            (default 9222); Playwright here: chromium.connectOverCDP("http://127.0.0.1:9222")
#                                            GPU_CDP_SERVE=8000 also tunnels the laptop's 127.0.0.1:8000 back to this machine's :8000,
#                                            so a page served here (python3 -m http.server 8000) loads in that Chrome
#   ./gpu.sh shot [--stage DIR]... [--pull DIR]... <project> <tools/x.sh | game.sh shot | xvfb-run ... godot ...>
#                                            run a screenshot tool on whichever box is free, Forward+ on Vulkan on the
#                                            NVIDIA card (godot/xvfb-run shims add the flags; the card is found by name),
#                                            and copy every new *.png back to the same path. --stage/--pull copy extra
#                                            directories over/back (same absolute path). No box: exit 75, nothing is rendered here
#                                            (GPU_LLVMPIPE_OK=1 renders on the CPU). GPU_OFFLOAD=0 stays local. heavy calls `route` for tools/screenshot*.sh, tools/camera_check*.sh,
#                                            tools/render*.sh, tools/filmstrip*.sh, tools/*_shot.sh, tools/*_shots.sh,
#                                            tools/*_screenshot.sh, tools/*_preview.sh, tools/*killview*.sh, tools/verify_ui*.sh,
#                                            tools/shot*.sh and game.sh shot before it takes a local slot. Each game's own
#                                            copy of a screenshot tool (its Xvfb, its LIBGL_ALWAYS_SOFTWARE) is routed by name
#                                            and needs no edit: the box's godot shim sets the renderer (a pinned gl_compatibility
#                                            stays Mesa's software GL there, as before), and tools/visual_check.sh stays local
#                                            because its goldens were rendered on llvmpipe.
#   ./gpu.sh both [--boxes "a b"] <command...>  the same GPU job (a perf run, a bench scene, a shot tool) on both
#                                            GPU boxes at once, each pinned to its box; {box} in an argument is the box name
#   ./gpu.sh blender [--stage DIR] [--pull DIR] -- <blender args>   Blender 4.3 on staging02's RTX 2070 (shared lock)
#   ./gpu.sh py [--stage DIR]... [--pull DIR]... -- python3 <script> [args]
#                                            a memory-hungry Python job (the BSP converters, route planners, nav
#                                            emulation) on staging02's 31 GB, the laptop when the desktop is off,
#                                            and here under `heavy` when neither answers. The current git repo is
#                                            staged and pulled back by default; see py_cmd.
#                                            --mirror: a scratch script with hard-coded absolute paths (/tmp/x, ~/wt/y): the
#                                            directories it names are staged and pulled back too; see py_cmd.
#   ./gpu.sh publish [env K=V...] tools/publish.sh [args]   (from a project dir)
#                                            a dev02-short-of-memory pack publish on staging02 (GPU_PUBLISH_BOX); the box's own
#                                            creator-token-<dev|prod> is used, lock and --out come back; see publish_cmd.
#                                            heavy routes tools/publish*.sh there itself; GPU_PUBLISH=0 keeps one local
#   ./gpu.sh offer ./game.sh [opts] test [suites...]
#   ./gpu.sh offer godot --headless --path . res://examples/x.tscn
#                                            heavy's offload hook: run a waiting suite or plain headless run on a box's
#                                            CPU (the one with most free slots), or exit 75. Sibling repositories the
#                                            project reads by ../name are staged once into ~/gpu/sib (see stage_sibling)
#   ./gpu.sh queue [summary|reap [-n]|check]  how deep the heavy queue is, how long jobs and captures have waited, duplicate and
#                                            orphaned jobs (tools/gpu_queue.sh); `status` prints the summary first. While a capture waits for
#                                            a GPU box, `offer` keeps suites on the CPU boxes (GPU_SHOT_PRIORITY=0 turns that off).
#                                            Run as gamedev: christian has no ~/.ssh/gpu-laptop, and only gamedev sees every agent's jobs.
#   ./gpu.sh capacity                        free suite slots, free GB, cpu/load/gpu/vram and the running jobs on each box
#                                            (heavy --status), under the admission mode line
#   ./gpu.sh util-install [box...]           util_sample.sh on the boxes: one utilisation row a minute in ~/gpu/util.tsv
#   ./gpu.sh util-summary [hours]            per box: CPU/load/GPU avg and p95, RAM free, suites, and how often adaptive
#                                            admission disagreed with the static count (default the last 24 h)
#                                            Admission mode: GPU_ADAPTIVE=0|log|1 or $HEAVY_DIR/gpu-adaptive (adapt_mode)
#   ./gpu.sh route <command...>              heavy's hook before it queues anything: shots go to a GPU first; suites too
#                                            when HEAVY_PREFER_OFFLOAD=1 or /var/tmp/heavy/prefer-offload is fresh (the
#                                            nightly runner sets both); `timeout N` / `env K=V` wrappers are looked through
#
# Examples:
#   ./gpu.sh run game-zombie-zone --import
#   ./gpu.sh run game-zombie-zone --script res://tools/shot.gd -- --map=mall
#   ./gpu.sh pull game-zombie-zone screenshots
#
# Three things this does that a bare `ssh laptop godot ...` gets wrong:
#
#  1. It never touches Christian's desktop. His session is display :0 on that
#     machine, with an external monitor showing dashboards 24/7. Every run gets
#     its own Xvfb display (xvfb-run -a); NVIDIA's Vulkan driver renders on the
#     GPU and presents into it, so there is no second X server and no VT switch.
#  2. It pins the NVIDIA card. The laptop also has an AMD iGPU, and Vulkan lists
#     llvmpipe too; Godot's default pick is not guaranteed to be the 1660 Ti.
#     Device 0 is the 1660 Ti (checked 2026-10-18); `status` prints the list.
#  3. One job at a time (flock on the laptop). Two bakes at once halve each
#     other's speed and can run out of its 6 GB of video memory, and a frame time
#     measured beside a bake is worthless.
#
# Clearing a stuck lock (a leaked Xvfb holding ~/gpu/.lock or .gate): on the box,
#   ls -l /proc/<pid>/fd | grep gpu/    # which process holds it (lsof ~/gpu/.lock also works)
#   ps -o pid,etime,args -p <pid>       # confirm it is an Xvfb with no job above it, then
#   kill <pid>                          # an admin's call; this script never kills one
# Every `flock FILE cmd` here uses -o so the command (and anything it leaves running) does
# not inherit the lock fd; the lock then ends with the flock process, not with its children.
#
# Both boxes are also suite lanes, for their CPUs rather than their GPUs: their
# threads and memory sit idle while dev02 (6 vCPUs, ~11 GB) queues suites two at a
# time. Each of their cores is slower than dev02's, so a suite goes there only when
# heavy would otherwise make it wait: heavy calls `offer` from its wait loop, and
# exit 75 means "not taken, keep waiting here". Christian allows using either box
# at any time without asking (2026-10-18, 2026-10-19). Suites take ~/gpu/.lock shared
# and GPU jobs take it exclusive, so a bake or frame time never shares the machine
# with a suite; a GPU job first holds ~/gpu/.gate, which stops new suites from
# being offered while it waits, so a stream of suites cannot starve it.
#
# The project goes over with links resolved (--copy-links), because each game's
# addons/ are relative symlinks into sibling repositories that do not exist on
# the laptop. The laptop keeps its own .godot/ import cache between runs, so only
# the first --import is slow. Nothing on the laptop is a repository: commit here,
# after pulling the results back.
#
# The Compatibility renderer (what the browser uses) does NOT reach the GPU from a
# native Godot under Xvfb: OpenGL there is Mesa's software path. The browser does:
# headless Chrome with CHROME_GPU_FLAGS draws WebGL2 through ANGLE on the 1660 Ti,
# with no display at all (checked 2026-10-18). Without those flags it silently
# falls back to SwiftShader, a CPU rasteriser, and every number it gives is wrong;
# a page can check with WEBGL_debug_renderer_info.

set -euo pipefail

KEY="${GPU_KEY:-$HOME/.ssh/gpu-laptop}"
# Empty: `run` finds the NVIDIA card by name on whichever box it lands on.
GPU_INDEX="${GPU_INDEX:-}"
WT_ROOT="${WT_ROOT:-$HOME/wt}"
ROOT="${GODOT_ROOT:-$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)}"
REMOTE_ROOT="gpu/godot"
# Absolute, because remote_locked quotes every argument and a quoted $HOME stays literal.
REMOTE_HOME="${GPU_REMOTE_HOME:-/home/gamedev}"
# ANGLE over the NVIDIA OpenGL ES driver; --use-angle=vulkan also reaches the card.
CHROME_GPU_FLAGS="${CHROME_GPU_FLAGS:---use-angle=gl-egl --use-gl=angle --ignore-gpu-blocklist --enable-gpu-rasterization}"
CHROME_COMMON="--headless=new --no-first-run --no-default-browser-check --window-size=1280,720"

die() { echo "gpu.sh: $*" >&2; exit 2; }

# Two boxes, picked with GPU_BOX (default the laptop). Both have user gamedev, the same
# ~/gpu layout and the same key. Each may be used at any time without asking.
#   staging    laptop: GTX 1660 Ti, Ryzen 7 4800H (16 threads), 15 GB, ~40 MB/s WiFi. Always on;
#              its own desktop session is the 24/7 stats screen, so it is never "in use".
#   staging02  desktop: RTX 2070, i7-8700K (12 threads), 31 GB, ~10 MB/s WiFi with 800 ms
#              spikes. Somebody uses it at weekends, so it may be off, or have a person at
#              it (a local, active login), and then it takes no suites (DESKTOP_GUARD).
# Suite slots: the free memory and threads each can spare beside its own desktop.
# SUITE_RESERVE_GB (2026-11-08): memory a box always keeps for itself and its owner. A suite starts only with
# reserve + SUITE_MIN_GB available, and all suites on a box run in one user slice (gpu-suites.slice) whose
# MemoryMax is re-set at every start to what they use now + available - reserve, so together they cannot eat
# into the reserve (the laptop owner keeps >= 4 GB). SUITE_VARIANTS: how many copies of one worktree a box may
# run at once (ws/<project>, ws/<project>~2, ...), so `hv shard` can spread one worktree's suites over its slots.
# Measured 2026-11-08 under a sharded 13-suite game-fatal-contact run (cgroup memory.peak/cpu.stat per suite, ~/gpu/suite/stats.tsv):
# every suite peaked at 1.05-1.1 GB (game.sh's own import is the peak; the suites themselves are below it) and used
# 0.3-1.1 cores (headless_bots 499 CPU s in 840 s, bottricks 216 in 218); a whole-repo `game.sh test` reaches ~3.8 GB
# RSS. So slots are bound by threads (staging02 12, the laptop 16 shared with its owner) and, on the laptop, by
# memory: with ~6-7 GB available the reserve (4) + SUITE_MIN_GB (2) lets 1-2 suites in at a time and the owner
# kept >= 4 GB (lowest sample 4 GB, 6 GB during the run). ph's 20 x ~1.1 GB is far inside its ~60 GB free.
# 2026-12-10 (gpu-adaptive-admission-1): staging02 8 -> 12 slots. Measured with 8/8 taken: load 1.6 on 12 threads, GPU
# 22%, 24 GB free; a suite is 0.3-1.1 cores. SUITE_CEIL (GPU_SUITE_CEIL) only a backstop in adaptive mode (0 = none):
# 2026-12-23: seats are places to wait, the load decides at the start of each import and suite (gate_take). ph's 64 seats were
# all taken with 18 jobs working, staging02's 16 with one.
# RT_MAX / RT_BUSY (2026-11-13): real-time suites (REALTIME_SUITES) failed on staging02 only when all 8 slots were busy
# (runner stalls of 90-165 ms): a box runs at most RT_MAX of them at once, starts one only while fewer than RT_BUSY
# jobs run there, and while one runs it takes no other job past RT_BUSY. GPU_RT_MAX / GPU_RT_BUSY override.
# Adaptive admission mode (2026-12-10, nightly gpu-adaptive-admission-1; the math is adapt_check in GUARD_FN):
#   0    the static SUITE_SLOTS count alone (the kill switch)
#   log  (default) the static count decides; each box writes what adaptive would have done to ~/gpu/admit.tsv
#   1    seats up to SUITE_CEIL (a backstop), and live CPU/GPU headroom decides; SUITE_SLOTS is then only the fallback when the box
#        cannot be sampled. Memory reserve, the desktop guard and RT_MAX/RT_BUSY apply in every mode.
# GPU_ADAPTIVE wins; else the first word of $HEAVY_DIR/gpu-adaptive (one switch for every heavy on dev02).
adapt_mode() {
	local m=${GPU_ADAPTIVE:-}
	[[ -n $m ]] || read -r m _ 2>/dev/null < "${HEAVY_DIR:-/var/tmp/heavy}/gpu-adaptive"
	case ${m:-log} in 0|off) echo 0 ;; 1|on) echo 1 ;; *) echo log ;; esac
}
# Planned starts for exclusive jobs (plan_excl in GUARD_FN): in adaptive mode 1, unless GPU_PLAN=0 or GPU_RESERVE=0.
plan_on() { [[ ${GPU_PLAN:-1} != 0 && ${GPU_RESERVE:-1} != 0 && $(adapt_mode) == 1 ]]; }
set_box() {
	BOX=$1
	local hi=85 lo=80 ramp=90 cost=1 smin=0.5 psicpu=25
	case $BOX in
		staging)   HOST=gamedev@staging.deacon.internal;   BOX_DESC="the laptop (staging)"
		           SUITE_SLOTS=${GPU_SUITE_SLOTS:-7} SUITE_CEIL=${GPU_SUITE_CEIL:-48} SUITE_MAX_GB=${GPU_SUITE_MAX_GB:-6} DESKTOP_GUARD=0
		           SUITE_RESERVE_GB=${GPU_SUITE_RESERVE_GB:-4} SUITE_VARIANTS=${GPU_SUITE_VARIANTS:-6} RT_MAX=${GPU_RT_MAX:-1} RT_BUSY=${GPU_RT_BUSY:-3} ;;
		staging02) HOST=gamedev@staging02.deacon.internal; BOX_DESC="the desktop (staging02)"
		           SUITE_SLOTS=${GPU_SUITE_SLOTS:-12} SUITE_CEIL=${GPU_SUITE_CEIL:-64} SUITE_MAX_GB=${GPU_SUITE_MAX_GB:-8} DESKTOP_GUARD=1
		           SUITE_RESERVE_GB=${GPU_SUITE_RESERVE_GB:-3} SUITE_VARIANTS=${GPU_SUITE_VARIANTS:-16} RT_MAX=${GPU_RT_MAX:-2} RT_BUSY=${GPU_RT_BUSY:-5} ;;
		# ph-tmc-dev (2026-11-07): a build/test VM, no GPU, 40 vCPUs, 112 GB, 320 GB disk. Suites and python jobs only (it is in
		# no shot or exclusive list); ~/gpu/janitor.sh keeps the disk under budget. Nobody sits at it, so no desktop guard.
		ph)        HOST=gamedev@ph-tmc-dev.deacon.internal; BOX_DESC="the build VM (ph)"
		           SUITE_SLOTS=${GPU_SUITE_SLOTS:-64} SUITE_CEIL=${GPU_SUITE_CEIL:-200} SUITE_MAX_GB=${GPU_SUITE_MAX_GB:-12} DESKTOP_GUARD=0
		           SUITE_RESERVE_GB=${GPU_SUITE_RESERVE_GB:-8} SUITE_VARIANTS=${GPU_SUITE_VARIANTS:-64} RT_MAX=${GPU_RT_MAX:-2} RT_BUSY=${GPU_RT_BUSY:-30}
		           # 2026-12-22: 90/85 of measured CPU with a half-core start and a ceiling of 96 took ph to load 107 on 40
		           # threads at 91% CPU, and suites timed out: every start is an import of 1-4 cores a minute later. Now 75/68,
		           # a start counts 1-1.5 cores for 90 s, CPU pressure stops starts at 15%; the overflow goes to
		           # the GPU boxes. The per-suite cap went 6 -> 12 GB: the "out of memory" kills were that cap (zombie-zone's
		           # headless_solo_edit) while 65 GB were free.
		           hi=75 lo=68 cost=1.5 smin=1 psicpu=15 ;;
		*) die "unknown GPU_BOX '$BOX' (staging, staging02 or ph)" ;;
	esac
	HOST=${GPU_HOST:-$HOST}
	ADAPT=$(adapt_mode)
	SCAN_SLOTS=$SUITE_SLOTS
	if [[ $ADAPT == 1 ]]; then (( SUITE_CEIL == 0 )) && SCAN_SLOTS=1000; (( SUITE_CEIL > SUITE_SLOTS )) && SCAN_SLOTS=$SUITE_CEIL; fi
	ADAPT_COST=${GPU_ADAPT_COST:-$cost}
	# Settings of reserve_state (GUARD_FN) for the remote shells.
	RESERVE_ENV="GPU_PLAN=$(plan_on && echo 1 || echo 0) GPU_RESERVE=${GPU_RESERVE:-1} GPU_RESERVE_FRESH_S=${GPU_RESERVE_FRESH_S:-180} GPU_RESERVE_MAX_S=${GPU_RESERVE_MAX_S:-6000} GPU_RESERVE_SUITE_WIN_S=${GPU_RESERVE_SUITE_WIN_S:-1200} GPU_PLAN_MAX_S=${GPU_PLAN_MAX_S:-900} GPU_PLAN_TURN_S=${GPU_PLAN_TURN_S:-300}"
	ADAPT_ENV="GPU_ADAPT_MODE=$ADAPT GPU_ADAPT_CEIL=$SUITE_CEIL GPU_ADAPT_COST=$ADAPT_COST GPU_ADAPT_START_MIN=${GPU_ADAPT_START_MIN:-$smin} GPU_ADAPT_PSI_CPU=${GPU_ADAPT_PSI_CPU:-$psicpu} GPU_ADAPT_HI=${GPU_ADAPT_HI:-$hi} GPU_ADAPT_LO=${GPU_ADAPT_LO:-$lo} GPU_ADAPT_RAMP_S=${GPU_ADAPT_RAMP_S:-$ramp} GPU_ADAPT_GPU_MAX=${GPU_ADAPT_GPU_MAX:-95} GPU_ADAPT_PSI_CPU_MIN=${GPU_ADAPT_PSI_CPU_MIN:-50} GPU_ADAPT_RAMP_LIVE_S=${GPU_ADAPT_RAMP_LIVE_S:-45} GPU_RUN_WAIT_S=${GPU_RUN_WAIT_S:-3600} GPU_GO_WAIT_S=${GPU_GO_WAIT_S:-3600} GPU_ROOM_WAIT_S=${GPU_ROOM_WAIT_S:-25} GPU_LOG_MAX_MB=${GPU_LOG_MAX_MB:-200}${GPU_IMPORT_SLOTS:+ GPU_IMPORT_SLOTS=$GPU_IMPORT_SLOTS} ${RESERVE_ENV:-}"
	# A capture's two remote shells: the suites' admission settings, plus the import lane's (lane_try in REMOTE_SHOT).
	SHOT_ENV="GPU_SHOT_IMPORT_SLOTS=${GPU_SHOT_IMPORT_SLOTS:-3} GPU_SHOT_IMPORT_GB=${GPU_SHOT_IMPORT_GB:-3} GPU_SHOT_IMPORT_COST=${GPU_SHOT_IMPORT_COST:-2} GPU_SHOT_AHEAD=${GPU_SHOT_AHEAD:-2} GPU_SHOT_RESERVE_GB=$SUITE_RESERVE_GB GPU_SHOT_IMPORT_S=${GPU_SHOT_IMPORT_S:-900} GPU_SHOT_IMPORT_TRIES=${GPU_SHOT_IMPORT_TRIES:-3} GPU_MIN_DISK_GB=${GPU_MIN_DISK_GB:-20} $ADAPT_ENV"
	SSH=(ssh "${SSH_OPTS[@]}" "$HOST")
	SSHQ=(timeout -k 5 "$PROBE_T" "${SSH[@]}")
}
# Every ssh/rsync/scp carries ServerAlive*: ConnectTimeout only bounds the TCP connect, so a link that
# dies later (or a box that rebooted mid-session) would block for ever; three missed 5 s probes drop it.
# SSH is for work that may run long. SSHQ is for liveness checks, probes, handshakes and small setup
# commands: a hard `timeout` as well (GPU_PROBE_TIMEOUT, default 25 s), because a remote command that
# stalls (loginctl on a box that just rebooted held an offer for 19 minutes, 2026-11-07) keeps the link
# alive. A timed-out probe is an ssh failure, so the box counts as unavailable.
PROBE_T="${GPU_PROBE_TIMEOUT:-25}"
SSH_OPTS=(-i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3)
RSH="ssh -i $KEY -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3"

# Upload cap (owner 2026-11-09, uplink ~600 Mbit/s): rsyncs from this host are limited by flock slots. Bulk (pushes):
# GPU_RSYNC_BUDGET (6) slots at GPU_RSYNC_BWLIMIT (7000) KiB/s shared by EVERY destination (2026-12-23: per-host slots
# left 11 tickets waiting for one box while the others' share sat idle). One destination holds at most
# GPU_RSYNC_HOST_SLOTS (4); a slot stays free for every other box holding none, and a destination at its fair share
# (budget / boxes) yields to one below it. All three values can only be lowered. Small (pulls of results):
# GPU_RSYNC_SMALL_SLOTS (2) per destination at GPU_RSYNC_SMALL_BWLIMIT (2000) KiB/s, outside the budget, so a pull never
# waits behind a push. A large pull says GPU_RSYNC_CLASS=bulk.
# Worst case: 6 x 7000 + 3 boxes x 2 x 2000 = 54000 KiB/s = ~440 Mbit/s; pushes to one box: ~230 Mbit/s.
# GPU_RSYNC_SLOTS=0 disables the slot queue; its other values are read only by jobs still running the per-host code.
# Waits that heavy's wall-clock cap must not count (2026-12-01): when heavy started this job it set HEAVY_WAIT_FILE, and each
# wait on someone else's work (the rsync slot queue, a sync lock, a box's exclusive/shared lock) appends "B <epoch>" when it
# starts and "E <epoch>" when it ends. heavy subtracts the sum from the job's elapsed time. No file, no-op.
wait_note() { [[ -n ${HEAVY_WAIT_FILE:-} ]] && printf '%s %s\n' "$1" "$(date +%s)" >> "$HEAVY_WAIT_FILE" 2>/dev/null; return 0; }

# rsync_held <slot.lock>...: how many of these are locked by someone, in RSYNC_HELD.
rsync_held() {
	local f fd
	RSYNC_HELD=0
	for f in "$@"; do
		{ exec {fd}<"$f"; } 2>/dev/null || continue
		flock -n "$fd" || RSYNC_HELD=$((RSYNC_HELD + 1))
		exec {fd}<&-
	done
}

# rsync_may_push <queue root> <this host's bulk dir> <budget> <host slots>: whether one more push to this host fits the
# budget shared by all hosts. Call with <root>/budget.lock held. It counts the slot locks themselves, so jobs still
# running the per-host or one-queue code are counted too (they are not held back by it).
rsync_may_push() {
	local root=$1 mine=$2 budget=$3 max=$4 d f i held total my=0 hosts=0 idle=0 share live starving=0
	local others=() holds=()
	rsync_held "$root"/slot.*.lock; total=$RSYNC_HELD
	for d in "$root"/h.*.bulk; do
		rsync_held "$d"/slot.*.lock
		total=$((total + RSYNC_HELD)); hosts=$((hosts + 1))
		if [[ $d == "$mine" ]]; then my=$RSYNC_HELD; else others+=("$d"); holds+=("$RSYNC_HELD"); fi
	done
	(( total < budget && my < max )) || return 1
	(( my > 0 )) || return 0
	share=$(( budget / hosts )); (( share > 0 )) || share=1
	for i in "${!others[@]}"; do
		held=${holds[i]}
		(( held > 0 )) || idle=$((idle + 1))
		(( my >= share && held < share )) || continue
		live=0
		for f in "${others[i]}"/[0-9]*; do [[ -e $f && -d /proc/${f##*.} ]] && live=$((live + 1)); done
		(( live <= held )) || starving=1
	done
	# Never reserve so much that a lone busy host gets less than its own limit (a queue dir left by a retired box).
	(( idle <= budget - max )) || idle=$(( budget - max ))
	(( !starving && budget - total - 1 >= idle ))
}

# Fair queue (2026-11-11): every caller drops a ticket file (name = EPOCHREALTIME in microseconds "." pid)
# in GPU_RSYNC_DIR/h.<host>.<class>/ and may only take a slot once fewer than `slots` live tickets are ahead of it (FIFO), so ~40
# polling jobs no longer race and a loser waits for tens of minutes. Tickets of dead pids are pruned by whoever
# polls next. The wait is visible: a line on stderr when it starts and every GPU_RSYNC_NOTE_S (60) seconds,
# plus `ls $GPU_RSYNC_DIR/*` (the tickets still queued, per host and class).
rsync() {
	local slots=${GPU_RSYNC_SLOTS:-2} bw=${GPU_RSYNC_BWLIMIT:-7000} dir=${GPU_RSYNC_DIR:-/tmp/gpu-rsync-q}
	# The first [user@]host:path argument names the queue; it is a pull when that argument is not the last (destination).
	local a n=0 host=local class=bulk re='^([A-Za-z0-9_.-]+@)?([A-Za-z0-9_.-]+):'
	for a in "$@"; do
		n=$((n + 1))
		if [[ $a =~ $re ]]; then host=${BASH_REMATCH[2]}; (( n < $# )) && class=small; break; fi
	done
	class=${GPU_RSYNC_CLASS:-$class}
	local budget=0 mfd ok
	if [[ $class == small ]] && (( slots > 0 )); then
		slots=${GPU_RSYNC_SMALL_SLOTS:-2} bw=${GPU_RSYNC_SMALL_BWLIMIT:-2000}
	elif (( slots > 0 )); then
		# Clamped: no job's environment may raise what all pushes together can send.
		budget=${GPU_RSYNC_BUDGET:-6} slots=${GPU_RSYNC_HOST_SLOTS:-4}
		(( budget > 0 && budget <= 6 )) || budget=6
		(( slots > 0 && slots <= 4 )) || slots=4
		(( slots <= budget )) || slots=$budget
		(( bw > 0 && bw <= 7000 )) || bw=7000
	fi
	local i fd rc t me f pos p noted=0 note=${GPU_RSYNC_NOTE_S:-60} t0=$SECONDS LC_COLLATE=C
	if (( slots <= 0 )); then command rsync --bwlimit="$bw" "$@"; return; fi
	local nextnote=$(( note < 5 ? note : 5 ))
	wait_note B
	mkdir -p "$dir" 2>/dev/null && chmod 1777 "$dir" 2>/dev/null
	# "h." keeps these directories sorting after the bare tickets of jobs still running the one-queue code.
	dir=$dir/h.$host.$class
	mkdir -p "$dir" 2>/dev/null && chmod 1777 "$dir" 2>/dev/null
	# Shared by every user on this host (gamedev, christian, core): the slot locks are created world-writable and
	# opened read-only (flock needs no write access), so a lock another user created no longer fails `exec >` and
	# leaves the caller waiting forever (2026-11-15: "job errored on a /tmp rsync-queue file").
	local root=${dir%/*}
	(( !budget )) || [[ -e $root/budget.lock ]] || { ( umask 0; : > "$root/budget.lock" ) 2>/dev/null; }
	for ((i = 1; i <= slots; i++)); do
		[[ -e $dir/slot.$i.lock ]] || { ( umask 0; : > "$dir/slot.$i.lock" ) 2>/dev/null; }
	done
	t=${EPOCHREALTIME/./}; me="$dir/$t.$BASHPID"
	printf '%s\n' "$BASHPID" > "$me" 2>/dev/null || me=
	while :; do
		pos=0
		if [[ -n $me ]]; then
			for f in "$dir"/[0-9]*; do
				[[ -e $f ]] || continue
				[[ $f == "$me" ]] && break
				# The pid is in the name: an empty ticket (a full tmpfs, a killed writer) held a queue place for a day. /proc,
				# not kill -0, which fails on another user's live job. A dead ticket we may not remove never counts.
				p=${f##*.}
				if [[ ! -d /proc/$p ]]; then rm -f "$f" 2>/dev/null; continue; fi
				pos=$((pos + 1))
			done
		fi
		if (( pos < slots )); then
			# Pushes: check the shared budget and take the slot under one mutex, so two jobs cannot both take the last one.
			ok=1 mfd=
			if (( budget )); then
				ok=0
				if { exec {mfd}<"$root/budget.lock"; } 2>/dev/null; then
					flock -w 5 "$mfd" && rsync_may_push "$root" "$dir" "$budget" "$slots" && ok=1
				fi
			fi
			fd=
			# Highest first: the low slots are the only ones jobs on the per-host code try.
			for ((i = slots; ok && i >= 1; i--)); do
				{ exec {fd}<"$dir/slot.$i.lock"; } 2>/dev/null || { fd=; continue; }
				flock -n "$fd" && break
				exec {fd}>&-; fd=
			done
			[[ -z $mfd ]] || exec {mfd}<&-
			if [[ -n $fd ]]; then
				wait_note E
				(( noted )) && echo "gpu.sh: rsync slot for $host ($class) after $((SECONDS - t0)) s" >&2
				command rsync --bwlimit="$bw" "$@"; rc=$?
				exec {fd}>&-
				[[ -n $me ]] && rm -f "$me"
				return $rc
			fi
		fi
		if (( SECONDS - t0 >= nextnote )); then
			echo "gpu.sh: waiting for an rsync slot for $host ($class), $pos ticket(s) ahead ($((SECONDS - t0)) s)" >&2
			noted=1; nextnote=$((nextnote + note))
		fi
		sleep 0.5
	done
}
set_box "${GPU_BOX:-staging}"

# A project argument is a name under $ROOT, a worktree name under $WT_ROOT, or an absolute path to either;
# proj_name reduces it to the name (the box keeps one copy per name) and proj_src prints its local directory
# ($ROOT wins when both exist, so sibling-repo lookups are unchanged).
proj_name() {
	local n=${1:-}
	if [[ $n == "$ROOT"/* ]]; then n=${n#"$ROOT"/}; elif [[ $n == "$WT_ROOT"/* ]]; then n=${n#"$WT_ROOT"/}; fi
	printf '%s' "${n%%/*}"
}
proj_src() {
	local n; n=$(proj_name "$1")
	if [[ ! -f "$ROOT/$n/project.godot" && -f "$WT_ROOT/$n/project.godot" ]]; then printf '%s' "$WT_ROOT/$n"; else printf '%s' "$ROOT/$n"; fi
}

project_dir() {
	[[ -n "${1:-}" ]] || die "which project? (a directory under $ROOT or $WT_ROOT)"
	local d; d=$(proj_src "$1")
	[[ -f "$d/project.godot" ]] || die "$d is not a Godot project"
}

# Links under a project that --copy-links cannot ship: dangling, or looping (zombie-zone-maps/maps/maps -> maps,
# made by an `ln -s` into a directory link, 2026-11-13). rsync stops on the first with rc 23 and no hint which
# link, so list them before the copy. Skips what the copy excludes (.git, .godot, screenshots). One finding per line ("dangling: ./p" or find's own loop message).
unresolved_links() {
	( cd "${1%/}/" && { LC_ALL=C find -L . \( -path ./.git -o -path ./.godot -o -path ./screenshots \) -prune -o -type l -printf 'dangling: %p\n' 2>&1 >&3 | grep -i 'loop' | sed 's/^/loop: /'; } 3>&1 | head -20 ) || true
}

# Links that loop back into their own directory (addons/gs_sql/gs_sql -> .../addons/gs_sql, made by an `ln -s <dir>
# addons/gs_x` run twice: the second run puts the link INSIDE the first link's target, i.e. inside the GameSpice SQL repo, so
# every game linking GameSpice SQL carries it; zombie-zone-maps/maps/maps, 2026-11-13). --copy-links would follow it forever, and
# nothing can read it as a file, so it is safe to leave out of the copy: one project-relative path per line, no leading "./".
# Found from find's own "File system loop detected; 'X' is part of ..." notice (C locale, so ASCII quotes); only a real link
# counts. A link chain that never resolves (A -> B -> A, or a ring of three) has no directory loop: find reports it as
# "Too many levels of symbolic links" instead, and that is found here too. Nothing can read either kind.
loop_links() {
	( cd "${1%/}/" && LC_ALL=C find -L . \( -path ./.git -o -path ./.godot -o -path ./screenshots \) -prune -o -print 2>&1 >/dev/null \
		| sed -n -e "s/^find: File system loop detected; '\(.*\)' is part of the same file system loop as .*/\1/p" \
			-e "s/^find: '\(.*\)': Too many levels of symbolic links\$/\1/p" \
		| while IFS= read -r p; do [[ -L $p ]] && printf '%s\n' "${p#./}"; done ) || true
}

# unresolved_links minus the loops loop_links finds (those are excluded from the copy instead). $1 project; the rest of the
# arguments are the loop paths to leave out of the report.
unresolved_except_loops() {
	local d=$1 l out; shift
	out=$(unresolved_links "$d" || true)
	for l in "$@"; do out=$(grep -vF -- "'./$l'" <<<"$out" || true); done
	grep -v '^$' <<<"$out" || true
}

# ---- one upload per tree per box (2026-11-15, nightly heavy-queue-diag-1) ----
# hv shard sends one job per suite and a box puts each in its own workspace (ws/<project>, <project>~2 .. ~8 on ph), so the
# same tree crossed the uplink up to 8 times per run (~270 MB each for a zombie-zone worktree), and the 2-3 rsync slots at
# 18 MB/s became the queue's bottleneck (57 waiters). Now offer_on's sync_ws uploads a tree once per box into
# ws/<project>~src/<project>, stamped ws/<project>~src/.tree-hash with tree_hash, and fills each workspace from that copy
# on the box (a local rsync). A later job whose tree hashes the same skips the upload and the rsync slot queue.
# Never stale or half-synced: the stamp is removed before an upload and written only after one that succeeded AND after
# which the tree still hashes as before it (an edit during the upload uploads again, at most 3 times, then the job goes
# back to the queue like any failed copy, counted by copyfail); the box checks the stamp before and after filling the
# workspace, under the ~src workspace's own lock (which janitor.sh and prune_stale honour). All of it runs under one lock
# per box and project on this host (GPU_SYNC_LOCK_DIR, default /tmp/gpu-sync-locks), so a shard's suites wait for the
# one transfer instead of each starting their own. GPU_SYNC_ONCE=0 is the old direct upload into each workspace.

# ---- never another tree's content (2026-12-23) ----
# rsync's quick check takes a file with the same size and mtime for the same file. Across trees that is wrong: a new
# worktree starts from a sibling's copy (--link-dest) and kept the sibling's content, so a "before" run tested the fixed
# code. tree_id (host + real path) is part of tree_hash and is noted beside each copy (ws/<name>~src/.source,
# <dest>.source); a copy made from, or over, files of another tree compares contents (--checksum). Updates from the same
# tree keep the quick check, to the nanosecond (--modify-window=-1), as tree_hash does.
tree_id() { printf '%s:%s' "$(hostname)" "$(readlink -f "$1")"; }

# tree_hash <dir> [<project-relative path left out of the copy>...]: a hash of what the copy to a box ships: every entry,
# links followed as --copy-links does, with type, mode, size and mtime in ns (rsync's quick check, finer), plus the list of
# left-out paths. *.import and *.uid files count by content and directories without size and mtime: every --import of a
# shared addon rewrites them unchanged (2026-12-23: 1428 in 3 h), which re-queued the next job for an upload. .godot, .git and screenshots directories are left out as the copy leaves them out; anything the hash
# covers beyond the copy can only cost a needless upload, never a stale tree.
tree_hash() {
	local d=${1%/} p pr=(); shift
	[[ -d $d ]] || return 1
	for p in "$@"; do pr+=(-o -path "./$p"); done
	{ printf 'x %s\n' "$@"
	  printf 'id %s\n' "$(tree_id "$d")"
	  ( cd "$d/" && LC_ALL=C find -L . \( -type d \( -name .godot -o -name .git -o -name screenshots \) "${pr[@]}" \) -prune \
		-o -type d -printf 'd %m %P\n' \
		-o -type f \( -name '*.import' -o -name '*.uid' \) -printf 'c %m %P\n' -exec md5sum {} + \
		-o -printf '%y %m %s %T@ %P\n' 2>/dev/null ) | LC_ALL=C sort
	} | md5sum | cut -c1-32
}

# own_hash <dir> [<left-out path>...]: tree_hash of the worktree's own entries only. Links are not followed (each counts
# by its target path, %l) and *.import / *.uid files, which any local --import rewrites, are left out. sync_tree compares
# it across an upload, so an agent re-importing a SHARED addon checkout that this worktree links (gs_props, gs_sim lib,
# ...) no longer makes the upload fail with "changed during its upload" (nightly hv-same-wt-race-1, 2026-11-27); a real
# edit to the worktree's own files, or a link pointed elsewhere, still uploads again.
own_hash() {
	local d=${1%/} p pr=(); shift
	[[ -d $d ]] || return 1
	for p in "$@"; do pr+=(-o -path "./$p"); done
	{ printf 'x %s\n' "$@"
	  ( cd "$d/" && LC_ALL=C find . \( -type d \( -name .godot -o -name .git -o -name screenshots \) "${pr[@]}" \) -prune \
		-o \( -name '*.import' -o -name '*.uid' \) -o -printf '%y %m %s %T@ %P %l\n' 2>/dev/null ) | LC_ALL=C sort
	} | md5sum | cut -c1-32
}

# Runs on the box: fills ws/<wsid>/<project> from ws/<src>/<project> when the stamp there is the tree dev02 hashed.
read -r -d '' WS_FROM_SRC <<'EOF' || true
set -u
src=$1 project=$2 dest=$3 h=$4 tid=$5; shift 5
cd ~/gpu || exit 3
mkdir -p suite
exec 8>>"suite/$src.lock"
flock -w 600 8 || { echo "gpu.sh: ws/$src on $(hostname) stayed locked for 600 s" >&2; exit 4; }
touch "ws/$src" 2>/dev/null
at() { [ "$(cat "ws/$src/.tree-hash" 2>/dev/null)" = "$h" ] || { echo "gpu.sh: ws/$src on $(hostname) is not at tree $h $1 the copy into $dest" >&2; exit 5; }; }
at before
mkdir -p "$dest" || exit 6
# A workspace last filled from another tree (or by an unknown one) is compared by content, not by size and mtime.
sum=()
[ "$(cat "$dest.source" 2>/dev/null)" = "$tid" ] || [ -z "$(ls -A "$dest")" ] || sum=(--checksum)
rm -f "$dest.source"
set -- --modify-window=-1 "${sum[@]}" "$@"
# Files of GPU_HARDLINK_MIN (256K) and up (maps, models, textures: read-only inputs nothing rewrites in place) are
# hardlinks to the ~src copy, smaller ones (.import, cfg, scripts, which a job may rewrite in place) are copies. A copy
# shares no bytes, so a filesystem without hardlinks (or GPU_HARDLINK=0) falls back to the plain full copy.
here=$PWD
if [ "${GPU_HARDLINK:-1}" != 0 ] && rsync -a --delete --min-size="${GPU_HARDLINK_MIN:-256K}" --link-dest="$here/ws/$src/$project" "$@" "ws/$src/$project/" "$dest/" 2>/dev/null; then
	rsync -a --delete --max-size="$(( $(numfmt --from=iec "${GPU_HARDLINK_MIN:-256K}") - 1 ))" "$@" "ws/$src/$project/" "$dest/" || exit 6
else
	rsync -a --delete "$@" "ws/$src/$project/" "$dest/" || exit 6
fi
at after
printf '%s\n' "$tid" > "$dest.source"
touch "$dest" 2>/dev/null
exit 0
EOF

# Held on the box, not only on this host, so jobs started from any host (dev02, a builder's laptop, another box) wait for
# one transfer: one ssh session runs `flock` on ~/gpu/.sync.d/<name>.lk there and holds it until its stdin closes, so the
# lock goes with the session (a crashed or killed job, a dropped link) and needs no cleanup. A session that outlives its
# job (a hung link that never closes) lets go by itself after GPU_SYNC_LOCK_STALE_S (default 3600) seconds; waiting is
# capped by GPU_SYNC_LOCK_WAIT_S (default 1800). Needs a global coproc SYNCLK: one lock held per process at a time.
box_lock() {
	local name=$1 line="" t0=$SECONDS
	coproc SYNCLK { exec "${SSH[@]}" "mkdir -p gpu/.sync.d && exec flock -o -w ${GPU_SYNC_LOCK_WAIT_S:-1800} gpu/.sync.d/$name.lk bash -c 'echo LOCKED; exec timeout ${GPU_SYNC_LOCK_STALE_S:-3600} head -c1 >/dev/null'" 2>&1; }
	if read -r -t "$(( ${GPU_SYNC_LOCK_WAIT_S:-1800} + 60 ))" line <&"${SYNCLK[0]}" && [[ $line == LOCKED ]]; then
		(( SECONDS - t0 < 2 )) || echo "gpu.sh: waited $((SECONDS - t0)) s for another host's copy of $name to $BOX" >&2
		return 0
	fi
	box_unlock
	echo "gpu.sh: could not take the copy lock of $name on $BOX (${line:-no answer} after $((SECONDS - t0)) s)" >&2
	return 1
}
box_unlock() {
	# bash unsets SYNCLK_PID the moment it reaps the coproc (holder gone, or gone while we close its stdin below), so keep
	# a copy: every later use of the bare name is an unbound variable under set -u.
	local pid=${SYNCLK_PID:-}
	[[ -n $pid ]] || return 0
	eval "exec ${SYNCLK[1]}>&-" 2>/dev/null || true
	local i; for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.3; done
	kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; return 0
}

# sync_repo_id <dir>: the repository a worktree belongs to (its git common dir's parent name), "" when unknown.
sync_repo_id() {
	local c; c=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
	c=$(dirname "$c"); printf '%s' "${c##*/}" | tr -c 'A-Za-z0-9._-' '_'
}
# sync_prepare <name> <repo> <tree id>: readies ws/<name>~src on $BOX for an upload. Prints "other" when files already there
# may be another tree's, and "donor <dir>" for a finished copy of the same repo to --link-dest (another worktree of it,
# same game, same shared addons): identical files are hardlinked, not sent, so a new worktree name uploads its delta,
# not 3 GB (2026-12-01: 536 s for a worktree of a repo the box already had). The janitor leaves a copy touched in the
# last 10 minutes alone, so it is touched here (the hash and the queue before this can take longer).
sync_prepare() {
	local name=$1 repo=$2 src="$1~src" q; q=$(printf '%q' "$3")
	"${SSHQ[@]}" "mkdir -p gpu/ws/$src/$name && rm -f gpu/ws/$src/.tree-hash && touch gpu/ws/$src gpu/ws/$src/$name
		[ \"\$(cat gpu/ws/$src/.source 2>/dev/null)\" = $q ] || [ -z \"\$(ls -A gpu/ws/$src/$name)\" ] || echo other
		rm -f gpu/ws/$src/.source
		[ -z '$repo' ] || printf '%s\n' '$repo' > gpu/ws/$src/.repo
		[ -z '$repo' ] || for d in \$(ls -dt gpu/ws/*~src 2>/dev/null); do
			[ \"\$d\" != gpu/ws/$src ] && [ \"\$(cat \$d/.repo 2>/dev/null)\" = '$repo' ] && [ -f \$d/.tree-hash ] || continue
			for x in \$d/*/; do [ -d \"\$x\" ] && { echo \"donor \$PWD/\${x%/}\"; break; }; done; break
		done" </dev/null
}

# sync_tree <dir> <name> <dest, relative to ~/gpu on the box> [the job's extra rsync filter args, --exclude /<path> pairs]:
# <dir> into ~/gpu/<dest> on $BOX, uploading only when the box's ws/<name>~src copy is not at this tree. Returns non-zero,
# with a line on stderr, on any failure. sync_ws (a suite workspace), sync_project (godot/<name>) and shot_on (shot/<name>)
# all go through it, laptop included.
sync_tree() {
	local rc=0
	sync_tree_once "$@" || rc=$?
	# rc 4/5 from the copy on the box: the ~src copy was locked for 600 s, or lost its stamp between the upload and the copy
	# (the janitor removing it, 2026-12-01). The stamp is gone then, so a second pass uploads the delta again.
	if (( rc == 4 || rc == 5 )); then
		echo "gpu.sh: ws/$2~src on $BOX changed under the copy (rc $rc); uploading and copying once more" >&2
		rc=0; sync_tree_once "$@" || rc=$?
	fi
	return $rc
}
sync_tree_once() {
	local dir=$1 name=$2 dest=$3; shift 3
	local ex=("$@") paths=() i src="$name~src" h h2 o o2 st= try fd q rc t0=$SECONDS repo= donor= ld=() tid was
	local filt=(--exclude '.godot/' --exclude '.git/' --exclude 'screenshots/' "${ex[@]}")
	if [[ ${GPU_SYNC_ONCE:-1} == 0 ]]; then
		"${SSHQ[@]}" "mkdir -p gpu/$dest && rm -f gpu/$dest.source" </dev/null || return 1
		rsync -az --delete --copy-links --checksum "${filt[@]}" -e "$RSH" "$dir/" "$HOST:gpu/$dest/"; return
	fi
	for ((i = 0; i < ${#ex[@]}; i++)); do [[ ${ex[i]} == --exclude && ${ex[i+1]:-} == /* ]] && paths+=("${ex[i+1]#/}"); done
	local ldir=${GPU_SYNC_LOCK_DIR:-/tmp/gpu-sync-locks} lk
	mkdir -p "$ldir" 2>/dev/null && chmod 1777 "$ldir" 2>/dev/null
	lk=$ldir/$BOX.$name.lock
	# World-writable and opened read-only, like the rsync slot locks: shared by every user on this host. This host's jobs
	# queue here (one ssh session in all, not one per waiting job); the box lock below covers the other hosts.
	[[ -e $lk ]] || { ( umask 0; : > "$lk" ) 2>/dev/null; }
	{ exec {fd}<"$lk"; } 2>/dev/null || { echo "gpu.sh: cannot open the sync lock $lk" >&2; return 1; }
	wait_note B
	if ! flock -w "${GPU_SYNC_LOCK_WAIT_S:-1800}" "$fd"; then
		wait_note E; exec {fd}<&-; echo "gpu.sh: waited $((SECONDS - t0)) s for another job's copy of $name to $BOX; giving up" >&2; return 1
	fi
	(( SECONDS - t0 < 2 )) || echo "gpu.sh: waited $((SECONDS - t0)) s for another job's copy of $name to $BOX" >&2
	box_lock "$name" || { wait_note E; exec {fd}<&-; return 1; }
	wait_note E
	tid=$(tree_id "$dir")
	h=$(tree_hash "$dir" "${paths[@]}") || { box_unlock; exec {fd}<&-; echo "gpu.sh: cannot hash $dir: $(cd "$dir" && find -L . -name .git -prune -o -name .godot -prune -o -printf '' 2>&1 | head -2 | tr '\n' ' ')(fix the tree; every box would fail the same way)" >&2; return 3; }
	st=$("${SSHQ[@]}" "cat gpu/ws/$src/.tree-hash 2>/dev/null" </dev/null) || st=
	if [[ $st == "$h" ]]; then
		echo "gpu.sh: $name (tree ${h:0:12}) is already on $BOX; no upload" >&2
		repo=$(sync_repo_id "$dir")
		[[ -z $repo ]] || "${SSHQ[@]}" "printf '%s\n' $repo > gpu/ws/$src/.repo; touch gpu/ws/$src" </dev/null || true
	else
		st=
		repo=$(sync_repo_id "$dir")
		for try in 1 2 3; do
			was=$(sync_prepare "$name" "$repo" "$tid") || break
			donor=$(sed -n 's/^donor //p' <<<"$was")
			# Once set, the content comparison stays for the retries.
			[[ -z $was || ${ld[0]:-} == --checksum ]] || ld=(--checksum)
			[[ -z $donor ]] || { ld=(--checksum --link-dest="$donor/"); echo "gpu.sh: $name on $BOX starts from ${donor##*/gpu/ws/} (same repo); sending the delta" >&2; }
			o=$(own_hash "$dir" "${paths[@]}") || break
			rsync -az --delete --copy-links --modify-window=-1 "${ld[@]}" "${filt[@]}" -e "$RSH" "$dir/" "$HOST:gpu/ws/$src/$name/" || break
			h2=$(tree_hash "$dir" "${paths[@]}") || break
			o2=$(own_hash "$dir" "${paths[@]}") || break
			# Only linked (shared) trees or import outputs changed: keep this copy and stamp it with the hash taken before
			# it, which the tree no longer has, so the next job uploads the delta instead of trusting a mixed copy.
			[[ $h2 != "$h" && $o2 == "$o" ]] && echo "gpu.sh: linked or imported files under $dir changed during its upload to $BOX (another agent's import of a shared addon?); keeping this copy" >&2
			if [[ $h2 == "$h" || $o2 == "$o" ]]; then
				"${SSHQ[@]}" "printf '%s\n' $(printf '%q' "$tid") > gpu/ws/$src/.source && printf '%s\n' $h > gpu/ws/$src/.tree-hash" </dev/null && st=$h
				break
			fi
			echo "gpu.sh: $dir changed during its upload to $BOX; uploading again ($try/3)" >&2
			h=$h2
		done
		[[ $st == "$h" ]] || { box_unlock; exec {fd}<&-; echo "gpu.sh: uploading $name to $BOX failed" >&2; return 1; }
		echo "gpu.sh: uploaded $name (tree ${h:0:12}) to $BOX in $((SECONDS - t0)) s" >&2
	fi
	q=$(printf '%q ' "$src" "$name" "$dest" "$h" "$tid" "${filt[@]}")
	rc=0; timeout -k 5 "${GPU_SYNC_COPY_TIMEOUT:-900}" "${SSH[@]}" "bash -c $(printf '%q' "$WS_FROM_SRC") _ $q" </dev/null || rc=$?
	box_unlock; exec {fd}<&-
	(( rc == 0 )) || echo "gpu.sh: filling gpu/$dest from ws/$src on $BOX failed (rc $rc)" >&2
	return $rc
}

# sync_ws <wsid> [filter args]: $PROJ_DIR into the suite workspace ws/<wsid>/<project>.
sync_ws() { local wsid=$1; shift; sync_tree "$PROJ_DIR" "$project" "ws/$wsid/$project" "$@"; }

# sync_dir_once <dir> <name> [failure command, default die] [extra rsync filter args]: <dir> into ~/gpu/godot/<name> on $BOX
# through sync_tree (once per tree per box; GPU_SYNC_ONCE=0 is the old direct upload). A self-looping link is left out of
# the copy with a warning; other dangling or looping links stop it through the failure command.
sync_dir_once() {
	local d=$1 n=$2 fail=${3:-die}; shift 3 || shift $#
	sync_loopsafe "$d" "$n" "${REMOTE_ROOT#gpu/}/$n" "$fail" "$@"
}

# sync_loopsafe <dir> <name> <dest> <failure command> [rsync filter args]: sync_tree with self-looping links left out
# (warning) and other dangling or looping links stopped through the failure command. Every copy path goes through it, so
# a stray loop link can no longer make the tree unhashable (shot_on once called sync_tree directly).
sync_loopsafe() {
	local d=$1 n=$2 dest=$3 fail=$4; shift 4
	local bad loops=() ll xl=("$@")
	while IFS= read -r ll; do
		[[ -n $ll ]] || continue
		loops+=("$ll"); xl+=(--exclude "/$ll")
		echo "gpu.sh: WARNING $d/$ll is a link that loops; left out of the copy to $BOX. Remove it (a repeated \`ln -s\` into a directory link makes these)." >&2
	done < <(loop_links "$d")
	bad=$(unresolved_except_loops "$d" "${loops[@]}")
	[[ -z $bad ]] || $fail "$d has links that dangle or loop, so --copy-links cannot copy it to $BOX (rsync would stop with rc 23). Fix or remove them:
$(sed 's/^/  /' <<<"$bad")"
	sync_tree "$d" "$n" "$dest" "${xl[@]}"
}

sync_project() {
	project_dir "$1"
	local n d; n=$(proj_name "$1"); d=$(proj_src "$1")
	sync_dir_once "$d" "$n" die
}

# Runs a command on the laptop under the one-job lock. printf %q keeps arguments
# with spaces or quotes intact across the ssh hop.
#
# GATE_WAIT (seconds, set by excl): while it is >0, give up waiting for the running suites
# after that long and exit 197, which drops ~/gpu/.gate again so the box takes suites
# instead of idling every slot behind one exclusive job (the staging02 "gate" state).
remote_locked() {
	local cmd w=
	cmd=$(printf '%q ' "$@")
	if plan_on; then
		ssh_waiting "GPU_FAIR_T0=${GPU_FAIR_T0:-} ${RESERVE_ENV:-} GPU_PLAN_WAIT_S=${GATE_WAIT:-0} bash -c $(printf '%q' "$GUARD_FN"$'\n''plan_excl "$@"') _ bash -lc " "$cmd"
		return
	fi
	(( ${GATE_WAIT:-0} > 0 )) && w="-E 197 -w $GATE_WAIT "
	# fair_excl (GUARD_FN) queues first, then execs the flock chain, so its ticket lives exactly as long as the job.
	ssh_waiting "GPU_FAIR_T0=${GPU_FAIR_T0:-} ${RESERVE_ENV:-} bash -c $(printf '%q' "$GUARD_FN"$'\n''fair_excl; exec "$@"') _ flock -o ~/gpu/.gate flock $w-o ~/gpu/.lock bash -lc " "$cmd"
}

# ssh_waiting <remote prefix up to the bash -lc> <command>: run it on the box. Under heavy (HEAVY_WAIT_FILE set) the time
# until the locks in the prefix are held is recorded as a wait: the remote shell prints LOCK_HELD_MARK on stderr first, the
# filter below turns it into the "E" line and drops it, and a session that ends without ever holding the lock closes its wait
# at EOF. The exit status is ssh's, as before.
LOCK_HELD_MARK=@@gpu-lock-held@@
ssh_waiting() {
	local prefix=$1 cmd=$2
	if [[ -z ${HEAVY_WAIT_FILE:-} ]]; then "${SSH[@]}" "$prefix$(printf '%q' "$cmd")"; return; fi
	wait_note B
	"${SSH[@]}" "$prefix$(printf '%q' "echo $LOCK_HELD_MARK >&2; $cmd")" 2> >(
		open=1
		while IFS= read -r l || [[ -n $l ]]; do
			if [[ $l == "$LOCK_HELD_MARK" ]]; then (( open )) && wait_note E; open=0; else printf '%s\n' "$l" >&2; fi
		done
		(( open )) && wait_note E)
}

# remote_shared <key> cmd...: like remote_locked, for CPU-only preparation (a headless --import, a release export). It holds
# ~/gpu/.lock shared, as a suite does, and never takes ~/gpu/.gate, so the box keeps taking suites meanwhile; a per-key
# ~/gpu/prep.<key>.lock keeps two preparations of the same thing apart. Taking the gate for these left PH showing 0/30 free
# with its CPU idle for the length of an import. It still waits for (or, with GATE_WAIT, gives up on with 197) an
# exclusive holder, which needs the box to itself.
remote_shared() {
	local key=$1 cmd w=
	if plan_on; then remote_beside prep "$@"; return; fi
	shift
	cmd=$(printf '%q ' "$@")
	(( ${GATE_WAIT:-0} > 0 )) && w="-E 197 -w $GATE_WAIT "
	ssh_waiting "flock $w-o ~/gpu/prep.$key.lock flock $w-s -o ~/gpu/.lock bash -lc " "$cmd"
}

# remote_beside <prep|cpu|light> <key> cmd...: run it beside the suites (plan_shared in GUARD_FN). prep and cpu use no GPU;
# light draws frames but times nothing, and takes one of the two shot slots.
remote_beside() {
	local class=$1 key=$2 cmd
	shift 2
	cmd=$(printf '%q ' "$@")
	ssh_waiting "${RESERVE_ENV:-} GPU_PLAN_WAIT_S=${GATE_WAIT:-0} bash -c $(printf '%q' "$GUARD_FN"$'\n''plan_shared "$@"') _ ${GPU_EST_S:-300} $(printf '%q' "$key") $class bash -lc " "$cmd"
}

# run_class <godot args>: does this run need the box to itself? quiet = yes (anything that times or measures, and anything not
# recognised), cpu = no GPU (--import, --headless), light = draws frames but times nothing (renders, screenshots, sheets).
# Every `run` used to be exclusive, so an import kept suites off a whole box. GPU_RUN_CLASS=quiet|cpu|light overrides.
run_class() {
	case ${GPU_RUN_CLASS:-} in quiet|cpu|light) echo "$GPU_RUN_CLASS"; return ;; esac
	[[ ${GPU_RELEASE:-0} != 1 && ${GPU_XORG:-0} != 1 ]] || { echo quiet; return; }
	local a w class=quiet
	for a in "$@"; do [[ $a != --import ]] || { echo cpu; return; }; done
	for w in $(printf '%s ' "$@" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9' ' '); do
		case $w in
			perf|perfs|bench*|profile*|profiling|timing*|frametime*|hitch*|fps|latency|tick|ticks|cost|speed|measure*|budget|soak|load|stress) echo quiet; return ;;
			render*|screenshot*|shot|shots|visual*|capture*|sheet|sheets) class=light ;;
		esac
	done
	for a in "$@"; do
		case $a in --headless) echo cpu; return ;; --write-movie|--write-movie=*) class=light ;; esac
	done
	echo "$class"
}

# Parse errors in `run` (2026-11-26): headless Godot with a script it cannot parse idles instead of exiting, so a bench over a
# broken tree (a duplicated add_cvar line in FC) looked like a silent hang. RUN_IMPORT is run's import on the box (args: project
# dir, godot, log, regex). It keeps the log (~/gpu/run-import.<project>.log), retries once over a cleared class cache as the
# suite import does (a stale cache reads as "Could not resolve"), and when the errors stay it prints them with their
# res://file:line, drops the class cache so the next run imports again, and exits 3. An import it skips (cache newer than every
# source) keeps the last log, which was clean, since a failed one leaves no cache. IMPORT_ERR_RE is the suite import's check.
IMPORT_ERR_RE='SCRIPT ERROR|Parse [Ee]rror|Failed to load script|Could not resolve'
RUN_ERR_RE='Parse Error|Compile Error|Failed to load script'
PARSE_REPORT='grep -E -A1 "$re" "$log" | grep -E "$re|res://[^ )]*:[0-9]+" | head -40 >&2'
RUN_IMPORT='cd "$1" || exit 0
g=$2 log=$3 re=$4 cc=.godot/global_script_class_cache.cfg
! grep -q "class\": &\"Dot" "$cc" 2>/dev/null || rm -f "$cc" .godot/uid_cache.bin
imp() { timeout 900 "$g" --headless --path . --import >"$log" 2>&1 </dev/null; }
miss() { find -L . \( -type d -name ".?*" \) -prune -o -name "*.import" -print | while read -r f; do [ -e "${f%.import}" ] || continue; grep -q "^valid=false" "$f" && continue; grep "^dest_files=" "$f" | grep -o "res://[^\"]*" | while read -r p; do [ -e "${p#res://}" ] || { echo "${f%.import}"; break; }; done; done; }
need=0
if [ ! -f "$cc" ] || [ -n "$(find -L . -path ./.godot -prune -o \( -name "*.import" -o -name "*.glb" -o -name "*.gd" \) -newer "$cc" -print -quit)" ]; then need=1; fi
m=$(miss)
for try in 1 2 3; do
	[ "$need" = 1 ] || [ -n "$m" ] || break
	imp
	if grep -qE "$re" "$log"; then rm -f "$cc" .godot/uid_cache.bin; imp; fi
	need=0; m=$(miss)
	[ -z "$m" ] || echo "gpu.sh: import of ${1##*/} on $(hostname) left $(echo "$m" | wc -l) outputs missing after try $try (first: $(echo "$m" | head -1))" >&2
done
if [ -n "$m" ] && ! { [ -f "$log" ] && grep -qE "$re" "$log"; }; then
	echo "gpu.sh: BUSY the import of ${1##*/} on $(hostname) is still incomplete after 3 tries ($(echo "$m" | wc -l) outputs missing); job given back, not run on a partial import" >&2
	exit 75
fi
[ -f "$log" ] && grep -qE "$re" "$log" || exit 0
rm -f "$cc" .godot/uid_cache.bin
echo "gpu.sh: PARSE ERROR importing ${1##*/} on $(hostname) (log $log); the run was not started:" >&2
'"$PARSE_REPORT"'
exit 3'
# RUN_WATCH (args: window seconds, log, regex, command...) runs the command with its stdout and stderr passed through as
# before and also copied to the log (~/gpu/run.<project>.log). For the first GPU_PARSE_WINDOW seconds (default 120, 0 = the
# whole run) it watches the log for RUN_ERR_RE, a script that failed to compile; on a match it prints the errors, kills the
# run's process group (timeout, xvfb-run, godot) and exits 3. A log past GPU_LOG_MAX_MB (200, 0 = no limit; "<window>:<mb>" in
# the first argument) ends the run at any time with 67. Runtime SCRIPT ERRORs are not matched: those runs finish.
RUN_WATCH='w=${1%:*} mb=200 log=$2 re=$3; [[ $1 != *:* ]] || mb=${1#*:}; shift 3
: >"$log"
setsid "$@" > >(tee -a "$log") 2> >(tee -a "$log" >&2) &
p=$!
while kill -0 "$p" 2>/dev/null; do
	if (( w == 0 || SECONDS < w )) && grep -qE "$re" "$log"; then
		sleep 1
		echo "gpu.sh: PARSE ERROR in the run on $(hostname) (log $log), stopped it:" >&2
		'"$PARSE_REPORT"'
		kill -TERM -- -"$p" 2>/dev/null; sleep 3; kill -KILL -- -"$p" 2>/dev/null
		exit 3
	fi
	if (( mb > 0 && $(stat -c %s "$log" 2>/dev/null || echo 0) > mb * 1048576 )); then
		echo "gpu.sh: this run printed more than $mb MB (GPU_LOG_MAX_MB, 0 = no limit), stopped it. It repeated: $(tail -c 2000 "$log" | tail -n 2 | head -n 1 | cut -c1-200)" >&2
		kill -TERM -- -"$p" 2>/dev/null; sleep 3; kill -KILL -- -"$p" 2>/dev/null
		wait; truncate -s "${mb}M" "$log"; exit 67
	fi
	(( w > 0 && SECONDS >= w )) && { (( mb > 0 )) || break; sleep 5; continue; }
	sleep 1
done
wait "$p"; rc=$?
wait
exit "$rc"'

# GPU_RELEASE=1 (run): bench a release export instead of the editor binary. Production ships --export-release, and a release build
# runs the client frame ~27% faster than the editor's debug build (FC, 32 players, 12.7 -> 9.2 ms), so frame times quoted for a
# shipped game must come from one. tools/gpu-release-export.sh (run on the box) exports the synced project once per content
# key (cached in ~/gpu/rel, newest 3 kept) behind a dispatcher main scene, because a release template refuses a scene path on
# its command line: the scene argument (res://*.tscn) is baked into the dispatcher, the sim host's --sim_server child gets the
# project's own main scene. Engine flags that need the editor (-d) are dropped; the rest (--headless, renderer flags) and the
# arguments after `--` go to the exported binary. Args: project xrun... -- drv... -- godot-args...
run_release() {
	local project=$1; shift
	local xrun=() drv=() args=() scene="" a
	while [[ $1 != -- ]]; do xrun+=("$1"); shift; done; shift
	while [[ $1 != -- ]]; do drv+=("$1"); shift; done; shift
	# Only the engine's own arguments (before the first `--`) carry the scene and the editor-only flags; everything after `--`
	# is the game's, passed through untouched, so `-- --probe-scene res://x.tscn` reaches the exported binary (2026-12-05: the
	# scene was stripped and the probe silently ran its default).
	local game_args=0
	for a in "$@"; do
		if (( game_args )); then args+=("$a"); continue; fi
		case $a in
			--) game_args=1; args+=("$a") ;;
			res://*.tscn) [[ -n $scene ]] || scene=$a ;;
			-d|--debug) echo "gpu.sh: --release ignores $a (editor-only)" >&2 ;;
			*) args+=("$a") ;;
		esac
	done
	[[ -n $scene ]] || { echo "gpu.sh: GPU_RELEASE=1 needs a res://...tscn scene argument" >&2; return 2; }
	"${SSHQ[@]}" "mkdir -p ~/gpu/rel-tools"
	rsync -az -e "$RSH" "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/gpu-release-export.sh" "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/gpu-release-presets.cfg" "$HOST:gpu/rel-tools/" || return
	local out tpl=()
	# GPU_RELEASE_TEMPLATE=<local Linux release template>: export with it instead of the box's official one (gs-ci
	# build-native-templates.sh's can compress images at runtime; check-native-compress.sh's probe tells them apart).
	if [[ -n ${GPU_RELEASE_TEMPLATE:-} ]]; then
		[[ -x $GPU_RELEASE_TEMPLATE ]] || { echo "gpu.sh: GPU_RELEASE_TEMPLATE $GPU_RELEASE_TEMPLATE is not an executable file" >&2; return 2; }
		local tname; tname=tpl-$(sha1sum < "$GPU_RELEASE_TEMPLATE" | cut -c1-12).x86_64
		rsync -az -e "$RSH" "$GPU_RELEASE_TEMPLATE" "$HOST:gpu/rel-tools/$tname" || return
		tpl=("$REMOTE_HOME/gpu/rel-tools/$tname")
	fi
	# One key for every project: the export cache in ~/gpu/rel is shared and pruned to the newest 3.
	out=$(remote_shared rel bash "$REMOTE_HOME/gpu/rel-tools/gpu-release-export.sh" "$project" "$scene" "${tpl[@]}" | tail -1) || return
	[[ -n $out ]] || return 1
	echo "gpu.sh: release export $out" >&2
	remote_locked bash -c "cd $(printf '%q' "$out") && exec timeout -k 15 ${GPU_TIMEOUT:-1800} $(printf '%q ' "${xrun[@]}" ./game.x86_64 "${drv[@]}" "${args[@]}")"
}

# GPU_XORG=1 (run): present through a real headless Xorg on the NVIDIA card (display :90, no monitor,
# tools/xorg-headless.conf) instead of Xvfb. Xvfb's framebuffer makes the NVIDIA Vulkan driver spin on
# sched_yield and copy every frame with XPutImage (~10 ms of a perf bench frame, 2026-11-11; __GL_YIELD/__GL_SYNC_TO_VBLANK
# knobs changed nothing, n=3); Xorg presents on the card (p50 57.4 -> 46.5 ms, n=3). Needs passwordless sudo on the box (gamedev has it); started once, as unit gpu-xorg.
# Manage it on the box: systemctl status gpu-xorg; sudo systemctl restart gpu-xorg (after editing ~/gpu/xorg-headless.conf); sudo systemctl stop gpu-xorg
# (the next GPU_XORG=1 run starts it again, clearing a failed unit first). Log: /tmp/xorg90.log.
ensure_xorg() {
	"${SSHQ[@]}" "systemctl is-active -q gpu-xorg" 2>/dev/null && return 0
	rsync -az -e "$RSH" "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/xorg-headless.conf" "$HOST:gpu/xorg-headless.conf" || return
	# The conf's BusID is staging02's card (02:00.0); a box with its NVIDIA card elsewhere (staging: 01:00.0) reads "No devices detected".
	local bus b d f
	bus=$("${SSHQ[@]}" "lspci -d 10de: | awk '/VGA|3D/{print \$1; exit}'")
	if IFS=':.' read -r b d f <<<"$bus" && [[ $b && $d && $f ]]; then
		"${SSHQ[@]}" "sed -i 's/^\tBusID .*/\tBusID \"$(printf 'PCI:%d:%d:%d' "0x$b" "0x$d" "0x$f")\"/' $REMOTE_HOME/gpu/xorg-headless.conf" || return
	fi
	"${SSHQ[@]}" "sudo -n systemctl reset-failed gpu-xorg 2>/dev/null; sudo -n systemd-run -q --unit=gpu-xorg /usr/bin/Xorg :90 -config $REMOTE_HOME/gpu/xorg-headless.conf -noreset -nolisten tcp -ac -novtswitch -sharevts -logfile /tmp/xorg90.log && sleep 4 && systemctl is-active -q gpu-xorg" || { echo "gpu.sh: could not start Xorg :90 on $BOX (see /tmp/xorg90.log there)" >&2; return 1; }
}

# Light exclusive jobs (2026-12-10, gpu-adaptive-admission-1; the cdp Chrome). They need the GPU to themselves, not the box:
# the headless suites use no GPU and the CPU headroom is adaptive admission's business. In adaptive mode 1 such a job takes
# ~/gpu/.gpu exclusively (a second light job refuses) and ~/gpu/.lock SHARED, as a suite does, instead of .gate + .lock
# exclusive, which zeroed every suite slot (staging02: 0/8 free at GPU 0%, one Chrome). It still refuses while a waiting
# exclusive job holds .gate or a running one holds .lock (a bake or frame timing needs the whole box), and real-time suites
# do not start beside it (REMOTE_SUITE). Modes 0 and log keep the old chain. Prints the remote flock prefix.
cdp_lock_chain() {
	if [[ $(adapt_mode) == 1 ]]; then
		echo 'flock -n ~/gpu/.gate true && flock -n -o ~/gpu/.gpu flock -n -s -o ~/gpu/.lock'
	else
		echo 'flock -n -o ~/gpu/.gate flock -n -o ~/gpu/.lock'
	fi
}

# Box reservation (2026-12-22, gpu-adaptive-admission-1): an exclusive job used to leave no mark on its box until its sync and
# import were done (~4 min), and then queued behind the suites let in meanwhile (up to 90 min each) with the GPU at 0%. In
# adaptive mode 1 excl reserves the box as soon as it is picked: a background loop keeps ~/gpu/.waiters/want.<id> fresh until
# the job ends or this process dies. No new suite starts on a reserved box (running ones finish), and heavy sends them to the
# others, ph first. reserve_state bounds it. GPU_RESERVE=0, GPU_ADAPTIVE=0 and =log turn it off.
RESERVE_PID= RESERVE_BOX= RESERVE_ID=
reserve_start() {
	[[ $(adapt_mode) == 1 && ${GPU_RESERVE:-1} != 0 ]] || return 0
	[[ $RESERVE_BOX == "$BOX" ]] && kill -0 "$RESERVE_PID" 2>/dev/null && return 0
	reserve_stop
	[[ -n $RESERVE_ID ]] || RESERVE_ID="${GPU_FAIR_T0:-$(date +%s)}.$(hostname -s)-$BASHPID"
	local parent=$BASHPID
	(
		set +eu; trap - EXIT ERR; trap '' PIPE; stop=; trap 'stop=1' TERM INT HUP
		# Inherited locks (heavy's slot) must not outlive the job through this loop.
		for f in /proc/$BASHPID/fd/*; do f=${f##*/}; [[ $f -gt 2 && $f -lt 255 ]] && eval "exec $f>&-"; done 2>/dev/null
		i=0
		while [[ -z $stop ]] && kill -0 "$parent" 2>/dev/null; do
			(( i++ % 30 == 0 )) && "${SSHQ[@]}" "${RESERVE_ENV:-} bash -c $(printf '%q' "$GUARD_FN"$'\n''reserve_put "$1"') _ $RESERVE_ID"
			sleep 2
		done
		"${SSHQ[@]}" "bash -c $(printf '%q' "$GUARD_FN"$'\n''reserve_drop "$1"') _ $RESERVE_ID"
	) </dev/null >/dev/null 2>&1 &
	RESERVE_PID=$! RESERVE_BOX=$BOX
	disown "$RESERVE_PID" 2>/dev/null || true
}
reserve_stop() {
	[[ -z $RESERVE_PID ]] || kill -TERM "$RESERVE_PID" 2>/dev/null || true
	RESERVE_PID= RESERVE_BOX=
}

# excl <function> [args]: pick_box, then run the function (which uses remote_locked). When
# the box did not free up within GPU_GATE_WAIT (default 300 s), the gate is released, and
# after GPU_GATE_BACKOFF (60 s) the box is picked again, since another may be free by then;
# GPU_GATE_YIELDS times (default 3), then it waits as long as it takes, as before. Only with
# a choice of boxes: with GPU_BOX set or one box in GPU_EXCL_BOXES it waits at once.
excl() {
	local tries=${GPU_GATE_YIELDS:-3} rc boxes plan=0 beside=0 EXCL_SCORE=0
	plan_on && plan=1
	# A run that shares the box (RUN_CLASS, run_class) reserves nothing and does not wait for the suites.
	[[ $plan == 1 && ${RUN_CLASS:-quiet} != quiet ]] && beside=1 EXCL_SCORE=2
	read -ra boxes <<< "${GPU_EXCL_BOXES:-staging staging02}"
	[[ -z ${GPU_BOX:-} && ${#boxes[@]} -gt 1 ]] || tries=0
	# Line position travels with the job: a requeue (rc 197) keeps its first-request time, so it is not sent to the back.
	local GPU_FAIR_T0=${GPU_FAIR_T0:-$(date +%s)}
	while :; do
		pick_box
		(( beside )) || reserve_start
		# Out of yields (or pinned to one box) the gate is still released every GPU_GATE_WAIT_LONG s (default 900; 0 = hold
		# it as long as it takes): one exclusive job waiting behind two hung suites held PH's 44 slots idle for an hour
		# (2026-12-01). A released gate is retaken after the backoff; the yield count does not go down for these.
		if (( tries > 0 )); then GATE_WAIT=${GPU_GATE_WAIT:-300}; else GATE_WAIT=${GPU_GATE_WAIT_LONG:-900}; fi
		# A planned wait holds no gate, so with nowhere else to go it just stays in line.
		(( plan && tries == 0 )) && GATE_WAIT=0
		rc=0; "$@" || rc=$?
		GATE_WAIT=0
		(( rc == 197 )) || { reserve_stop; return "$rc"; }
		(( tries > 0 )) && tries=$((tries - 1))
		if (( plan )); then
			echo "gpu.sh: $BOX_DESC cannot start this soon; looking at the boxes again" >&2
			sleep "${GPU_PLAN_BACKOFF:-5}"; continue
		fi
		echo "gpu.sh: $BOX_DESC stayed busy for ${GPU_GATE_WAIT:-300} s; letting its suites in and trying again in ${GPU_GATE_BACKOFF:-60} s" >&2
		sleep "${GPU_GATE_BACKOFF:-60}"
	done
}

# How long an exclusive job (a bake, a frame timing, exec) would queue on the current box
# (set_box): "<score> <suites running>", empty when it does not answer. The lock is a
# reader/writer pair: suites and shots hold ~/gpu/.lock shared, so an exclusive job waits out
# every one of them (a suite runs up to 90 minutes), while ~/gpu/.gate, which it takes first,
# only keeps new suites out. Score = suites running + 100 if another exclusive job is waiting
# or has reserved the box (reserve_start; our own does not count) + 1000 if one is running. box_excl_score 1 scores a light job (cdp_lock_chain): suites do not count there.
box_excl_score() {
	"${SSHQ[@]}" "bash -c $(printf '%q' 'cd ~/gpu 2>/dev/null || { echo "0 0"; exit 0; }
busy=0; sc=0
for n in $(seq 1 "$1"); do [ -e "suite.$n.lock" ] || continue; exec {f}>>"suite.$n.lock"; flock -n "$f" || busy=$((busy+1)); exec {f}>&-; done
exec 9>>.lock; flock -n -s 9 || sc=$((sc+1000))
# 2: a run beside the suites (excl). Only a running exclusive job keeps it out; the fewer jobs and frames here the better.
if [ "$2" = 2 ]; then
	for n in 1 2; do exec {f}>>"shot.$n.lock"; flock -n "$f" || sc=$((sc+10)); exec {f}>&-; done
	echo "$((sc+busy)) $busy"; exit 0
fi
if ! flock -n .gate true || [ -n "$(find .waiters -maxdepth 1 -name "want.*" ! -name "want.$3" -newermt "$4 seconds ago" 2>/dev/null)" ]; then sc=$((sc+100)); fi
# A light job (cdp, adaptive mode 1) shares the box with suites: they do not count, another light job does.
if [ "$2" = 1 ]; then exec 8>>.gpu; flock -n 8 || sc=$((sc+1000)); echo "$sc $busy"; exit 0; fi
echo "$((sc+busy)) $busy"') _ $SCAN_SLOTS ${1:-0} ${RESERVE_ID:--} ${GPU_RESERVE_FRESH_S:-180}" 2>/dev/null
}

# Picks the box an exclusive job (run, exec, browser-shot) queues on: GPU_BOX if set, else the
# one with the shortest wait among GPU_EXCL_BOXES (default: the laptop first, then the desktop),
# so a bake does not sit behind a long suite on one box while the other is idle. A tie keeps
# the earlier box, and a box that does not answer is skipped. Sets BOX via set_box; exits 2
# when none answers.
pick_box() {
	[[ -z ${GPU_BOX:-} ]] || return 0
	local b best= bestscore= score busy bestbusy=0 first=
	for b in ${GPU_EXCL_BOXES:-staging staging02}; do
		set_box "$b"
		read -r score busy < <(box_excl_score "${EXCL_SCORE:-0}") || true
		[[ -n ${score:-} ]] || continue
		[[ -n $first ]] || first=$b
		if [[ -z $bestscore ]] || (( score < bestscore )); then best=$b bestscore=$score bestbusy=$busy; fi
		(( score == 0 )) && break
		score=
	done
	[[ -n $best ]] || die "no GPU box answers (./gpu.sh status)"
	set_box "$best"
	if (( bestscore >= 1000 )); then echo "gpu.sh: $BOX_DESC is running an exclusive job; this one queues behind it" >&2
	elif [[ ${EXCL_SCORE:-0} == 2 ]]; then :
	elif (( bestscore >= 100 )); then echo "gpu.sh: $BOX_DESC has an exclusive job waiting; this one queues behind it" >&2
	elif (( bestscore > 0 )); then echo "gpu.sh: $BOX_DESC has $bestbusy suite(s)/shot(s) running; this job starts when they end" >&2; fi
	if [[ $best != "$first" ]]; then echo "gpu.sh: using $BOX_DESC ($first is busier)" >&2; fi
}

# The free memory a suite needs to start, on top of the box's reserve (slots, ceiling and reserve are per
# box, in set_box). Measured peaks are ~1.1 GB per suite (2026-11-08); heavy's 3.5 GB worst case on
# dev02 is what SUITE_MAX_GB still allows one suite to reach.
SUITE_MIN_GB="${GPU_SUITE_MIN_GB:-2}"

# Learned memory need (2026-11-15, laptop-oom-suites-1): the fixed SUITE_MIN_GB let a whole-repo `game.sh test` (3.8 GB
# peak) start beside the laptop's owner on 2 GB + reserve and get OOM-killed. What a job needs to start is what the same
# command peaked at in its last GPU_MEM_HISTORY (8) runs on any box (~/.fleet/gpu-stats.tsv, the `__GPU_STATS` rows),
# x1.25, in whole GB, never below SUITE_MIN_GB; a run that lost a process to the OOM killer counts as 1.6 x its peak
# (the peak is only how far it got). GPU_MEM_LEARN=0 turns it off (fixed SUITE_MIN_GB). Prints the GB.
learned_need_gb() { # <the job's "$*" as written to the stats file>
	local f=${GPU_STATS_FILE:-$HOME/.fleet/gpu-stats.tsv} mb
	[[ ${GPU_MEM_LEARN:-1} != 0 && -r $f ]] || { echo "$SUITE_MIN_GB"; return; }
	mb=$(awk -F'\t' -v key="$1" -v n="${GPU_MEM_HISTORY:-8}" '$5 == key {
			pk = 0; ok = 0
			if (match($4, /peak_mb=[0-9]+/)) pk = substr($4, RSTART + 8, RLENGTH - 8)
			if (match($4, /oom_kill=[0-9]+/)) ok = substr($4, RSTART + 9, RLENGTH - 9)
			if (ok > 0) pk = pk * 1.6
			v[++c] = pk
		} END { s = c > n ? c - n + 1 : 1; for (i = s; i <= c; i++) if (v[i] > m) m = v[i]; printf "%d", m * 1.25 }' "$f" 2>/dev/null)
	local gb=$(( (${mb:-0} + 1023) / 1024 ))
	(( gb < SUITE_MIN_GB )) && gb=$SUITE_MIN_GB
	echo "$gb"
}

# learned_est_s <the job's "$*">: how long it will hold a box, for the planned start of a waiting GPU job (plan_fits): the longest
# of its last GPU_MEM_HISTORY runs plus a tenth, and a minute for the copy and import. 300 when it has never run.
learned_est_s() {
	local f=${GPU_STATS_FILE:-$HOME/.fleet/gpu-stats.tsv} s=
	[[ ! -r $f ]] || s=$(awk -F'\t' -v key="$1" -v n="${GPU_MEM_HISTORY:-8}" '$5 == key && match($4, /wall_s=[0-9]+/) { v[++c] = substr($4, RSTART + 7, RLENGTH - 7) + 0 }
		END { for (i = (c > n ? c - n + 1 : 1); i <= c; i++) if (v[i] > m) m = v[i]; if (c) printf "%d", m * 1.1 + 60 }' "$f" 2>/dev/null)
	echo "${s:-300}"
}

# learned_limit_s <key>: the time limit of a job whose caller set none: 5 times its longest recorded run (3 runs or more), at
# least 1800 s and at most 5400, the limit without records. A hung suite held a seat, and an exclusive job, for 90 minutes.
learned_limit_s() {
	local f=${GPU_STATS_FILE:-$HOME/.fleet/gpu-stats.tsv} s=
	[[ ! -r $f ]] || s=$(awk -F'\t' -v key="$1" '$5 == key && match($4, /wall_s=[0-9]+/) { v = substr($4, RSTART + 7, RLENGTH - 7) * 5; c++; if (v > m) m = v }
		END { if (c >= 3) printf "%d", (m < 1800 ? 1800 : m > 5400 ? 5400 : m) }' "$f" 2>/dev/null)
	echo "${s:-5400}"
}

# A person at the machine: a local, active login that owns a seat (a graphical or console
# session). Our own ssh logins are Remote=yes, and the systemd "manager" session an ssh
# login leaves behind is Remote=no but Class=manager with no seat; neither counts. Without
# the Seat test, any Remote=no user session of ours (su, machinectl, a cron-style scope)
# would lock the desktop out for good. Prints "BUSY ..." and returns 0 when somebody is there.
read -r -d '' GUARD_FN <<'EOF' || true
# Fair queue (2026-12-03). ~/gpu/.waiters holds one file per waiter, so the box needs no daemon and dead waiters expire:
#   suite.<who>          a suite offer that found the gate or the lock taken; touched on every try, removed when it starts.
#   excl.<epoch>.<pid>   an exclusive job (bake, frame timing, exec) in line; kept fresh by a toucher while its ssh lives.
# An exclusive job waits (fair_excl) until it is first in line (oldest epoch) and, unless it has waited GPU_EXCL_DEFER_MAX_S
# (default 600), until no suite offer has waited in the last GPU_WAITER_FRESH_S (180): a stream of exclusive jobs can no
# longer keep the gate shut for the suites queued behind it. fair_pos prints a line per exclusive job: position, age.
fair_dir() { local d=$HOME/gpu/.waiters; mkdir -p "$d" 2>/dev/null; echo "$d"; }
# The offer's "since HH:MM:SS" changes on every retry and is left out; the checksum keeps commands apart past the cut.
fair_name() { local w=${2/ since [0-9][0-9]:[0-9][0-9]:[0-9][0-9]/}; printf '%s.%s.%s' "$1" "$(printf '%s' "$w" | tr -c 'A-Za-z0-9._-' _ | cut -c1-80)" "$(printf '%s' "$w" | cksum | cut -d' ' -f1)"; }
# The third argument says which rule other than load refused it (copies, realtime); gpu_starve.sh reads it.
fair_mark() { local d; d=$(fair_dir); echo "${3:-}" 2>/dev/null > "$d/$(fair_name "$1" "$2")" || true; }
fair_clear() { local d; d=$(fair_dir); rm -f "$d/$(fair_name "$1" "$2")" 2>/dev/null || true; }
fair_live_excl() { find "$1" -maxdepth 1 -name 'excl.*' -mmin -2 -printf '%f\n' 2>/dev/null | sort -t. -k2,2n -k3,3n; }
fair_suites() { find "$1" -maxdepth 1 -name 'suite.*' -newermt "${GPU_WAITER_FRESH_S:-180} seconds ago" 2>/dev/null | wc -l; }
# Reservation: want.<id> files, kept fresh by the exclusive jobs that picked this box (reserve_start). reserve_state prints
#   none   no live reservation, or GPU_RESERVE=0
#   hold   reserved: no new suite starts, and fair_excl does not wait for suite offers
#   open   reserved for GPU_RESERVE_MAX_S (6000: a 90 min suite can drain) without a gap: suites get a turn of
#          GPU_RESERVE_SUITE_WIN_S (1200), counted from the first one that asks (argument "suite"), then hold starts again.
# The clock (reserve.start) belongs to the box, not the job, so a stream of exclusive jobs cannot shut suites out.
reserve_live() { find "$(fair_dir)" -maxdepth 1 -name 'want.*' -newermt "${GPU_RESERVE_FRESH_S:-180} seconds ago" 2>/dev/null | wc -l; }
reserve_set() { echo "$2" > "$HOME/gpu/$1.$BASHPID" && mv -f "$HOME/gpu/$1.$BASHPID" "$HOME/gpu/$1"; }
reserve_get() { local v; v=$(cat "$HOME/gpu/$1" 2>/dev/null); case $v in ''|*[!0-9]*) v=0 ;; esac; echo "$v"; }
reserve_put() {
	local d; d=$(fair_dir)
	( flock -w 5 7
	if [ -z "$(find "$HOME/gpu/reserve.seen" -newermt "${GPU_RESERVE_FRESH_S:-180} seconds ago" 2>/dev/null)" ]; then
		reserve_set reserve.start "$(date +%s)"; rm -f "$HOME/gpu/reserve.open"
	fi
	touch "$HOME/gpu/reserve.seen" "$d/want.$1" ) 7>>"$HOME/gpu/reserve.lock"
}
reserve_drop() { local d; d=$(fair_dir); rm -f "$d/want.$1"; }
reserve_state() {
	{ [ "${GPU_RESERVE:-1}" != 0 ] && [ "$(reserve_live)" != 0 ]; } || { echo none; return 0; }
	( flock -w 5 7
	now=$(date +%s); start=$(reserve_get reserve.start); open=$(reserve_get reserve.open)
	if [ $((now - start)) -lt "${GPU_RESERVE_MAX_S:-6000}" ]; then echo hold; exit 0; fi
	if [ "$open" = 0 ]; then [ "${1:-}" != suite ] || reserve_set reserve.open "$now"; echo open; exit 0; fi
	if [ $((now - open)) -lt "${GPU_RESERVE_SUITE_WIN_S:-1200}" ]; then echo open; exit 0; fi
	reserve_set reserve.start "$now"; rm -f "$HOME/gpu/reserve.open"; echo hold ) 7>>"$HOME/gpu/reserve.lock"
}
# fair_holders: who holds the box now. Suites name themselves in suite.<n>.who; an exclusive job is found through the
# process that has ~/gpu/.gate or ~/gpu/.lock open (its command line, cut to 120 characters).
fair_holders() {
	local f w p fd t seen=' '
	for f in "$HOME"/gpu/suite.*.who; do
		[ -s "$f" ] && echo "  suite slot $(basename "${f#*/suite.}" .who): $(head -c 120 "$f" | tr '\n' ' ')"
	done
	for p in /proc/[0-9]*; do
		for fd in "$p"/fd/*; do
			t=$(readlink "$fd" 2>/dev/null) || continue
			case $t in "$HOME/gpu/.gate"|"$HOME/gpu/.lock") ;; *) continue ;; esac
			case $seen in *" ${p#/proc/} "*) break ;; esac
			seen="$seen${p#/proc/} "
			echo "  pid ${p#/proc/} holds ${t##*/}: $(tr '\0' ' ' < "$p/cmdline" 2>/dev/null | head -c 120)"
			break
		done
	done
}
fair_excl() {
	local d me t0 now ahead seen f w st go cap=${GPU_EXCL_DEFER_MAX_S:-600} top=$BASHPID pos said=
	d=$(fair_dir); now=$(date +%s); t0=${GPU_FAIR_T0:-$now}; me=excl.$t0.$BASHPID
	find "$d" -mindepth 1 -maxdepth 1 -mmin +30 -delete 2>/dev/null
	: > "$d/$me"
	( i=0; while kill -0 "$top" 2>/dev/null; do [ $((i % 10)) = 0 ] && touch "$d/$me" 2>/dev/null; i=$((i + 1)); sleep 2; done; rm -f "$d/$me" ) </dev/null >/dev/null 2>&1 &
	while :; do
		now=$(date +%s)
		# in line ahead of me: older requests, and any job that already left the line (it holds or is taking the gate)
		ahead=0; seen=0
		for f in $(fair_live_excl "$d"); do
			if [ "$f" = "$me" ]; then seen=1; continue; fi
			if [ "$seen" = 0 ] || grep -q '^running' "$d/$f" 2>/dev/null; then ahead=$((ahead + 1)); fi
		done
		w=$(fair_suites "$d")
		pos=$((ahead + 1)); printf 'pos=%s suites_waiting=%s\n' "$pos" "$w" > "$d/$me"
		# Suite offers hold the job back until the cap, not at all on a reserved box, and for the whole of the suites' turn.
		if [ "$w" = 0 ]; then st=none go=1; else
			st=$(reserve_state suite); go=0
			case $st in hold) go=1 ;; open) ;; *) [ $((now - t0)) -lt "$cap" ] || go=1 ;; esac
		fi
		if [ "$ahead" = 0 ] && [ "$go" = 1 ]; then echo running > "$d/$me"; break; fi
		if [ "$ahead" != 0 ]; then
			[ "$said" = "p$pos" ] || { echo "gpu.sh: exclusive queue position $pos on $(hostname)" >&2; fair_holders >&2; }; said=p$pos
		else
			[ "$said" = s ] || { echo "gpu.sh: $w suite offer(s) are waiting; letting them in first (up to $cap s)" >&2; fair_holders >&2; }; said=s
		fi
		sleep "${GPU_FAIR_POLL_S:-5}"
	done
}
# Planned start (2026-12-22, GPU_PLAN=1 from plan_on). An exclusive job used to shut the gate and then wait for every suite,
# import and frame on the box: staging and staging02 stood at 0% GPU with no suite for the length of an 800 s import. Now it
# shuts nothing while it waits. Every shared job leaves its expected end in ~/gpu/.running/<pid>; the exclusive job first in
# line writes the latest of those to ~/gpu/plan, and a new shared job starts only if it is expected to be done by then
# (plan_fits). So the box stays busy with work that fits, and gate and lock are taken together in the moment both are free.
plan_dir() { mkdir -p "$HOME/gpu/.running" 2>/dev/null; echo "$HOME/gpu/.running"; }
plan_note() { local n; n=$(date +%s); echo "$n $((n + $1))" 2>/dev/null > "$(plan_dir)/$$" || true; }
plan_unnote() { rm -f "$HOME/gpu/.running/$$"; }
# When the running shared jobs should be done. One past its estimate gets half its age again (1 to 15 min). A holder without a
# record (a tunnel, blender) counts as 5 min.
plan_end() {
	local f p s e r t=0 now q; now=$(date +%s)
	for f in "$(plan_dir)"/*; do
		[ -e "$f" ] || continue
		p=${f##*/}; kill -0 "$p" 2>/dev/null || { rm -f "$f"; continue; }
		s= e=; read -r s e 2>/dev/null < "$f"; [ -n "$e" ] || continue
		if [ "$e" -le "$now" ]; then
			r=$(((now - s) / 2)); [ "$r" -ge 60 ] || r=60; [ "$r" -le 900 ] || r=900; e=$((now + r))
		fi
		[ "$e" -le "$t" ] || t=$e
	done
	[ "$t" != 0 ] || t=$((now + 300))
	# After an exclusive job the waiting suites get five minutes before the next one.
	q=$(($(reserve_get quiet.end) + 300))
	if [ "$q" -gt "$t" ] && [ "$(fair_suites "$(fair_dir)")" != 0 ]; then t=$q; fi
	echo "$t"
}
# plan_due: when the oldest waiting exclusive job has waited GPU_PLAN_MAX_S (900; 0 = no deadline); nothing when none waits. The
# plan alone is no promise: every overrun moves it, the room that opens lets new work in, and that overruns too. A benchmark
# pinned to staging02 stood first in line "starting in 460 s" for two hours (2026-12-23). The deadline comes from the ticket
# (its first request), so it never moves, and it also covers jobs already in line under an older copy of this script.
plan_due() {
	local d f t
	[ "${GPU_PLAN_MAX_S:-900}" -gt 0 ] || return 0
	d=$(fair_dir)
	for f in $(fair_live_excl "$d"); do
		grep -q '^running' "$d/$f" 2>/dev/null && continue
		kill -0 "${f##*.}" 2>/dev/null || continue
		t=${f#excl.}; echo $((${t%%.*} + ${GPU_PLAN_MAX_S:-900})); return 0
	done
}
plan_late() { local due; due=$(plan_due); [ -n "$due" ] && [ "$(date +%s)" -ge "$due" ]; }
# plan_turn <seconds> <longest>: the first minute after an exclusive job, for shared jobs up to that long.
plan_turn() { [ "$1" -le "$2" ] && [ $(($(date +%s) - $(reserve_get quiet.end))) -lt 60 ]; }
# plan_fits <seconds>: may a shared job of this length start? Always without a waiting exclusive job. Otherwise it must be done by
# the planned start (refreshed every 10 s) and by the deadline (plan_due). Past the deadline only what cannot delay the
# waiting job starts: work that ends before a job from before the deadline is expected to, and while such a job overruns, work
# up to half its age (2 to 15 min, the guess plan_end makes too; 2026-12-23: a flat 2 min kept staging02 at one job for 14
# minutes beside a probe 834 s past its estimate). Jobs started later never make room, so the wait ends with the last job that ran at the deadline.
# Suites get a turn after an exclusive job: up to 30 min long, GPU_PLAN_TURN_S (300) when the next one is past its deadline.
plan_fits() {
	local now due plan= lim f s e over=0 turn=1800
	[ "${GPU_PLAN:-0}" = 1 ] || return 0
	now=$(date +%s); due=$(plan_due)
	[ -z "$(find "$HOME/gpu/plan" -newermt '60 seconds ago' 2>/dev/null)" ] || plan=$(reserve_get plan)
	[ -n "$due$plan" ] || return 0
	lim=$plan
	if [ -n "$due" ]; then
		lim=$due
		for f in "$(plan_dir)"/*; do
			s= e=; read -r s e 2>/dev/null < "$f"; [ -n "$e" ] && [ "$s" -le "$due" ] && kill -0 "${f##*/}" 2>/dev/null || continue
			if [ "$e" -le "$now" ]; then
				e=$(((now - s) / 2)); [ "$e" -ge 120 ] || e=120; [ "$e" -le 900 ] || e=900
				[ "$e" -le "$over" ] || over=$e
				continue
			fi
			[ "$e" -le "$lim" ] || lim=$e
		done
		if [ -n "$plan" ] && [ "$plan" -lt "$lim" ]; then lim=$plan; fi
		if [ "$now" -ge "$due" ]; then
			turn=${GPU_PLAN_TURN_S:-300}
			if [ "$1" -le "$over" ]; then return 0; fi
		fi
	fi
	[ $((now + $1)) -gt "$lim" ] || return 0
	plan_turn "$1" "$turn"
}
# plan_excl cmd...: run it with the box to itself. Exits 197 after GPU_PLAN_WAIT_S (0 = never) when it is not first in line or
# its start is still that far off, so excl can look at the other box.
plan_excl() {
	local d me t0 from now ahead seen f w q t=0 last=0 top=$BASHPID cap=${GPU_PLAN_WAIT_S:-0} par pos=0 said= rc=0
	d=$(fair_dir); from=$(date +%s); t0=${GPU_FAIR_T0:-$from}; me=excl.$t0.$BASHPID; par=$(ps -o ppid= -p "$top")
	find "$d" -mindepth 1 -maxdepth 1 -mmin +30 -delete 2>/dev/null
	: > "$d/$me"
	( i=0; while kill -0 "$top" 2>/dev/null; do [ $((i % 10)) = 0 ] && touch -c "$d/$me" 2>/dev/null; i=$((i + 1)); sleep 2; done; rm -f "$d/$me" ) </dev/null >/dev/null 2>&1 &
	while :; do
		now=$(date +%s)
		# The ssh went away: nobody waits for this job any more.
		if [ "$(ps -o ppid= -p "$top")" != "$par" ]; then rm -f "$d/$me"; [ "$pos" != 1 ] || rm -f "$HOME/gpu/plan"; exit 75; fi
		ahead=0; seen=0
		for f in $(fair_live_excl "$d"); do
			if [ "$f" = "$me" ]; then seen=1; continue; fi
			kill -0 "${f##*.}" 2>/dev/null || { rm -f "$d/$f"; continue; }
			if [ "$seen" = 0 ] || grep -q '^running' "$d/$f" 2>/dev/null; then ahead=$((ahead + 1)); fi
		done
		w=$(fair_suites "$d"); pos=$((ahead + 1))
		if [ "$ahead" = 0 ]; then
			q=$(reserve_get quiet.end)
			if [ "$w" = 0 ] || [ $((now - q)) -ge 45 ]; then
				exec 9>>"$HOME/gpu/.lock" 8>>"$HOME/gpu/.gate"
				flock -n -x 9 && flock -w 2 8 && break
				exec 9>&- 8>&-
			fi
			if [ $((now - last)) -ge 10 ]; then t=$(plan_end); reserve_set plan "$t"; last=$now; fi
			echo "pos=1 suites_waiting=$w starts_in=$((t - now))s" > "$d/$me"
			[ "$said" = 1 ] || echo "gpu.sh: first in line on $(hostname); starts in about $((t - now)) s, suites that fit before that still run" >&2
		else
			echo "pos=$pos suites_waiting=$w" > "$d/$me"
			[ "$said" = "$pos" ] || { echo "gpu.sh: exclusive queue position $pos on $(hostname)" >&2; fair_holders >&2; }
		fi
		said=$pos
		if [ "$cap" -gt 0 ] && [ $((now - from)) -ge "$cap" ] && { [ "$ahead" != 0 ] || { [ $((t - now)) -gt "$cap" ] && ! plan_late; }; }; then
			rm -f "$d/$me"; [ "$ahead" != 0 ] || rm -f "$HOME/gpu/plan"; exit 197
		fi
		sleep "${GPU_FAIR_POLL_S:-2}"
	done
	echo running > "$d/$me"; rm -f "$HOME/gpu/plan"
	"$@" 8>&- 9>&- || rc=$?
	reserve_set quiet.end "$(date +%s)"; rm -f "$d/$me"
	exit "$rc"
}
# plan_shared <seconds> <key> <prep|cpu|light> cmd...: run it beside the suites. One at a time per key; light takes a shot slot.
# It waits up to 3 min for a start that fits the plan, then goes unless an exclusive job is past its deadline (plan_due): then it
# waits for that job, and after GPU_PLAN_MAX_S takes the suites' turn whatever its length. It never holds ~/gpu/.lock while it waits for something else.
plan_shared() {
	local est=$1 key=$2 class=$3 n=0 k cap=${GPU_PLAN_WAIT_S:-0} avail rc=0 got=; shift 3
	local wo=(); [ "$cap" -gt 0 ] && wo=(-w "$cap")
	exec 7>>"$HOME/gpu/prep.$key.lock"; flock "${wo[@]}" 7 || exit 197
	while [ "$class" = light ] && [ -z "$got" ]; do
		for k in 1 2; do exec 6>>"$HOME/gpu/shot.$k.lock"; if flock -n 6; then got=$k; break; fi; exec 6>&-; done
		[ -n "$got" ] && break
		[ "$cap" = 0 ] || [ "$n" -lt "$cap" ] || exit 197
		sleep 2; n=$((n + 2))
	done
	n=0
	while :; do
		avail=$(awk '/MemAvailable/ {print int($2/1048576)}' /proc/meminfo)
		if [ "${avail:-9}" -ge "${GPU_BESIDE_MIN_GB:-3}" ]; then
			plan_fits "$est" && break
			[ "$n" -ge "${GPU_PLAN_PREP_S:-180}" ] && ! plan_late && break
			[ "$n" -ge "${GPU_PLAN_MAX_S:-900}" ] && plan_turn 0 0 && break
		fi
		[ "$cap" = 0 ] || [ "$n" -lt "$cap" ] || exit 197
		sleep 3; n=$((n + 3))
	done
	exec 9>>"$HOME/gpu/.lock"; flock "${wo[@]}" -s 9 || exit 197
	plan_note "$est"; trap plan_unnote EXIT
	"$@" 6>&- 7>&- 9>&- || rc=$?
	exit "$rc"
}
# share_park / share_take <seconds> <who>: a suite's side of the same rule. It gives the box's lock up while dev02 stages its tree,
# while it waits for an import lock, and between import and run, and takes it for one process with a time limit at a time. It
# used to hold it from the offer on: a suite whose upload took 18 min kept a benchmark waiting past its deadline (staging02,
# 2026-12-23). It keeps its slot and workspace. Parked, it waits for a start that fits the plan (marked as a waiting suite, so
# it gets the suites' turn); after GPU_PLAN_MAX_S it takes that turn whatever its length. GPU_PLAN=0: held throughout.
share_park() { job_unnote; [ "${GPU_PLAN:-0}" = 1 ] || return 0; exec 9>&-; plan_unnote; }
# The third argument (2026-12-23, adaptive mode 1) makes it the place where the box's load decides (gate_take): a job passes it
# right before each process it starts. The offer used to be that place, but between offer and start lie an upload and the import
# locks: on ph 43 of 61 admitted jobs were only waiting, and with every seat taken the box stood at 45% CPU. A seat is now
# just a place to wait. After GPU_RUN_WAIT_S (3600, 0 = never) without room it returns 75 and the caller gives the job back.
share_take() { # <seconds> <who> [import|run] [need_gb] [limit_s]
	local gate=0 r=0 t0 now said= st= ns since=0 last=0 why
	if [ "${GPU_ADAPT_MODE:-0}" = 1 ] && [ -n "${3:-}" ]; then gate=1; [ "$3" != run ] || r=${rt:-0}; fi
	[ "${GPU_PLAN:-0}" = 1 ] || [ "$gate" = 1 ] || return 0
	t0=$(date +%s)
	while :; do
		now=$(date +%s); why="a GPU job there" ns=wait gate_why= gate_room=
		if [ "${GPU_PLAN:-0}" != 1 ]; then
			gate_take "$3" "${4:-2}" "${5:-0}" && { plan_note "$1"; break; }
		elif flock -n "$HOME/gpu/.gate" true && { plan_fits "$1" || { [ $((now - t0)) -ge "${GPU_PLAN_MAX_S:-900}" ] && plan_turn 0 0; }; }; then
			exec 9>>"$HOME/gpu/.lock"
			if flock -n -s 9 && { [ "$gate" = 0 ] || gate_take "$3" "${4:-2}" "${5:-0}"; }; then plan_note "$1"; fair_clear suite "$2"; break; fi
			exec 9>&-
		fi
		if [ -n "$gate_why" ]; then why=$gate_why; [ -z "$gate_room" ] || ns=room; else fair_mark suite "$2"; fi
		if [ "$gate" = 1 ]; then
			[ "$ns" = "$st" ] || { st=$ns since=$now; job_note "$st" "$since" "$r" "${4:-2}" 0; }
			if [ $((now - last)) -ge 60 ]; then last=$now; adapt_log "gate-$3" "refuse - - - ${why// /_}" "$(jobs_active)" "${project:-}"; fi
			if [ "${GPU_RUN_WAIT_S:-3600}" != 0 ] && [ $((now - t0)) -ge "${GPU_RUN_WAIT_S:-3600}" ]; then
				job_unnote; fair_clear suite "$2"
				echo "gpu.sh: BUSY no room on $(hostname) for the $3 after $((now - t0)) s ($why); job given back" >&2; return 75
			fi
		fi
		[ -n "$said" ] || echo "gpu.sh: staged on $(hostname); waiting for $why before the next ~$1 s" >&2; said=1
		sleep "${GPU_FAIR_POLL_S:-3}"
	done
	[ -z "$said" ] || echo "gpu.sh: goes on after $(($(date +%s) - t0)) s" >&2
}
# ~/gpu/.jobs/<pid>: "<run|room|wait> <since> <real-time 0|1> <need_gb> <hard end, 0 = none>", one per suite that runs or waits at
# the gate: room = for CPU or memory, wait = for a GPU job or a real-time suite. gpu_heal.sh ends a job past its hard end.
job_note() { mkdir -p "$HOME/gpu/.jobs"; echo "$*" > "$HOME/gpu/.jobs/.$$" && mv -f "$HOME/gpu/.jobs/.$$" "$HOME/gpu/.jobs/$$"; } 2>/dev/null
job_unnote() { rm -f "$HOME/gpu/.jobs/$$"; }
# jobs_live: "<pid> <record>" of every other live job.
jobs_live() {
	local f p l
	for f in "$HOME"/gpu/.jobs/*; do
		[ -e "$f" ] || continue
		p=${f##*/}; kill -0 "$p" 2>/dev/null || { rm -f "$f"; continue; }
		l=; read -r l 2>/dev/null < "$f"; [ "$p" = "$$" ] || [ -z "$l" ] || echo "$p $l"
	done
}
# jobs_active: how many other jobs really run (.jobs, and .running for captures and older copies of this script).
jobs_active() {
	local f p
	{ jobs_live | awk '$2 == "run" {print $1}'
	  for f in "$HOME"/gpu/.running/*; do p=${f##*/}; [ "$p" = "$$" ] || ! kill -0 "$p" 2>/dev/null || echo "$p"; done
	} | sort -u | grep -c .
}
# jobs_short <seconds>: does a staged job wait that long for CPU or memory? Then another offer would only wait behind it.
# A job that waits for memory (available RAM below its need + the reserve) holds the offers only for GPU_ROOM_MEM_HOLD_S (600):
# staging has 15 GB and one 5 GB import waiting there refused every 2 GB suite for 15 minutes while its CPU sat at 30%
# (2026-12-24); small suites that fit pass, and past that age they hold again so the big job gets its drain.
jobs_short() {
	local av=${GPU_FAKE_AVAIL_GB:-$(awk '/MemAvailable/ {print int($2/1048576)}' /proc/meminfo)} k v
	# hard: a waiter past the hold. soft: a CPU-bound waiter younger than the hold; it holds the offers only while the measured
	# CPU has no room (adapt_check refuses). With room the offers pass, so the box does not sawtooth at 60% while suites wait
	# (ph, 2026-12-24); past the hold it holds again so a big job gets its drain. Memory-bound young waiters hold nothing.
	k=$(jobs_live | awk -v n="$(date +%s)" -v s="$1" -v av="${av:-0}" -v res="${reserve:-4}" -v hold="${GPU_ROOM_MEM_HOLD_S:-600}" \
		'$2 == "room" && n - $3 >= s { if (n - $3 >= hold) h = 1; else if (av + 0 >= $5 + res) c = 1 } END {print (h ? "hard" : c ? "soft" : "none")}')
	case $k in
		hard) return 0 ;;
		soft) v=$(adapt_check "${cost:-1}" 1) || return 0
			case $v in refuse*) return 0 ;; esac ;;
	esac
	return 1
}
jobs_rt() { jobs_live | awk '$4 == 1 {if ($2 == "run") r = 1; else w = 1} END {print (r ? "run" : w ? "wait" : "")}'; }
# gate_take <import|run> <need_gb> <limit_s>: starts the process if the box has room now, else says why in $gate_why ($gate_room=1:
# CPU or memory). Check and start are one step under adapt.lock. Memory is what is free less what jobs of the last two
# minutes have yet to take (their need, fading), against the reserve plus this job's own need. A real-time suite starts below
# rt_busy running jobs; others stop there while one runs, and one below while one waits, or it would never get its turn.
gate_take() {
	local kind=$1 need=$2 limit=$3 now av act fade avail res=${reserve:-4} rs me=0
	now=$(date +%s); gate_why= gate_room=
	[ "$kind" != run ] || me=${rt:-0}
	exec 5>>"$HOME/gpu/adapt.lock"
	flock -w 20 5 || { exec 5>&-; gate_why="the admission lock"; return 1; }
	act=$(jobs_active)
	if av=$(adapt_check "${cost:-1}" 1); then
		case $av in refuse*) gate_why="CPU room (${av#refuse })" gate_room=1 ;; esac
	elif [ "$act" -ge "${slots:-1}" ]; then gate_why="one of $act jobs to end (no load sample)" gate_room=1; fi
	if [ -z "$gate_why" ]; then
		fade=$(jobs_live | awk -v n="$now" '$2 == "run" && n - $3 < 120 {s += $5 * (1 - (n - $3) / 120)} END {printf "%d", s + 0.99}')
		avail=${GPU_FAKE_AVAIL_GB:-$(awk '/MemAvailable/ {print int($2/1048576)}' /proc/meminfo)}
		[ $((avail - fade)) -ge $((res + need)) ] || gate_why="memory ($avail GB free, $fade of it for jobs just started; needs $need + $res)" gate_room=1
	fi
	if [ -z "$gate_why" ]; then
		if [ "$me" = 1 ]; then
			[ "$act" -lt "${rt_busy:-3}" ] || gate_why="fewer than ${rt_busy:-3} jobs beside a real-time suite ($act run)"
			[ -n "$gate_why" ] || flock -n "$HOME/gpu/.gpu" true || gate_why="a light GPU job (Chrome)"
		elif rs=$(jobs_rt); [ -n "$rs" ] && [ "$act" -ge $((${rt_busy:-3} - ($([ "$rs" = wait ] && echo 1 || echo 0)))) ]; then
			gate_why="a real-time suite ($act jobs run)"
		fi
	fi
	if [ -z "$gate_why" ]; then
		adapt_started; job_note run "$now" "$me" "$need" "$([ "$limit" = 0 ] && echo 0 || echo $((now + limit)))"
		adapt_log "gate-$kind" "$av" "$act" "${project:-}"
	fi
	exec 5>&-
	[ -z "$gate_why" ]
}
# cap_dir <mb> <file or dir> <command...>: once a log there passes that size (0 = no limit) it runs the command with a message as
# its last argument (the command ends the job) and cuts the file back. Runs until killed. A script error in a loop wrote
# 38.7 GB of log on 2026-12-22.
cap_dir() {
	local mb=$1 d=$2 f; shift 2
	[ "$mb" != 0 ] || return 0
	while sleep "${GPU_LOG_POLL_S:-10}"; do
		f=$(find "$d" -type f -size +"$mb"M -print -quit 2>/dev/null); [ -n "$f" ] || continue
		"$@" "this job wrote more than $mb MB to ${f##*/} (GPU_LOG_MAX_MB, 0 = no limit); ended"
		truncate -s "$mb"M "$f"; return 0
	done
}
# fair_pos: one line per live exclusive ticket (position, age, state) and the suite offers waiting.
fair_pos() {
	local d n i=0 now t f
	d=$(fair_dir); now=$(date +%s)
	for f in $(fair_live_excl "$d"); do
		i=$((i + 1)); t=${f#excl.}; t=${t%%.*}
		echo "exclusive #$i waiting $((now - t)) s ($(tr '\n' ' ' < "$d/$f"))"
	done
	if [ "${GPU_PLAN:-0}" = 1 ]; then
		plan_fits 86400 || echo "planned: the next exclusive job starts in ~$(($(reserve_get plan) - now)) s; suites that fit before that still start$(plan_late && echo " (past its deadline: only work that cannot delay it)")"
		f=none
	else f=$(reserve_state); fi
	[ "$f" = none ] || echo "reserved by $(reserve_live) exclusive job(s) for $((now - $(reserve_get reserve.start))) s: $f"
	n=$(fair_suites "$d")
	echo "suite offers waiting: $n; exclusive jobs in line: $i; est. wait for a new exclusive job: ~$(( i * ${GPU_EXCL_EST_S:-600} )) s"
}
person_here() {
	local s p
	for s in $(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1}'); do
		p=$(loginctl show-session "$s" -p Remote -p Active -p Class -p Seat -p IdleHint -p IdleSinceHint 2>/dev/null)
		# idle for 2 hours or more (a console left on a stats screen) is nobody at the desk
		if grep -qx IdleHint=yes <<<"$p"; then
			local since; since=$(sed -n 's/^IdleSinceHint=//p' <<<"$p")
			[[ $since =~ ^[0-9]+$ && $since -gt 0 && $(( $(date +%s) - since / 1000000 )) -ge 7200 ]] && continue
		fi
		if grep -qx Remote=no <<<"$p" && grep -qx Active=yes <<<"$p" && grep -qx Class=user <<<"$p" && grep -q '^Seat=.' <<<"$p"; then
			echo "BUSY somebody is using it"; return 0
		fi
	done
	return 1
}
# prune_stale DAYS APPLY: run in ~/gpu. Removes (APPLY=1) or lists (APPLY=0) the per-worktree
# copies ws/<id> and shot/<project> whose last use (the directory's own mtime, which a stage
# touches; rsync -a never moves it) is older than DAYS days. A copy whose lock is held (a
# running suite or shot) is skipped. Each copy's own lock is held only while it is checked again
# and renamed to <kind>/.gone.<id>.<pid> (one rename, instant), never during the du or the rm -rf
# of a 30k-file workspace on a loaded disk, which once took minutes with the lock held
# (2026-11-27). A job that starts on that id afterwards finds no directory and stages afresh, as
# after a removal. A missing lock file is created first, so the rename is never unlocked. .gone.*
# left by a killed prune (its pid gone) are removed on the next run. Never touches sib/ or suite/.
prune_stale() {
	local days=$1 apply=$2 kind d id lk sz gone f
	[[ $days =~ ^[0-9]+$ ]] || return 0
	for kind in ws shot; do
		for gone in "$HOME"/gpu/$kind/.gone.*; do
			[ -d "$gone" ] && [ ! -L "$gone" ] || continue
			kill -0 "${gone##*.}" 2>/dev/null || { [ "$apply" = 1 ] && rm -rf "$gone"; }
		done
		for d in "$HOME"/gpu/$kind/*/; do
			d=${d%/}; [ -d "$d" ] && [ ! -L "$d" ] || continue
			id=${d##*/}
			[ -n "$(find "$d" -maxdepth 0 -mtime "-$days" 2>/dev/null)" ] && continue
			if [ $kind = ws ]; then lk=$HOME/gpu/suite/$id.lock; else lk=$HOME/gpu/shot/$id.lock; fi
			if [ "$apply" != 1 ]; then
				if [ -e "$lk" ] && ! flock -n "$lk" true 2>/dev/null; then echo "  skip $kind/$id (running)"; continue; fi
				echo "  would remove $kind/$id ($(du -sh "$d" 2>/dev/null | cut -f1))"
				continue
			fi
			gone=$HOME/gpu/$kind/.gone.$id.$BASHPID
			exec {f}>>"$lk" || continue
			if ! flock -n "$f"; then exec {f}>&-; echo "  skip $kind/$id (running)"; continue; fi
			# A job may have used it between the age test and the lock.
			if [ -n "$(find "$d" -maxdepth 0 -mtime "-$days" 2>/dev/null)" ] || ! mv -T "$d" "$gone" 2>/dev/null; then exec {f}>&-; continue; fi
			exec {f}>&-
			sz=$(du -sh "$gone" 2>/dev/null | cut -f1)
			rm -rf "$gone" && echo "  removed $kind/$id ($sz)"
		done
	done
	return 0
}
# import_heal DIR (2026-11-26): DIR is a .godot/imported that no Godot is writing. Godot 4.7 ignores write errors: on a
# full disk (PH at 100%, 2026-11-26 01:59) it renames an empty or cut-short import output into place and its .md5 records
# those bytes as correct, so the output is never rebuilt, every run on that workspace logs "Unrecognized binary resource
# file: people_matt.glb", and SEED_WS copied it on to other workspaces. Removes each output that is empty, a binary
# resource without its RSRC/RSCC end mark (or, compressed, shorter than its block table says) or a PNG/WebP .ctex shorter
# than its mip levels say, together with its .md5 so the next --import rebuilds it, and the <file>-XXXXXX temporaries a
# killed import leaves. Prints how many outputs it removed (0 without python3).
import_heal() {
	[ -d "$1" ] && command -v python3 >/dev/null || { echo 0; return 0; }
	python3 -I - "$1" <<'PY'
import os, re, struct, sys
d = sys.argv[1]
def broken(p):
	n = os.path.getsize(p)
	if n == 0:
		return True
	with open(p, "rb") as f:
		h = f.read(4)
		if h in (b"RSRC", b"RSCC"):
			if n < 8:
				return True
			f.seek(-4, 2)
			if f.read(4) != h:
				return True
			if h == b"RSCC":
				f.seek(4)
				hd = f.read(12)
				if len(hd) < 12:
					return True
				_, bs, total = struct.unpack("<III", hd)
				if bs == 0:
					return True
				bc = total // bs + 1
				sz = f.read(4 * bc)
				if len(sz) != 4 * bc:
					return True
				return 16 + 4 * bc + sum(struct.unpack("<%dI" % bc, sz)) + 4 != n
		elif h == b"GST2":
			hd = f.read(48)
			if len(hd) < 48:
				return True
			fmt, mips = struct.unpack_from("<I", hd, 32)[0], struct.unpack_from("<I", hd, 40)[0]
			if fmt in (1, 2):  # PNG / WebP: one length-prefixed blob per mip level
				pos = 52
				for _ in range(mips + 1):
					f.seek(pos)
					b = f.read(4)
					if len(b) < 4:
						return True
					pos += 4 + struct.unpack("<I", b)[0]
				return pos != n
	return False
tmp = re.compile(r"\.[A-Za-z0-9_]+-[A-Za-z0-9]{6}$")
base = re.compile(r"^(.*-[0-9a-f]{32})\.")
gone = 0
for e in os.scandir(d):
	if not e.is_file(follow_symlinks=False):
		continue
	if tmp.search(e.name):
		os.unlink(e.path); continue
	if e.name.endswith(".md5"):
		continue
	try:
		bad = broken(e.path)
	except OSError:
		bad = True
	if bad:
		os.unlink(e.path); gone += 1
		m = base.match(e.name)
		if m:
			try: os.unlink(os.path.join(d, m.group(1) + ".md5"))
			except FileNotFoundError: pass
print(gone)
PY
}
# import_missing <project dir>: how many outputs the tree's *.import files name (dest_files) do not exist, for sources
# that exist and imported valid; dirs with a .gdignore and hidden dirs (".stores", ".godot") are skipped, as Godot's
# scanner never imports them. Lists the first few on stderr.
import_missing() {
	command -v python3 >/dev/null || { echo 0; return 0; }
	python3 -I - "$1" <<'PY'
import os, re, sys
root = os.path.abspath(sys.argv[1])
dest = re.compile(r'^dest_files=\[(.*)\]\s*$', re.M)
miss = []
for d, dirs, files in os.walk(root, followlinks=True):
	if ".gdignore" in files:
		dirs[:] = []
		continue
	dirs[:] = [x for x in dirs if not x.startswith(".")]
	for f in files:
		if not f.endswith(".import") or not os.path.exists(os.path.join(d, f[:-7])):
			continue
		try:
			t = open(os.path.join(d, f), encoding="utf-8", errors="replace").read()
		except OSError:
			continue
		if re.search(r'^valid=false', t, re.M):
			continue
		m = dest.search(t)
		if not m:
			continue
		for p in re.findall(r'"res://([^"]+)"', m.group(1)):
			if not os.path.exists(os.path.join(root, p)):
				miss.append(os.path.relpath(os.path.join(d, f[:-7]), root))
				break
for p in miss[:5]:
	print("gpu.sh: not imported: " + p, file=sys.stderr)
print(len(miss))
PY
}
# Adaptive admission (2026-12-10, nightly gpu-adaptive-admission-1). A suite is ~0.3-1.1 cores and ~1.1 GB, so a
# fixed slot count left staging02 at 0/8 free with load 1.6 on 12 threads. adapt_check decides from live headroom:
#   used  = cpu_pct x threads / 100 (load1 only without a fresh sample) + cost x starts in the last GPU_ADAPT_RAMP_S (90 s:
#           the sample lags a start). 2026-12-22: it was the larger of the two, but load1 also counts tasks waiting on
#           disk: in 24 h ph spent 129 minutes at load >= 85% of its threads with the CPU under 70%, refusing suites.
#           What load1 warned of is measured directly instead, from /proc/pressure (some avg60): no start while CPU
#           >= GPU_ADAPT_PSI_CPU (25), I/O >= GPU_ADAPT_PSI_IO (40) or memory >= GPU_ADAPT_PSI_MEM (10) %.
#   limit = threads x GPU_ADAPT_HI % (85), or GPU_ADAPT_LO % (80) while closed (hysteresis on the measured CPU
#           alone: used without the starts + cost over HI closes the box, under LO opens it), and no start while the GPU is >= GPU_ADAPT_GPU_MAX % (95)
#           or VRAM used >= GPU_ADAPT_VRAM_MAX % (90; 2026-12-11, from util.tsv vram_used/vram_total)
#   2026-12-22: a recent start counts as the measured CPU per running suite (cpu cores / suites of the same row, from 4
#           suites on), kept between GPU_ADAPT_START_MIN (0.5; ph 1) and cost (1; ph 1.5): ph ran 61 suites on 28 cores, and a full core
#           for each start of the last minute refused suites at 69% CPU.
#   2026-12-23: any refusal used to close the box, also one caused by the starts alone. ph, at 53-60% CPU with 10 suites waiting,
#           took a few at once, refused the next for their charge, and then held to the low limit until the charge had expired.
#   admit when used + cost <= limit. The memory gate (reserve + learned need) and the real-time guards stay as they are.
# cpu_pct/gpu_pct come from the newest ~/gpu/util.tsv row (util_sample.sh, cron) when under 3 minutes old, else load1.
#   2026-12-23: the CPU is read live (adapt_cpu) where two readings 10-60 s apart exist: the ramp is then 45 s. Jobs count as
#           running, not as seats taken. CPU pressure refuses only from 50% measured CPU on (GPU_ADAPT_PSI_CPU_MIN): staging02
#           refused 160 offers an hour for it at 12-31% CPU, because "some" also counts bursts.
# It prints "<admit|refuse|static> <used> <limit> <threads> <reason>"; it returns 1 (static decides) when the box
# cannot be sampled. <mode> (1 or log) names the hysteresis state file, so log mode never moves the live one.
# GPU_FAKE_THREADS/LOAD/CPU/GPU/PSI ("cpu io mem")/NOW stand in for the box in tests.
# adapt_cpu: percent of the CPU in use since a reading 10-60 s ago (~/gpu/adapt.cpu: two lines "<epoch> <busy> <total>").
adapt_cpu() {
	local f=~/gpu/adapt.cpu now b= a= t0= b0= a0= t1= b1= a1=
	now=${GPU_FAKE_NOW:-$(date +%s)}
	read -r b a < <(awk '$1 == "cpu" {for (i = 2; i <= 9; i++) t += $i; printf "%.0f %.0f\n", t - $5 - $6, t; exit}' "${GPU_PROC_STAT:-/proc/stat}" 2>/dev/null)
	[ -n "$a" ] || return 1
	{ read -r t0 b0 a0; read -r t1 b1 a1; } 2>/dev/null < "$f"
	if [ -z "$t1" ] || [ $((now - t1)) -ge 10 ]; then
		printf '%s\n' "${t1:-0} ${b1:-0} ${a1:-0}" "$now $b $a" > "$f.$BASHPID" && mv -f "$f.$BASHPID" "$f"
		t0=${t1:-0} b0=${b1:-0} a0=${a1:-0}
	fi
	[ $((now - t0)) -ge 10 ] && [ $((now - t0)) -le 60 ] && [ "$a" -gt "$a0" ] && [ "$b" -ge "$b0" ] || return 1
	echo $((100 * (b - b0) / (a - a0)))
}
adapt_sample() {
	local thr load cpu=- gpu=- vram=- ns=${GPU_FAKE_SUITES:--} row t c g vu vt n now live=0
	thr=${GPU_FAKE_THREADS:-$(nproc 2>/dev/null)}
	load=${GPU_FAKE_LOAD:-$(cut -d' ' -f1 /proc/loadavg 2>/dev/null)}
	[[ $thr =~ ^[0-9]+$ && $thr -gt 0 && $load =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
	if [ -n "${GPU_FAKE_CPU+x}" ]; then cpu=$GPU_FAKE_CPU gpu=${GPU_FAKE_GPU:--} vram=${GPU_FAKE_VRAM:--}
	else
		row=$(tail -n 1 ~/gpu/util.tsv 2>/dev/null); now=${GPU_FAKE_NOW:-$(date +%s)}
		if [ -n "$row" ]; then
			read -r t _ _ _ c _ _ g vu vt n _ <<<"$row"
			[[ $t =~ ^[0-9]+$ ]] && (( now - t < 180 )) && { [[ $c =~ ^[0-9]+$ ]] && cpu=$c; [[ $g =~ ^[0-9]+$ ]] && gpu=$g
				[[ $vu =~ ^[0-9]+$ && $vt =~ ^[0-9]+$ ]] && (( vt > 0 )) && vram=$(( 100 * vu / vt ))
				[[ $n =~ ^[0-9]+$ ]] && ns=$n; }
		fi
		if [ -z "${GPU_FAKE_THREADS:-}" ] || [ -n "${GPU_PROC_STAT:-}" ]; then
			c=$(adapt_cpu) && cpu=$c live=1
			[ ! -d ~/gpu/.jobs ] || ns=$(jobs_active)
		fi
	fi
	echo "$thr $load $cpu $gpu $vram $ns $live"
}
# adapt_psi: the first pressure over its limit ("psi-io=52%"), or nothing. A kernel without PSI limits nothing.
adapt_psi() { # [measured cpu %]
	local c i m
	if [ -n "${GPU_FAKE_THREADS:-}" ]; then read -r c i m <<<"${GPU_FAKE_PSI:-0 0 0}"
	else read -r c i m < <(for k in cpu io memory; do awk -v v=0 '$1 == "some" {sub("avg60=", "", $3); v = $3} END {printf "%s ", v}' "/proc/pressure/$k" 2>/dev/null || printf '0 '; done; echo); fi
	awk -v c="$c" -v i="$i" -v m="$m" -v lc="${GPU_ADAPT_PSI_CPU:-25}" -v li="${GPU_ADAPT_PSI_IO:-40}" -v lm="${GPU_ADAPT_PSI_MEM:-10}" -v cpu="${1:--}" -v cmin="${GPU_ADAPT_PSI_CPU_MIN:-50}" 'BEGIN {
		if (m + 0 >= lm + 0) printf "psi-mem=%d%%", m; else if (i + 0 >= li + 0) printf "psi-io=%d%%", i; else if (c + 0 >= lc + 0 && (cpu == "-" || cpu + 0 >= cmin + 0)) printf "psi-cpu=%d%%", c }'
}
# The starts it charges are ~/gpu/adapt.starts (processes started), or adapt.seats for an offer (jobs let in since).
adapt_check() { # <cost> <mode 1|log> [starts|seats]
	local cost=${1:-1} mode=${2:-log} s thr load cpu gpu vram ns live now recent t0=0 closed=0 st v psi ramp=${GPU_ADAPT_RAMP_S:-90}
	s=$(adapt_sample) || { echo "static - - - no-sample"; return 1; }
	read -r thr load cpu gpu vram ns live <<<"$s"
	[ "$live" != 1 ] || [ "$ramp" -le "${GPU_ADAPT_RAMP_LIVE_S:-45}" ] || ramp=${GPU_ADAPT_RAMP_LIVE_S:-45}
	now=${GPU_FAKE_NOW:-$(date +%s)}
	st=~/gpu/adapt.$mode.closed
	[ -e "$st" ] && closed=1
	# A process started before the live CPU reading's window is in that reading already (godot is at ~0.9 core within 10 s), so
	# with a live reading a start is charged only for the part of the window it was not there for (+ GPU_ADAPT_SETTLE_S).
	# 2026-12-24: the flat charge added ~4.7 phantom starts and refused ph at 60% CPU with suites waiting. Seats (jobs let in,
	# not yet running) and load1 keep the flat charge.
	[ "$live" != 1 ] || [ "${3:-starts}" != starts ] || read -r t0 _ 2>/dev/null < ~/gpu/adapt.cpu || t0=0
	recent=$(awk -v n="$now" -v r="$ramp" -v t0="${t0:-0}" -v st="${GPU_ADAPT_SETTLE_S:-5}" '$1 > n - r {
		f = 1; if (t0 > 0 && n > t0) { f = ($1 + st - t0) / (n - t0); if (f > 1) f = 1; if (f < 0) f = 0 }
		sum += f } END { printf "%.2f", sum }' ~/gpu/"adapt.${3:-starts}" 2>/dev/null)
	recent=${recent:-0}
	psi=$(adapt_psi "$cpu")
	v=$(awk -v psi="$psi" -v thr="$thr" -v ld="$load" -v cpu="$cpu" -v gpu="$gpu" -v vram="${vram:--}" -v cost="$cost" -v recent="$recent" -v closed="$closed" -v ns="$ns" -v smin="${GPU_ADAPT_START_MIN:-0.5}" \
		-v hi="${GPU_ADAPT_HI:-85}" -v lo="${GPU_ADAPT_LO:-80}" -v gmax="${GPU_ADAPT_GPU_MAX:-95}" -v vmax="${GPU_ADAPT_VRAM_MAX:-90}" 'BEGIN {
		used = (cpu != "-") ? cpu * thr / 100 : ld + 0
		if (used + cost > thr * hi / 100) shut = 1; else if (used + cost <= thr * lo / 100) shut = 0; else shut = closed + 0
		start = cost + 0
		if (cpu != "-" && ns != "-" && ns + 0 >= 4) { start = used / ns; if (start < smin + 0) start = smin + 0; if (start > cost + 0) start = cost + 0 }
		used += start * recent; lim = thr * (closed && shut ? lo : hi) / 100
		printf "%d ", shut
		if (gpu != "-" && gpu + 0 >= gmax) { printf "refuse %.1f %.1f %d gpu=%s%%", used, lim, thr, gpu; exit }
		if (vram != "-" && vram + 0 >= vmax) { printf "refuse %.1f %.1f %d vram=%s%%", used, lim, thr, vram; exit }
		if (psi != "") { printf "refuse %.1f %.1f %d %s", used, lim, thr, psi; exit }
		if (used + cost <= lim) printf "admit %.1f %.1f %d %s", used, lim, thr, (closed ? "reopened" : "headroom")
		else printf "refuse %.1f %.1f %d %s", used, lim, thr, (!shut ? "starts" : closed ? "closed" : "cpu") }')
	case $v in "1 "*) : > "$st" 2>/dev/null ;; "0 "*) rm -f "$st" ;; *) echo "static - - - no-verdict"; return 1 ;; esac
	v=${v#* }
	echo "$v"
}
# adapt_room <cost>: how many more jobs the CPU headroom takes now (no state change; capacity and status use it).
adapt_room() {
	local s thr load cpu gpu vram ns
	s=$(adapt_sample) || return 1
	read -r thr load cpu gpu vram ns _ <<<"$s"
	[ -z "$(adapt_psi "$cpu")" ] || { echo 0; return; }
	awk -v thr="$thr" -v ld="$load" -v cpu="$cpu" -v cost="${1:-1}" -v hi="${GPU_ADAPT_HI:-85}" 'BEGIN {
		used = (cpu != "-") ? cpu * thr / 100 : ld + 0
		r = int((thr * hi / 100 - used) / cost); print (r > 0 ? r : 0) }'
}
# adapt_started: a job starts now (the ramp term above); the file keeps its last 200 starts.
adapt_started() { # [starts|seats]
	local f=~/gpu/adapt.${1:-starts}
	echo "${GPU_FAKE_NOW:-$(date +%s)}" >> "$f"
	[ "$(wc -l < "$f")" -le 400 ] || { tail -n 200 "$f" > "$f.tmp" && mv -f "$f.tmp" "$f"; }
}
# adapt_log <static verdict> <adaptive verdict> <busy> <project>: one row in ~/gpu/admit.tsv (rolled at 20000 rows), the
# record log mode is for: what the static count did beside what adaptive would have done.
adapt_log() {
	local f=~/gpu/admit.tsv
	printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${GPU_FAKE_NOW:-$(date +%s)}" "${GPU_ADAPT_MODE:-0}" "$1" "$2" "$3" "$4" >> "$f" 2>/dev/null
	[ "$(wc -l < "$f" 2>/dev/null || echo 0)" -le 20000 ] || mv -f "$f" "$f.1"
}
# util_now: "cpu=<%>,load=<l>/<threads>,gpu=<%>,vram=<used>/<total>M,ram=<%>" from the newest util.tsv row (live load if none).
util_now() {
	local row t thr l c g vu vt ram
	ram=$(awk '/^MemTotal/ {t = $2} /^MemAvailable/ {a = $2} END {printf "%d", (t - a) * 100 / t}' /proc/meminfo)
	row=$(tail -n 1 ~/gpu/util.tsv 2>/dev/null)
	if [ -n "$row" ]; then read -r t _ thr l c _ _ g vu vt _ <<<"$row"
		(( $(date +%s) - ${t:-0} < 180 )) && { echo "cpu=${c}%,load=$l/$thr,gpu=${g}%,vram=$vu/${vt}M,ram=$ram%"; return; }
	fi
	echo "cpu=-,load=$(cut -d' ' -f1 /proc/loadavg)/$(nproc),gpu=-,vram=-,ram=$ram%"
}
EOF

# Peels `timeout [opts] DUR` and `env K=V...` off the front of a command, the way callers
# write `heavy -- timeout 1400 ./game.sh test`. The 10-19 nightly run queued for over an
# hour because the offer only recognised a bare ./game.sh as the first word. Sets UW_LIMIT
# (seconds, or empty), UW_ENV (K=V words) and UW_REST (the command underneath).
unwrap() {
	UW_LIMIT= UW_ENV=()
	while [[ $# -gt 0 ]]; do
		case $1 in
			timeout)
				shift
				while [[ ${1:-} == -* ]]; do case $1 in -k|-s|--kill-after|--signal) shift 2 ;; *) shift ;; esac; done
				if [[ ${1:-} =~ ^([0-9]+)([smhd]?)$ ]]; then
					case ${BASH_REMATCH[2]} in
						m) UW_LIMIT=$((BASH_REMATCH[1] * 60)) ;; h) UW_LIMIT=$((BASH_REMATCH[1] * 3600)) ;;
						d) UW_LIMIT=$((BASH_REMATCH[1] * 86400)) ;; *) UW_LIMIT=${BASH_REMATCH[1]} ;;
					esac
				fi
				shift ;;
			env) shift; while [[ ${1:-} =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do UW_ENV+=("$1"); shift; done ;;
			*) break ;;
		esac
	done
	UW_REST=("$@")
}

# Exit 1 unless the command is one a box can run from a copy of the project:
#   [timeout N] ./game.sh [--no-parse] [--timeout N] test [suite...]        (UW_KIND=game)
#   [timeout N] godot --headless --path . [--quit-after N] [-d] res://x.tscn | --script res://x.gd [-- args]   (UW_KIND=godot)
# either may follow `env K=V` words (names that carry a secret, a path or this box's settings stay local); run from a project's own directory. Anything else may depend on dev02 (gs-server-deploy's
# data, the dev01 tunnels, a --godot binary that only exists here) or write results back into
# the project (--import, --script tools, exports), so it stays in the local queue. On success
# the command under the wrappers is in UW_REST, its limit in UW_LIMIT and its kind in UW_KIND.
offer_eligible() {
	[[ "${GPU_OFFLOAD:-1}" != 0 ]] || return 1
	# A project is a checkout under $ROOT or a worktree under $WT_ROOT (~/wt/<repo>-<task>); every
	# builder works in a worktree, so refusing them kept all builder suites in dev02's queue.
	project="${PWD#"$ROOT"/}"
	PROJ_DIR=$PWD
	if [[ "$PWD" == "$WT_ROOT"/* && "${PWD#"$WT_ROOT"/}" != */* ]]; then project="${PWD#"$WT_ROOT"/}"
	else [[ "$PWD" == "$ROOT/$project" && "$project" != */* ]] || return 1; fi
	# A tool job (UW_KIND=tool) also runs in a repo with no project.godot (GameSpice Map Convert); suites and godot runs need one.
	local has_godot=0; [[ -f "$PWD/project.godot" ]] && has_godot=1
	[[ $has_godot == 1 || -e "$PWD/.git" ]] || return 1
	unwrap "$@"
	set -- "${UW_REST[@]}"
	local kv name
	for kv in "${UW_ENV[@]}"; do
		name=${kv%%=*}
		# Names that change where a job runs or what it may read stay local.
		[[ $name =~ ^(GPU_|HEAVY_|PATH$|HOME$|LD_|XDG_|GODOT$|SSH_|DISPLAY$) || $name =~ (TOKEN|KEY|SECRET|PASS|CRED) ]] && return 1
		[[ $kv =~ ^[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_./:,+=@%-]*$ ]] || return 1
	done
	# hv shard's parse pass (UW_KIND=parse): `bash -c <snippet> hv-parse-pass`. The box runs its own fixed snippet (REMOTE_SUITE),
	# never the text it is given, so this only says "the whole-project parse pass of a game.sh project".
	if [[ $# == 4 && $1 == bash && $2 == -c && $4 == hv-parse-pass ]]; then
		[[ $has_godot == 1 && -f "$PWD/game.sh" ]] && grep -q '^parse_all()' "$PWD/game.sh" || return 1
		UW_KIND=parse UW_REST=(hv-parse-pass)
		return 0
	fi
	if [[ "${1:-}" != godot && "${1:-}" != ./game.sh && "${1:-}" != game.sh ]]; then
		tool_job "$@" && return 0
		return 1
	fi
	[[ $has_godot == 1 ]] || return 1
	if [[ "${1:-}" == godot ]]; then
		shift
		local headless=0 path=0 scene=0 tail=0 a
		while [[ $# -gt 0 ]]; do
			a=$1; shift
			if [[ $tail == 1 ]]; then [[ $a =~ ^[A-Za-z0-9_./=:,+-]+$ ]] || return 1; continue; fi
			case $a in
				--headless) headless=1 ;;
				--path) [[ "${1:-}" == . || "${1:-}" == "$PWD" ]] || return 1; path=1; shift ;;
				--path=.|--path="$PWD") path=1 ;;
				--quit-after|--fixed-fps|--max-fps) [[ ${1:-} =~ ^[0-9]+$ ]] || return 1; shift ;;
				--verbose|--disable-render-loop|--no-header|-d|--debug) ;;
				--) tail=1 ;;
				res://*.tscn) [[ $scene == 0 && $a =~ ^res://[A-Za-z0-9_./-]+$ && $a != *..* ]] || return 1; scene=1 ;;
				--script) [[ $scene == 0 && ${1:-} =~ ^res://[A-Za-z0-9_./-]+\.gd$ && ${1:-} != *..* ]] || return 1; scene=1; shift ;;
				*) return 1 ;;
			esac
		done
		[[ $headless == 1 && $path == 1 && $scene == 1 ]] || return 1
		UW_KIND=godot
		return 0
	fi
	[[ -x "$PWD/game.sh" ]] || return 1
	[[ "${1:-}" == ./game.sh || "${1:-}" == game.sh ]] || return 1
	shift
	local seen_test=0 s
	while [[ $# -gt 0 && $seen_test == 0 ]]; do
		case $1 in
			--no-parse|--timeout=*) shift ;;
			--timeout) [[ $# -ge 2 ]] || return 1; shift 2 ;;
			test) seen_test=1; shift ;;
			*) return 1 ;;
		esac
	done
	[[ $seen_test == 1 ]] || return 1
	local suites=()
	while [[ $# -gt 0 ]]; do
		if [[ $1 == -- ]]; then
			# One suite plus `-- --map=<id>`: the id is a bare name, so it is safe to forward.
			[[ ${#suites[@]} == 1 && $# == 2 && $2 =~ ^--map=[A-Za-z0-9_.-]+$ ]] || return 1
			break
		fi
		suites+=("$1"); shift
	done
	# A suite name, or one shard of a suite_shards suite (SUITE.SHARD, as `hv shard` runs them; game.sh plays
	# examples/SUITE.tscn -- --shard SHARD and its log comes back with the others). Before 2026-11-10 the dot was
	# refused, so every shard of a split suite waited for a dev02 slot while ph and staging02 sat idle.
	# SUITE.merge stays local: it reads the shards' logs, which only dev02 has once they are all back.
	for s in "${suites[@]}"; do
		[[ $s =~ ^[A-Za-z0-9_]+(\.[A-Za-z0-9_-]+)?(\.tscn)?$ && $s != *.merge && $s != *.merge.tscn ]] || return 1
	done
	UW_REST=(./game.sh "${UW_REST[@]:1}")
	UW_KIND=game
}

# tool_job <command...> (2026-11-11): a repo tool script a box can run from a copy of the tree: [bash|sh|python3] tools/X.sh|.py
# (or scripts/) with plain relative arguments. Sets UW_KIND=tool. Only scripts that are checks, self-tests, regen/import/convert
# or lint by NAME (TOOL_ALLOW), never a shot/publish/perf/bench/deploy tool (TOOL_DENY: those have their own routes or need
# a GPU, a person or this box's state). A script may say `# gpu-offload: ok` (opt in) or `# gpu-offload: local` (opt out)
# on a line of its own; without `ok`, one that names /home, $HOME, ~/ or uses git (except `git ls-files`, which the box answers
# from dev02's `git ls-files -co --exclude-standard` list: it makes a throwaway repo of exactly those files) stays local (no dev02 paths). Arguments must be plain relative words: an absolute path means this box's files.
TOOL_ALLOW='check* *_check *_check_* *selftest* *self_test* *_selftest profile_check* regen* *import* *convert* lint* validate* verify_* *_test *_tests'
TOOL_DENY='screenshot* shot* camera_check* render* filmstrip* *_shot *_shots *_screenshot *_preview *killview* verify_ui* visual_check* publish* *publish* perf* *perf* *bench* deploy* *deploy* release* push* upload* link_* bootstrap* rename*'
tool_job() {
	local w=("$@") interp= script file name stem marker pat ok=0 a
	case ${w[0]} in
		bash|sh) interp=${w[0]}; w=("${w[@]:1}"); while [[ ${w[0]:-} == -e || ${w[0]:-} == -u || ${w[0]:-} == -eu ]]; do w=("${w[@]:1}"); done ;;
		python3|python) interp=${w[0]}; w=("${w[@]:1}"); while [[ ${w[0]:-} == -P || ${w[0]:-} == -I || ${w[0]:-} == -u ]]; do w=("${w[@]:1}"); done ;;
	esac
	script=${w[0]:-}
	UW_NATIVE=
	# An addon's native build (2026-11-13): [bash] addons/<n>/native/build.sh [debug|release|all] [plain scons args], when
	# addons/<n> is this project's own directory (not a link into another repo). It builds in the box's own cache (godot-cpp,
	# objects) and only addons/<n>/native/bin comes back.
	if [[ $script =~ ^(\./)?addons/([A-Za-z0-9_-]+)/native/build\.sh$ && $interp != python* ]]; then
		local addon=${BASH_REMATCH[2]}
		[[ -d $PWD/addons/$addon && ! -L $PWD/addons && ! -L $PWD/addons/$addon && ! -L $PWD/addons/$addon/native && -f $PWD/$script && ( -n $interp || -x $PWD/$script ) ]] || return 1
		for a in "${w[@]:1}"; do
			[[ $a =~ ^[A-Za-z0-9_./=:,+@%-]+$ && $a != *..* && ! $a =~ (^|=)/ ]] || return 1
		done
		UW_NATIVE=$addon UW_KIND=tool UW_REST=("$@")
		return 0
	fi
	[[ $script =~ ^(\./)?(tools|scripts)/[A-Za-z0-9_.-]+\.(sh|py)$ && $script != *..* ]] || return 1
	file=$PWD/$script
	[[ -f $file && ( -n $interp || -x $file ) ]] || return 1
	name=${script##*/}; stem=${name%.*}
	for pat in $TOOL_DENY; do
		# shellcheck disable=SC2053
		[[ $stem == $pat ]] && return 1
	done
	marker=$(grep -m1 -oE '^# gpu-offload: (ok|local)' "$file" 2>/dev/null | awk '{print $3}') || true
	[[ $marker == local ]] && return 1
	[[ $marker == ok ]] && ok=1
	if [[ $ok == 0 ]]; then
		for pat in $TOOL_ALLOW; do
			# shellcheck disable=SC2053
			[[ $stem == $pat ]] && ok=1
		done
		[[ $ok == 1 ]] || return 1
		grep -qE '/home/|\$HOME|\$\{HOME|~/|(^|[ ;&|(])git +(diff|status|log|rev-parse|add|commit|worktree|show|grep|stash)' "$file" 2>/dev/null && return 1
	fi
	for a in "${w[@]:1}"; do
		[[ $a =~ ^[A-Za-z0-9_./=:,+@%-]+$ && $a != *..* && ! $a =~ (^|=)/ ]] || return 1
	done
	UW_KIND=tool UW_REST=("$@")
	return 0
}

# Real-time suites: THE one list. These measure the netcode against wall time (ENet and the relay keep wall
# time while the game ticks), so a box that cannot hold the tick rate on one thread gives a false failure, not a
# result. ph runs one thread about 4x slower than dev02 (2026-11-09: game-fatal-contact headless_lossy paced 43-88% of real
# time there and prints NOT A MEASUREMENT), so these are never offered to ph: only to GPU_REALTIME_BOXES (default
# staging02), and when that is busy or down they wait for a dev02 slot (exit 75, as for any job no box took).
# Shell patterns matched against each suite name (`game.sh test <suite>`) or scene base name (godot res://x/<suite>.tscn).
# A job that names one such suite is real-time as a whole. `game.sh test` with no names is NOT caught here (it runs
# every suite in one slot): shard it (`hv <wt> shard`), which makes one job per suite. GPU_REALTIME_SUITES replaces the list.
# 2026-11-13 (heavy-realtime-mem-floor-1): the list lives in tools/realtime_suites.conf (GPU_REALTIME_CONF), which heavy
# reads too; a box also runs at most RT_MAX of them at once and only while it has fewer than RT_BUSY jobs (set_box).
REALTIME_SUITES=${GPU_REALTIME_SUITES:-$(sed 's/#.*//' "${GPU_REALTIME_CONF:-$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/realtime_suites.conf}" 2>/dev/null | tr '\n' ' ')}; [[ -n ${REALTIME_SUITES// /} ]] || REALTIME_SUITES="headless_lossy headless_lossy_* headless_latency headless_feel"
# A suite's import on the box (REMOTE_SUITE): seconds per try (0 = no limit) and tries before the job is given back (0 = until
# complete). Digits only: they go into the box's script text. A non-number fails loudly here rather than on the box.
GPU_IMPORT_TIMEOUT=${GPU_IMPORT_TIMEOUT:-1800} GPU_IMPORT_TRIES=${GPU_IMPORT_TRIES:-3} GPU_IMPORT_LOCK_WAIT=${GPU_IMPORT_LOCK_WAIT:-3600}
[[ $GPU_IMPORT_TIMEOUT =~ ^[0-9]+$ && $GPU_IMPORT_TRIES =~ ^[0-9]+$ && $GPU_IMPORT_LOCK_WAIT =~ ^[0-9]+$ ]] ||
	{ echo "gpu.sh: GPU_IMPORT_TIMEOUT/GPU_IMPORT_TRIES/GPU_IMPORT_LOCK_WAIT must be whole numbers (0 = unlimited)" >&2; exit 2; }
# After offer_eligible (UW_KIND, UW_REST): exit 0 when the job runs a real-time suite.
realtime_job() {
	local names=() a s p seen=0
	if [[ ${UW_KIND:-} == game ]]; then
		for a in "${UW_REST[@]:1}"; do
			[[ $a == -- ]] && break
			if [[ $seen == 1 ]]; then names+=("${a%.tscn}"); elif [[ $a == test ]]; then seen=1; fi
		done
	else
		for a in "${UW_REST[@]:1}"; do
			[[ $a == -- ]] && break
			[[ $a == res://*.tscn ]] && { s=${a##*/}; names+=("${s%.tscn}"); }
		done
	fi
	for s in "${names[@]}"; do
		# A shard (SUITE.SHARD) is real-time when its suite is.
		s=${s%%.*}
		for p in $REALTIME_SUITES; do
			# shellcheck disable=SC2053
			[[ $s == $p ]] && return 0
		done
	done
	return 1
}
# staging02 (RTX 2070) is the preferred real-time / publish / blender box. When it does not answer (owner 2026-12-13:
# staging02 is down, staging = staging01, the GTX 1660 Ti laptop, still is), those jobs go to the first box of
# GPU_FALLBACK_BOXES (default "staging") that answers. A TCP probe of port 22, cached 60 s in ~/.cache/gpu-up.<box>.
box_up() {
	local b=$1 f="$HOME/.cache/gpu-up.$1" host
	if [[ -f $f ]] && (( $(date +%s) - $(stat -c %Y "$f") < 60 )); then [[ $(cat "$f") == 1 ]]; return; fi
	case $b in staging) host=staging.deacon.internal;; staging02) host=staging02.deacon.internal;; *) return 0;; esac
	mkdir -p "$HOME/.cache"
	if timeout 4 bash -c "exec 3<>/dev/tcp/$host/22" 2>/dev/null; then echo 1 > "$f"; return 0; else echo 0 > "$f"; return 1; fi
}
# box_or_fallback <box...>: the boxes with every down one replaced by the first up fallback (no duplicates).
box_or_fallback() {
	local out=() b fb f
	for b in "$@"; do
		if box_up "$b"; then out+=("$b"); continue; fi
		for fb in ${GPU_FALLBACK_BOXES:-staging}; do
			[[ $fb == "$b" ]] && continue
			box_up "$fb" && { echo "gpu.sh: $b does not answer; using $fb" >&2; out+=("$fb"); break; }
		done
	done
	# no trailing space: `publish` and `blender` hand the whole line to set_box as one name
	local seen=" " list=(); for b in "${out[@]}"; do [[ $seen == *" $b "* ]] || { seen+="$b "; list+=("$b"); }; done; echo "${list[*]}"
}
# The boxes a suite job is offered to, in order (after offer_eligible). GPU_BOX, when set, pins the
# job to exactly those boxes (it wins over GPU_SUITE_BOXES and the tool/real-time lists).
suite_boxes() {
	if [[ -n ${GPU_BOX:-} ]]; then echo "$GPU_BOX"
	elif [[ ${UW_KIND:-} == tool ]]; then echo "${GPU_TOOL_BOXES:-ph}"
	elif realtime_job; then box_or_fallback ${GPU_REALTIME_BOXES:-staging02}; else echo "${GPU_SUITE_BOXES:-ph staging02 staging}"; fi
}

# The sibling repositories a project reads by a path outside itself (res://../gs-server-deploy/...,
# $ROOT/../gs-ci): its addons/ links resolve inside the copy (--copy-links), but a path that
# climbs out of the project needs the sibling next to it. Found by grepping the project's own
# sources for ../<existing sibling>, plus names in <project>/.gpu-siblings and $GPU_SIBLINGS.
# Only git repositories count (godot/tools and inspirations/ are not). Prints one name per line.
needed_siblings() {
	local p=$1 n d=${PROJ_DIR:-$ROOT/$1}
	{
		( cd "$d" && { git ls-files -z -- '*.gd' '*.sh' '*.tscn' '*.yml' '*.cfg' '*.json' '*.py' 2>/dev/null ||
			find . -type f \( -name '*.gd' -o -name '*.sh' -o -name '*.tscn' \) -not -path './.godot/*' -print0; } |
			xargs -0 -r grep -hoE '\.\./[A-Za-z0-9_][A-Za-z0-9_.-]*' 2>/dev/null | sed 's|^\.\./||' | sort -u )
		[[ -f $d/.gpu-siblings ]] && sed 's/#.*//' "$d/.gpu-siblings"
		printf '%s\n' ${GPU_SIBLINGS:-}
		linked_siblings "$d" | cut -f1
	} | while read -r n; do
		[[ -n $n && $n != "$p" && $n != . && $n != .. && -e $ROOT/$n/.git && $n =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] && echo "$n"
	done | sort -u
}

# Top-level links of a project into a sibling repo (worlds -> ../maps-repo/worlds). The copy follows
# them (--copy-links), so the sibling's git-ignored data next to the target (../maps-repo/model-library,
# which a world's licence names as ../../model-library) must be put beside the copied link.
# Prints "<sibling>\t<link name>\t<target's parent inside the sibling, '.' for its root>".
linked_siblings() {
	local l t n rel own
	# The project's own repo is no sibling: a worktree's .stores links to the main checkout's own (often empty) .stores
	# dir, which --copy-links copies as it is; relinking it to ../<itself>/.stores left it dangling on the box ("Content not linked: .stores").
	own=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && own=$(basename "$(dirname "$own")") || own=$(basename "$(readlink -f "$1")")
	while IFS= read -r l; do
		t=$(readlink "$l") || continue
		# A worktree's links are absolute ($ROOT/<sibling>/...): the box sees the same sibling beside the copy, so ../ form.
		[[ $t == "$ROOT"/* ]] && t="../${t#"$ROOT"/}"
		[[ $t == ../* ]] || continue
		n=${t#../}; rel=${n#*/}; n=${n%%/*}
		[[ $n =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ && $n != "$own" && -e $ROOT/$n/.git && $rel != "${t#../}" ]] || continue
		printf '%s\t%s\t%s\n' "$n" "$(basename "$l")" "$t"
	done < <(find "${1%/}/" -maxdepth 1 -type l)
	# A link one level down (games/zombie-zone-maps -> ../../zombie-zone-maps, a whole sibling repo) must not
	# be expanded by --copy-links either: it is excluded from the copy and relinked to the staged sibling.
	# Prints the link's path relative to the project and its target as the link reads from its own directory.
	# Only a link to the WHOLE repo: a link to a folder inside one (maps/imported_dm -> ../../fc-dm-maps/maps,
	# addons/gs_x -> ../../gs-x/addons/gs_x) keeps being copied with --copy-links, because the staged sibling
	# carries only git ls-files -co and that folder's content may be git-ignored (fc-dm-maps' maps/*, fetched
	# from content.lock): relinked, the box saw an empty maps/ and crackhouse/dm-morpheus "not found" (2026-11-10).
	while IFS= read -r l; do
		t=$(readlink "$l") || continue
		[[ $t == "$ROOT"/* ]] && t="../../${t#"$ROOT"/}"
		[[ $t == ../../* ]] || continue
		n=${t#../../}; n=${n%/}
		[[ $n =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ && $n != "$own" && -e $ROOT/$n/.git ]] || continue
		printf '%s\t%s\t%s\n' "$n" "${l#"${1%/}"/}" "$t"
	done < <(find "${1%/}/" -mindepth 2 -maxdepth 2 -type l -not -path '*/.godot/*' -not -path '*/.git/*' 2>/dev/null)
}

# Stages one sibling into the box's content-addressed store, ~/gpu/sib/<name>/<fingerprint>/,
# and prints "<name>=<fingerprint>". The fingerprint is a hash of the sibling's tracked and
# untracked-unignored files (path, size, mtime), so an unchanged sibling costs one ssh round
# trip and no copy; a changed one is copied with hard links to the previous version for every
# file that did not change. Only source files go (git ls-files -co), never build/ or data/
# output, which is why a 4 GB sibling is 40 MB over (plus its .gpu-data directories, default model-library). A version is immutable once
# renamed into place, so a job reading it is never disturbed by the next stage.
stage_sibling() {
	local name=$1 src="$ROOT/$1" fp list
	list=$(mktemp)
	if git -C "$src" rev-parse --git-dir >/dev/null 2>&1; then
		# A tracked file deleted in the working tree is still listed, and rsync fails the whole stage on it.
		( cd "$src" && git ls-files -co --exclude-standard -z | while IFS= read -r -d '' f; do [ -e "$f" ] && printf '%s\0' "$f"; done ) >"$list"
	else
		( cd "$src" && find . -type f -not -path './.godot/*' -not -path './.git/*' -printf '%P\0' ) >"$list"
	fi
	# A game sibling's addons/ are git-excluded links into the gs-* repos (game-fatal-contact/addons/gs_core ->
	# ../../gs-core/...): git ls-files omits them, and a tool that runs the game from the staged copy (dsd's
	# pack_requires derives requires.json with addons/gs_core/tools/gs_requires.gd) found no addon there.
	# find -L lists what the links point at, rsync --copy-links ships it (hard-linked per version, so one copy per box).
	if [[ -f $src/project.godot && -d $src/addons && -n $(find "$src/addons" -maxdepth 1 -type l -print -quit 2>/dev/null) ]]; then
		( cd "$src" && find -L addons -type f -not -path '*/.git/*' -print0 ) >>"$list"
	fi
	# Git-ignored data the project reads at runtime (a map repo's regenerated model-library/): listed in the
	# sibling's .gpu-data (one directory per line), default model-library. Never .godot/ or pbr-library/ (hundreds of MB).
	local dd data=model-library
	[[ -f $src/.gpu-data ]] && data=$(sed 's/#.*//' "$src/.gpu-data")
	for dd in $data; do
		[[ $dd =~ ^[A-Za-z0-9_][A-Za-z0-9_./-]*$ && $dd != *..* && $dd != .godot* && -d $src/$dd ]] &&
			( cd "$src" && find "$dd" -type f -print0 ) >>"$list"
	done
	fp=$( { tree_id "$src"; cat "$list"; ( cd "$src" && xargs -0 -r stat -L -c '%s %.9Y' -- <"$list" 2>/dev/null ); } | sha1sum | cut -c1-16 )
	local rs=(-e "$RSH")
	if ! "${SSHQ[@]}" "[ -f ~/gpu/sib/$name/$fp/.complete ] && touch ~/gpu/sib/$name/$fp/.complete"; then
		"${SSHQ[@]}" "mkdir -p ~/gpu/sib/$name" || { rm -f "$list"; return 1; }
		local tmp="gpu/sib/$name/.tmp.$fp.$$"
		# latest may hold another tree's version of this sibling: compare contents.
		rsync -a --checksum --copy-links --from0 --files-from="$list" "${rs[@]}" \
			--link-dest="$REMOTE_HOME/gpu/sib/$name/latest/" "$src/" "$HOST:$tmp/" || { rm -f "$list"; return 1; }
		"${SSHQ[@]}" "cd ~/gpu/sib/$name && touch .tmp.$fp.$$/.complete && { mv -T .tmp.$fp.$$ $fp 2>/dev/null || rm -rf .tmp.$fp.$$; } && ln -sfn $fp latest" || { rm -f "$list"; return 1; }
	fi
	rm -f "$list"
	echo "$name=$fp"
}

# link_dirs <dir>: "<link path>\t<real target>" for each directory link at depth 1-2, outside addons/, that points out of
# the project: FC's maps/imported_dm -> fc-dm-maps/maps, worlds_dm -> fc-dm-maps/worlds (4.2 GB, 25k files with the surf
# pair). shot_on copied them with --copy-links inside every worktree's shot copy (2026-12-06: a 652 s upload before an FC
# view-model anim_review); stage_link_dir now ships each one once per box and content.
link_dirs() {
	local d=${1%/} l t real
	real=$(readlink -f "$d") || return 0
	while IFS= read -r l; do
		t=$(readlink -f "$l") || continue
		[[ -d $t && $t != "$real" && $t != "$real"/* ]] || continue
		printf '%s\t%s\n' "${l#"$d"/}" "$t"
	done < <(find "$d/" -mindepth 1 -maxdepth 2 -type l -not -path "$d/addons/*" -not -path '*/.godot/*' -not -path '*/.git/*' 2>/dev/null)
}

# stage_link_dir <real dir>: like stage_sibling for a linked folder's whole content (git-ignored map output included, links
# followed), into ~/gpu/sib/link_<path>/<fingerprint>/ on $BOX, hard-linked to the previous version for unchanged files.
# Prints "<store name>/<fingerprint>". An unchanged folder costs one find here and one ssh round trip.
stage_link_dir() {
	local t=${1%/} key fp list rs=(-e "$RSH")
	key=link$(printf '%s' "$t" | tr -c 'A-Za-z0-9._-' '_')
	list=$(mktemp)
	( cd "$t" && LC_ALL=C find -L . \( -name .git -o -name .godot \) -prune -o -type f -printf '%P\0' ) >"$list" || { rm -f "$list"; return 1; }
	fp=$( ( cd "$t" && LC_ALL=C find -L . \( -name .git -o -name .godot \) -prune -o -type f -printf '%P %s %T@\n' ) | LC_ALL=C sort | sha1sum | cut -c1-16 )
	if ! "${SSHQ[@]}" "[ -f ~/gpu/sib/$key/$fp/.complete ] && touch ~/gpu/sib/$key/$fp/.complete" </dev/null; then
		"${SSHQ[@]}" "mkdir -p ~/gpu/sib/$key" </dev/null || { rm -f "$list"; return 1; }
		local tmp="gpu/sib/$key/.tmp.$fp.$$"
		echo "gpu.sh: staging $t on $BOX (once per content; later shots reuse it)" >&2
		rsync -a --modify-window=-1 --copy-links --from0 --files-from="$list" "${rs[@]}" \
			--link-dest="$REMOTE_HOME/gpu/sib/$key/latest/" "$t/" "$HOST:$tmp/" || { rm -f "$list"; return 1; }
		"${SSHQ[@]}" "cd ~/gpu/sib/$key && touch .tmp.$fp.$$/.complete && { mv -T .tmp.$fp.$$ $fp 2>/dev/null || rm -rf .tmp.$fp.$$; } && ln -sfn $fp latest" </dev/null || { rm -f "$list"; return 1; }
	fi
	rm -f "$list"
	echo "$key/$fp"
}

# Runs on the laptop, as one ssh session that holds every lock for the whole job: it
# answers "OK <wsid>" or BUSY, waits for "go" (sent once the copy is there), runs the suite and
# ends with its exit code. <wsid> is the workspace it took: ws/<project>, or ws/<project>~N when that
# one is busy (up to SUITE_VARIANTS copies of one worktree per box, so a sharded run uses many slots). If dev02's side dies first, the read gets EOF and the locks
# go with the shell. The lock fds are closed for the suite itself, so a Godot left
# running cannot hold a slot.
read -r -d '' REMOTE_SUITE <<'EOF' || true
set -u
project=$1 slots=$2 min_gb=$3 max_gb=$4 who=$5 guard=$6 limit=$7 kind=$8 reserve=$9 variants=${10} rt=${11} rt_max=${12} rt_busy=${13}; shift 13
cd ~/gpu || exit 3
# 2026-11-29: a dropped ssh does not stop this side; when the local hv/shard was killed (an agent abandoning a gate, a
# rerun on other boxes) its PH imports and suites ran on for hours with no owner (6 fc-server-tick-9 imports, 3 old
# fc-kill-race and 2 fc-charge-reload jobs at load 91). Watch our parent: once sshd-session is gone (we were reparented),
# end this job's whole process group. stdio goes to /dev/null so the watcher never holds the ssh channel open.
( top=$$; grp=$(ps -o pgid= -p $$ | tr -d ' ')
  while sleep 15; do
	kill -0 "$top" 2>/dev/null || exit 0
	par=$(ps -o ppid= -p "$top" | tr -d ' ')
	case "$(ps -o comm= -p "${par:-1}" 2>/dev/null)" in sshd*) continue ;; esac
	logger -t gpu.sh "orphaned job $top ($project) lost its ssh; ending group $grp" 2>/dev/null
	[ "$grp" = "$top" ] && kill -TERM -- "-$grp" 2>/dev/null || pkill -TERM -P "$top"
	exit 0
  done ) </dev/null >/dev/null 2>&1 &
# A person at the machine gets it to themselves (person_here, from GUARD_FN).
[ "$guard" = 1 ] && person_here && exit 0
mkdir -p suite/.shim ws
# Refuse to stage onto a nearly full disk (staging hit 0 avail 2026-11-10): the box answers BUSY and the job goes elsewhere.
disk_gb=$(df -BG --output=avail "$HOME/gpu" 2>/dev/null | tail -1 | tr -dc 0-9)
[ -z "$disk_gb" ] || [ "$disk_gb" -ge "${GPU_MIN_DISK_GB:-20}" ] || { echo "BUSY only ${disk_gb}G disk free (gpu.sh clean --apply)"; exit 0; }
fair_mark suite "$who"
flock -n .gate true || { echo "BUSY a GPU job is running or waiting"; exit 0; }
if [ "${GPU_PLAN:-0}" = 1 ]; then plan_fits "${GPU_EST_S:-300}" || { echo "BUSY a GPU job starts here before this suite (~${GPU_EST_S:-300} s) would end"; exit 0; }
elif [ "${GPU_ADAPT_MODE:-0}" = 1 ] && [ "$(reserve_state suite)" = hold ]; then echo "BUSY a GPU job has reserved this box"; exit 0; fi
exec 9>>.lock
flock -n -s 9 || { echo "BUSY a GPU job is running"; exit 0; }
# Adaptive admission (GUARD_FN adapt_check; GPU_ADAPT_MODE from offer_on): 0 = the static slot count alone; log = the static
# count decides and ~/gpu/admit.tsv records what adaptive would have done; 1 = slots up to GPU_ADAPT_CEIL and the live
# headroom decides (a box it cannot sample falls back to the static count).
adapt=${GPU_ADAPT_MODE:-0} ceil=${GPU_ADAPT_CEIL:-$slots} cost=${GPU_ADAPT_COST:-1} scan=$slots
if [ "$adapt" = 1 ]; then
	if [ "$ceil" = 0 ]; then scan=1000; elif [ "$ceil" -gt "$slots" ]; then scan=$ceil; fi
fi
# In mode 1 every refusal goes to admit.tsv with its reason, so an idle box can be explained afterwards.
refused() { [ "$adapt" != 1 ] || adapt_log - "refuse - - - $1" "${busy:-$scan}" "$project"; }
slot=
for n in $(seq 1 "$scan"); do
	exec {f}>>"suite.$n.lock"
	if flock -n "$f"; then slot=$n; break; fi
	exec {f}>&-
done
if [ -z "$slot" ]; then
	[ "$adapt" = log ] && adapt_log full "$(adapt_check "$cost" log)" "$scan" "$project"
	refused "slots=$scan"; echo "BUSY all $scan suite slots"; exit 0
fi
# Real-time suites (rt=1, REALTIME_SUITES on dev02): at most rt_max at once (rt.N.lock on fd 6, held like the slot), and
# only while fewer than rt_busy other jobs run here; while one runs, other jobs stop at rt_busy too (a full box stalled
# the real-time runner 90-165 ms, 2026-11-13).
# Mode 1 (2026-12-23) counts the jobs that run, not the seats: a staged job that waits for an import or for room uses nothing.
if [ "$adapt" = 1 ]; then busy=$(jobs_active); else
	busy=0; for n in $(seq 1 "$scan"); do [ "$n" = "$slot" ] && continue; exec {g}>>"suite.$n.lock"; flock -n "$g" || busy=$((busy+1)); exec {g}>&-; done
fi
# The check and the start it counts are one step under adapt.lock: a shard's burst of offers sees each other's starts.
if [ "$adapt" = 1 ]; then
	exec 5>>adapt.lock; flock -w 20 5
	# Staged jobs that already wait for room get it first (gate_take); one more upload would only wait behind them.
	if jobs_short "${GPU_ROOM_WAIT_S:-25}"; then exec 5>&-; refused staged-wait; echo "BUSY adaptive: staged jobs already wait for room here ($busy run)"; exit 0; fi
	if av=$(adapt_check "$cost" 1 seats); then
		case $av in refuse*) exec 5>&-; adapt_log - "$av" "$busy" "$project"; echo "BUSY adaptive: $busy jobs run here, load $av"; exit 0 ;; esac
	elif [ "$slot" -gt "$slots" ]; then exec 5>&-; echo "BUSY all $slots suite slots (no load sample: the static count holds)"; exit 0; fi
fi
exec 6>/dev/null
if [ "$rt" = 1 ]; then
	got=
	for n in $(seq 1 "$rt_max"); do exec 6>>"rt.$n.lock"; if flock -n 6; then got=$n; break; fi; exec 6>/dev/null; done
	[ -n "$got" ] || { fair_mark suite "$who" realtime; refused realtime; echo "BUSY $rt_max real-time suites already run here"; exit 0; }
	# In mode 1 the gate before its start waits for that (share_take), and the others make room for it.
	[ "$adapt" = 1 ] || [ "$busy" -lt "$rt_busy" ] || { fair_mark suite "$who" realtime; echo "BUSY $busy jobs run here; a real-time suite starts below $rt_busy"; exit 0; }
	exec 4>>.gpu; flock -n 4 || { echo "BUSY a light GPU job (Chrome) runs here; a real-time suite waits"; exit 0; }; exec 4>&-
elif [ "$adapt" = 1 ] && [ "$busy" -ge "$rt_busy" ] && [ -n "$(jobs_rt)" ]; then
	fair_mark suite "$who" realtime; refused realtime; echo "BUSY a real-time suite runs here; at most $rt_busy jobs beside it"; exit 0
elif [ "$adapt" != 1 ] && [ "$busy" -ge "$rt_busy" ]; then
	for n in $(seq 1 "$rt_max"); do exec {g}>>"rt.$n.lock"; if ! flock -n "$g"; then exec {g}>&-; fair_mark suite "$who" realtime; echo "BUSY a real-time suite runs here; at most $rt_busy jobs beside it"; exit 0; fi; exec {g}>&-; done
fi
wsid=
for v in $(seq 1 "$variants"); do
	w=$project; [ "$v" -gt 1 ] && w="$project~$v"
	exec 7>>"suite/$w.lock"
	if flock -n 7; then wsid=$w; break; fi
	exec 7>&-
done
[ -n "$wsid" ] || { fair_mark suite "$who" copies; refused "copies=$variants"; echo "BUSY $variants copies of $project are already running here"; exit 0; }
avail=$(awk '/MemAvailable/ {print int($2/1048576)}' /proc/meminfo)
[ "$avail" -ge $((reserve + min_gb)) ] || {
	refused "memory=${avail}GB,needs=$min_gb+$reserve"
	total=$(awk '/MemTotal/ {print int($2/1048576)}' /proc/meminfo)
	echo "BUSY only $avail GB free; this job needs $min_gb GB (its recent peaks) and the box keeps $reserve GB$([ "$total" -lt $((reserve + min_gb)) ] && echo ". It can NEVER fit here ($total GB in total): lower GPU_SUITE_RESERVE_GB or send it to a bigger box")"; exit 0; }
# The start counts only once nothing below can refuse it any more: offers refused for memory, copies or real-time suites
# used to count as starts for the whole ramp and closed the box. adapt.lock (fd 5) is held from the check to here.
[ "$adapt" = 1 ] && { adapt_started seats; adapt_log seat "${av:-admit}" "$busy" "$project"; exec 5>&-; }
printf '%s\n' "$who" > "suite.$slot.who"
trap ': > ~/gpu/suite.'"$slot"'.who; plan_unnote; job_unnote; fair_clear suite "$who"' EXIT
plan_note "${GPU_EST_S:-300}"
# game.sh's parse pass lists scripts with `git ls-files`, which leaves out untracked
# files. The copy has no .git, so dev02 sends its list and this answers with it;
# without it game.sh would fall back to find and parse untracked scratch scripts too.
cat > suite/.shim/git <<'SHIM'
#!/bin/sh
if [ "$#" -eq 2 ] && [ "$1" = ls-files ] && [ "$2" = '*.gd' ] && [ -f "${GPU_LS_FILES:-}" ]; then exec cat "$GPU_LS_FILES"; fi
exec /usr/bin/git "$@"
SHIM
chmod +x suite/.shim/git
fair_clear suite "$who"
[ "$adapt" = log ] && { adapt_log admit "$(adapt_check "$cost" log)" "$busy" "$project"; adapt_started; }
# The box's lock is free again while dev02 stages the tree; share_take gets it back for the import and for the run.
share_park
echo "OK $wsid"
# An upload that never ends must not keep the seat (GPU_GO_WAIT_S, 3600).
read -r -t "${GPU_GO_WAIT_S:-3600}" go mode sibs || exit 0
[ "$go" = go ] || exit 0
list="$HOME/gpu/suite/$wsid.ls-files"
rm -f "$list"
if [ "$mode" = git ]; then cat > "$list"; else cat >/dev/null; fi
# The project lives at ws/<project>/<project> with its sibling repositories beside it
# (symlinks into the content-addressed store), so res://../<sibling> resolves as on dev02.
ws=$HOME/gpu/ws/$wsid
# Stamp the use (the stale-copy prune goes by this mtime) and drop copies nobody used for 2 days, in the
# background so the suite does not wait for a big rm; their locks are tested, ours is held.
mkdir -p "$ws"; touch "$ws"
( prune_stale 2 1 ) </dev/null >/dev/null 2>&1 6>&- 7>&- 9>&- {f}>&- &
find "$ws" -maxdepth 1 -type l -delete 2>/dev/null
for kv in ${sibs//,/ }; do
	[[ $kv == *=* ]] || continue
	n=${kv%%=*} v=${kv#*=}
	[ -d "$HOME/gpu/sib/$n/$v" ] && ln -sfn "$HOME/gpu/sib/$n/$v" "$ws/$n"
done
# Versions nobody asked for in a day go, always keeping the newest three.
for d in "$HOME"/gpu/sib/*/; do
	[ -d "$d" ] || continue
	find "$d" -mindepth 1 -maxdepth 1 -type d -name '[0-9a-f]*' -printf '%T@ %p\n' | sort -rn | tail -n +4 | cut -d' ' -f2- |
		while read -r old; do [ -n "$(find "$old/.complete" -mtime -1 2>/dev/null)" ] || rm -rf "$old"; done
done
cd "$ws/$project" || exit 3
# Logs of an earlier run in this workspace would be copied back as if they were this run's.
rm -rf .godot/test-logs
# kind=tool with dev02's file list: a throwaway repository of exactly those files, so `git ls-files [-co --exclude-standard]` answers as on dev02.
rm -rf .git
if [ "$kind" = tool ] && [ "$mode" = git ] && [ -s "$list" ]; then
	( /usr/bin/git init -q . && /usr/bin/git add -f --pathspec-from-file="$list" ) >/dev/null 2>&1 || rm -rf .git
fi
# kind=tool (2026-11-11): a repo tool script, not a suite. Stamp now; what the job changed comes back afterwards.
[ "$kind" = tool ] && : > "$ws/.tool-stamp"
# A tool job may change .godot (its own --import) with no import step here: the next job must not trust the old stamp.
[ "$kind" = tool ] && rm -f .godot/.gpu-imported
export XDG_RUNTIME_DIR=/run/user/$(id -u) GODOT=$HOME/gpu/bin/godot GPU_LS_FILES=$list
[ "$kind" = tool ] && unset GPU_LS_FILES
export PATH=$HOME/gpu/suite/.shim:$PATH
# All suites on a box share gpu-suites.slice; its MemoryMax is what they use now plus what the box has
# free beyond its reserve, so together they leave the reserve alone (the laptop owner's 4 GB).
scg=$(systemctl --user show gpu-suites.slice -p ControlGroup --value 2>/dev/null)
slice_cap() { # sets the slice's MemoryMax from what is free now; 1 = the reserve does not leave this job its min_gb
	cur=$(cat "/sys/fs/cgroup$scg/memory.current" 2>/dev/null || echo 0)
	cap=$(( ${cur:-0} / 1048576 + $(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo) - reserve * 1024 ))
	[ "$cap" -ge $(( ${cur:-0} / 1048576 + min_gb * 1024 )) ] || return 1
	systemctl --user set-property --runtime gpu-suites.slice MemoryMax="${cap}M" 2>/dev/null
	return 0
}
# The owner's own use can grow between the start gate and here. Lowering MemoryMax under what the suites already use makes
# the kernel OOM-kill them (21 of 39 shard jobs on the laptop, rc=143 with no output, 2026-11-14), and a silent floor of
# 1 GB did the same. So when the reserve no longer leaves this job its min_gb above current use, say so and give the job
# back (exit 75 = not taken, heavy queues it elsewhere); the cap is never set below what runs now.
# In mode 1 the job waits for the memory at its gate instead (gate_take).
if ! slice_cap && [ "${GPU_ADAPT_MODE:-0}" != 1 ]; then
	echo "gpu.sh: BUSY memory squeezed on $(hostname): suites use $(( ${cur:-0} / 1048576 )) MB, the box would drop under its ${reserve} GB reserve; job given back" >&2
	exit 75
fi
# in_slice <command...>: runs it in its own scope in that slice, capped at max_gb, without swap. $unit names the scope, so that
# job_flood can end exactly this job.
unit= flood=$HOME/gpu/suite/$wsid.flood; rm -f "$flood"
in_slice() { slice_cap || :; systemd-run --user --scope --quiet --collect ${unit:+--unit="$unit"} --slice=gpu-suites.slice -p MemoryMax="${max_gb}G" -p MemorySwapMax=0 -- "$@"; }
# job_flood <message>: this job's output passed GPU_LOG_MAX_MB; keep the reason and end its scope.
job_flood() {
	[ ! -e "$flood" ] || return 0
	echo "gpu.sh: $*" > "$flood"
	systemctl --user kill -s TERM "$unit.scope" 2>/dev/null; sleep 3; systemctl --user kill -s KILL "$unit.scope" 2>/dev/null
}
# log_watch <file or dir>: cap_dir in the background (pid in $lw); it holds none of this job's locks and not its ssh channel.
log_watch() {
	( for h in "${f:-}" "${il:-}" "${itl:-}" "${isl:-}"; do [ -z "$h" ] || exec {h}>&-; done
	  cap_dir "${GPU_LOG_MAX_MB:-200}" "$1" job_flood ) </dev/null >/dev/null 2>&1 5>&- 6>&- 7>&- 9>&- &
	lw=$!
}
log_unwatch() { { kill "$lw"; wait "$lw"; } 2>/dev/null; }
# stall_watch: ends a suite that hangs: GPU_STALL_S (600, 0 = never) seconds with under 1% of a core and no output or log
# write. 2026-12-24: two hung aw_selftest_aim_view (0.5% CPU) kept staging02 at load 2 up to their 2400 s limit while two
# exclusive jobs and 31 suites waited for them. A healthy suite that waits on its own clock uses 2-3%. Pid in $sw.
stall_watch() {
	( for h in "${f:-}" "${itl:-}"; do [ -z "$h" ] || exec {h}>&-; done
	  lim=${GPU_STALL_S:-600} cg= us=0 us0=0 since=$(date +%s); [ "$lim" != 0 ] || exit 0
	  while sleep "${GPU_STALL_POLL_S:-20}"; do
		now=$(date +%s)
		[ -n "$cg" ] || cg=$(systemctl --user show "$unit.scope" -p ControlGroup --value 2>/dev/null)
		us=$(awk '/^usage_usec/ {print $2}' "/sys/fs/cgroup$cg/cpu.stat" 2>/dev/null)
		[ -n "$cg" ] && [ -n "$us" ] || { since=$now; continue; }
		last=$(stat -c %Y "$oseen" .godot/test-logs .godot/test-logs/* 2>/dev/null | sort -n | tail -n 1)
		if [ "${last:-0}" -gt "$since" ] || [ $((us - us0)) -gt $(( (now - since + 1) * 10000 )) ]; then since=$now us0=$us; continue; fi
		[ $((now - since)) -lt "$lim" ] || { job_flood "this job hung: under 1% CPU and no output for $((now - since)) s (GPU_STALL_S, 0 = never); ended"; exit 0; }
	  done ) </dev/null >/dev/null 2>&1 5>&- 6>&- 7>&- 9>&- &
	sw=$!
}
# The class cache stays here between runs; a stale one reads as "Identifier not declared".
if [ "$kind" != tool ]; then
ilog=$HOME/gpu/suite/$wsid.import.log
# A class cache from before the GS rename lists Dot* classes (or an addon script is newer than it, `find -L` because
# addons are symlinks): a plain --import keeps it and the run dies with "Could not find type GSHumanoidFigure".
ccache=.godot/global_script_class_cache.cfg
if [ -f "$ccache" ] && { grep -q 'class": &"Dot' "$ccache" || [ -n "$(find -L addons -name '*.gd' -newer "$ccache" -print -quit 2>/dev/null)" ]; }; then
	echo "gpu.sh: stale class cache in $project, re-importing from scratch" >&2
	rm -f "$ccache" .godot/uid_cache.bin
fi
# Outputs a full disk cut short (import_heal) would load as "Unrecognized binary resource file" forever; drop them so this import rebuilds them.
n=$(import_heal .godot/imported); [ "${n:-0}" = 0 ] || echo "gpu.sh: $n cut-short import outputs in $wsid on $(hostname), re-importing them" >&2
# 2026-11-28 (fc-headless-net-1): on a loaded PH (load ~105 on 40 vCPUs) a cold FC import ran past `timeout 1800`, was
# killed at 27% of its reimport (textures first, the people_*.glb and rifle.glb scenes not yet written, uid_cache.bin not
# rebuilt), and the suite ran on it anyway: "people_*.glb missing" and "invalid UID" in headless_net/presentation/viewarms
# on PH only. Now the import's exit code is checked and every *.import's dest_files must exist afterwards; an import cut
# short is run again (Godot resumes it: finished outputs are kept) up to GPU_IMPORT_TRIES times (default 3, 0 = until
# complete), each bounded by GPU_IMPORT_TIMEOUT seconds (default 1800, 0 = no limit). Still incomplete: the workspace is
# marked (.godot/.gpu-import-incomplete, so SEED_WS never copies it on) and the job is given back (75), never run broken.
imark=.godot/.gpu-import-incomplete
itimeout=${GPU_IMPORT_TIMEOUT:-1800} itries=${GPU_IMPORT_TRIES:-3} itry=0
# 2026-11-28 (fc-headless-net-1, part 2): a shard sends every suite of one tree to the box at once, each in its own
# workspace (<project>~N), and SEED_WS only helps when a complete copy already exists, so on a cold box all of them
# imported the same ~10k assets from scratch side by side (15 FC imports, load 158 on PH), and none finished in 1800 s.
# The workspace is marked incomplete while its import runs, so neither SEED_WS nor this step takes outputs from it
# half-done. Outputs this workspace lacks are hard-linked from a complete sibling workspace of the project (Godot
# replaces a file by rename, so a reimport here never touches the sibling's copy) and the import only redoes what differs.
# 2026-11-29: worktrees of one repo each have their own directory name, so sibling seeding and the cold lock below are
# keyed by the game's config/name in project.godot (Godot checks each source's md5 against the linked .md5, so a
# changed asset is still re-imported).
#
# 2026-12-15 (weapon-polish-loop-1, #21928): the per-game lock (suite/import.<game>.lock) was held for EVERY import, warm
# ones too, so 25 FC jobs queued on PH behind one import at a time (40 s for a no-op import, ~3 min for a new worktree's
# md5 scan), the oldest 29 min, with the box at load 4 on 40 cores; each copy (~N) of an identical tree imported again.
# Now:
# - every import is stamped with the identity of what it was built from (.godot/.gpu-imported: md5 of the synced tree
#   as tree_hash lists it, the sibling versions and the godot binary). A job whose workspace already carries the stamp of
#   its tree skips the import outright, and one whose tree another complete workspace already imported clones that
#   .godot (outputs hard-linked) instead of importing (GPU_IMPORT_REUSE=0 turns both off);
# - jobs of one tree wait for each other on suite/import.<game>.<tree>.lock, so the first imports and the rest clone;
# - only a cold import (no complete workspace of the game on the box yet: the 2026-11-28 stampede) takes the per-game
#   lock; a warm one (a complete sibling to link from) imports beside others, capped by the host-wide slots alone, and
#   a cold waiter turns warm the moment the running cold import completes. Waits poll, so no fd is held while waiting.
# None of these locks can go stale: they are flocks, released when the holder dies (the orphan watcher ends a job's
# group within ~15 s of its ssh going).
istamp=.godot/.gpu-imported
ireuse=${GPU_IMPORT_REUSE:-1}
iname=$(sed -n 's/^config\/name="\(.*\)"$/\1/p' project.godot 2>/dev/null | head -1)
ikey=$(printf '%s' "${iname:-$project}" | tr -c 'A-Za-z0-9._-' _)
# Directories count without their mtime: what lands in them (.godot, a clone, logs) is not the tree. *.import files count
# by content, not mtime: agents re-importing the shared checkouts FC links (fc-dm-maps, gs-audio: ~17k .import files)
# rewrite them unchanged every few minutes, which made every upload a new key (PH, 2026-12-15). ~1 s on FC.
# The stamp holds two keys: line 1 the tree AFTER the import, line 2 the tree it started from. The import itself rewrites
# the *.import files of linked shared checkouts (path= carries the md5 of the res:// path, which differs from the project
# that last imported them locally), so the tree an import leaves is not the tree it was given. Only line 1 means "nothing
# to import": line 2 alone would leave .import files pointing at outputs that do not exist here.
import_tkey() {
	{ printf 'sibs %s\n' "$sibs"; stat -Lc 'godot %s %Y' "$GODOT" 2>/dev/null
	  LC_ALL=C find -L . \( -type d \( -name '.godot*' -o -name .git -o -name screenshots \) \) -prune -o -type d -printf 'd %m %P\n' \
		-o -type f -name '*.import' -printf 'i %m %s %P\n' -o -printf '%y %m %s %T@ %P\n' 2>/dev/null | LC_ALL=C sort
	  LC_ALL=C find -L . \( -type d \( -name '.godot*' -o -name .git -o -name screenshots \) \) -prune -o -type f -name '*.import' -print0 2>/dev/null \
		| LC_ALL=C sort -z | xargs -0r cat 2>/dev/null
	} | md5sum | cut -c1-32
}
tkey=$(import_tkey)
iwait=${GPU_IMPORT_LOCK_WAIT:-3600}; iend=$(( $(date +%s) + iwait ))
iwait_left() { [ "$iwait" = 0 ] || [ "$(date +%s)" -lt "$iend" ]; }
# import_sib: the best complete workspace of this project or game other than ours (for linking outputs): the first that
# carries an import's stamp, else the one with the most outputs. 2026-12-24: any with an .godot/imported directory did, so
# a workspace that itself only waited for its import (an empty one) was linked from, and FC reimported all 22,668 assets.
import_sib() {
	local sd sws pg c best= most=0 list=("$HOME/gpu/ws/$project/$project" "$HOME/gpu/ws/$project"~*/"$project")
	if [ -n "$iname" ]; then
		for pg in $(ls -td "$HOME"/gpu/ws/*/*/.godot/imported 2>/dev/null); do
			sd=${pg%/.godot/imported}
			case $sd in "$HOME/gpu/ws/$project/$project"|"$HOME/gpu/ws/$project"~*/"$project") continue ;; esac
			grep -qxF "config/name=\"$iname\"" "$sd/project.godot" 2>/dev/null && list+=("$sd")
		done
	fi
	for sd in "${list[@]}"; do
		sws=${sd%/*}
		[ "$sws" != "$ws" ] && [ -d "$sd/.godot/imported" ] && [ -f "$sd/.godot/global_script_class_cache.cfg" ] && [ ! -e "$sd/.godot/.gpu-import-incomplete" ] || continue
		[ ! -s "$sd/.godot/.gpu-imported" ] || { echo "$sd"; return 0; }
		c=$(ls -U "$sd/.godot/imported" 2>/dev/null | wc -l)
		[ "$c" -le "$most" ] || { best=$sd most=$c; }
	done
	[ -n "$best" ] && echo "$best"
}
# import_fit <cache> [<project dir it is from>]: writes Godot's scan cache (.godot/editor/filesystem_cache10) for this tree
# from <cache>, ours or a sibling's, and prints how many imported assets Godot must still test. Godot trusts an entry only
# when the asset's and its .import file's mtimes are the cached ones; every upload and worktree has other .import mtimes,
# so each import read and hashed all of FC's 22,668 assets and their outputs again (16-55 min on ph's disk, 2026-12-24)
# although 98% were unchanged. Here an entry whose .import file has the cached md5, whose asset has the cached mtime (and,
# from a sibling, its size) and whose outputs all exist gets our .import mtime; any other gets 0 and is tested. A
# sibling's script entries are left out, so the classes are always read from this tree.
import_fit() {
	command -v python3 >/dev/null || { echo 0; return 0; }
	python3 -I - "$1" "${2:-}" <<'PY'
import hashlib, os, re, sys
src, sib = sys.argv[1:]
out = ".godot/editor/filesystem_cache10"
dest = re.compile(rb'^dest_files=\[(.*)\]\s*$', re.M)
total = 0
for d, dirs, files in os.walk(".", followlinks=True):
	if ".gdignore" in files:
		dirs[:] = []
		continue
	dirs[:] = [x for x in dirs if not x.startswith(".")]
	total += sum(f.endswith(".import") for f in files)
try:
	have = set(os.listdir(".godot/imported"))
	lines = open(src, encoding="utf-8", errors="surrogateescape").read().split("\n")
except OSError:
	print(total); sys.exit()
def there(p):
	return p[16:] in have if p.startswith(".godot/imported/") and "/" not in p[16:] else os.path.exists(p)
def trusted(rel, f):
	info = f[7].split("<>")
	if len(info) < 7 or f[5] != "1":
		return 0
	try:
		st = os.stat(rel)
		if int(st.st_mtime) != int(f[3]) or sib and os.stat(os.path.join(sib, rel)).st_size != st.st_size:
			return 0
		with open(rel + ".import", "rb") as h:
			t = h.read()
			mt = int(os.fstat(h.fileno()).st_mtime)
	except (OSError, ValueError):
		return 0
	if hashlib.md5(t).hexdigest() != info[5]:
		return 0
	m = dest.search(t)
	if m and not all(there(p.decode("utf-8", "replace")) for p in re.findall(rb'"res://([^"]+)"', m.group(1))):
		return 0
	return mt
d, ok, new = "", 0, []
for l in lines:
	if l.startswith("::"):
		d = l[2:].split("::")[0]
	else:
		f = l.split("::")
		if len(f) >= 8 and d.startswith("res://"):
			if sib and f[1] == "GDScript":
				continue
			if f[4] != "0":
				mt = trusted(os.path.join(d[6:], f[0]), f)
				ok += mt > 0
				f[4] = str(mt)
				l = "::".join(f)
	new.append(l)
os.makedirs(os.path.dirname(out), exist_ok=True)
tmp = out + ".fit"
with open(tmp, "w", encoding="utf-8", errors="surrogateescape", newline="") as h:
	h.write("\n".join(new))
os.replace(tmp, out)
print(max(0, total - ok))
PY
}
# import_link: hard-links the outputs we lack from $isd and fits the scan cache; $todo = assets left to test.
import_link() {
	local before own=.godot/editor/filesystem_cache10
	if [ -n "$isd" ]; then
		before=$(ls -U .godot/imported | wc -l)
		cp -aln "$isd/.godot/imported/." .godot/imported/ 2>/dev/null
		n=$(import_heal .godot/imported)
		echo "gpu.sh: linked $(( $(ls -U .godot/imported | wc -l) - before )) import outputs into $wsid from ${isd#$HOME/gpu/ws/} on $(hostname)$([ "${n:-0}" = 0 ] || echo ", dropped $n cut short")" >&2
	fi
	todo=$(import_fit "$own")
	if [ -n "$isd" ] && [ -s "$isd/$own" ] && { [ ! -s "$own" ] || [ "${todo:-0}" -gt "$iheavy" ]; }; then todo=$(import_fit "$isd/$own" "$isd"); fi
}
# import_clone: replaces this workspace's .godot by a copy of a complete one stamped with our tree, before or after its
# import (outputs hard-linked, the rest copied). From a "before" match the source's *.import files come too (they are what
# the import would write here) and our tree must then be the source's "after" key. The source's small files are listed
# before and after the copy: a job there rewriting them meanwhile (game.sh's own import) or a new tree arriving there
# throws the copy away.
import_clone() {
	[ "$ireuse" != 0 ] || return 1
	local st sg sws tmp snap n spost spre
	for st in "$HOME"/gpu/ws/*/*/.godot/.gpu-imported; do
		sg=${st%/.gpu-imported}
		{ read -r spost; read -r spre; } 2>/dev/null < "$st" || continue
		[ "$sg" != "$PWD/.godot" ] && { [ "$spost" = "$tkey" ] || [ "$spre" = "$tkey" ]; } && [ -f "$sg/global_script_class_cache.cfg" ] && [ ! -e "$sg/.gpu-import-incomplete" ] || continue
		if [ "$spost" != "$tkey" ]; then
			# Links inside a workspace point at its own sibling copies (../fc-dm-maps), so this writes only here.
			(cd "${sg%/.godot}" && LC_ALL=C find -L . \( -type d \( -name '.godot*' -o -name .git -o -name screenshots \) \) -prune -o -type f -name '*.import' -print0 2>/dev/null |
				xargs -0r cp --parents -t "$OLDPWD") 2>/dev/null || continue
			[ "$(import_tkey)" = "$spost" ] || continue
		fi
		snap=$(cd "$sg" && find . \( -path ./imported -o -path ./test-logs \) -prune -o -printf '%y %s %T@ %P\n' 2>/dev/null | LC_ALL=C sort | md5sum)
		tmp=.godot-clone.$$; rm -rf "$tmp"; mkdir -p "$tmp" || return 1
		if (cd "$sg" && find . -mindepth 1 -maxdepth 1 ! -name imported ! -name test-logs ! -name .gpu-imported ! -name .gpu-import-incomplete -exec cp -a --reflink=auto {} "$OLDPWD/$tmp/" \;) 2>/dev/null &&
		   { cp -al "$sg/imported" "$tmp/imported" 2>/dev/null || { rm -rf "$tmp/imported"; cp -a --reflink=auto "$sg/imported" "$tmp/imported"; }; } &&
		   [ "$(head -1 "$st" 2>/dev/null)" = "$spost" ] && [ ! -e "$sg/.gpu-import-incomplete" ] &&
		   [ "$(cd "$sg" && find . \( -path ./imported -o -path ./test-logs \) -prune -o -printf '%y %s %T@ %P\n' 2>/dev/null | LC_ALL=C sort | md5sum)" = "$snap" ]; then
			n=$(import_heal "$tmp/imported")
			if [ "${n:-0}" = 0 ]; then
				printf '%s\n%s\n' "$spost" "$tkey" > "$tmp/.gpu-imported"
				rm -rf ".godot-old.$$"; mv -T .godot ".godot-old.$$" 2>/dev/null
				if mv -T "$tmp" .godot; then
					( rm -rf ".godot-old.$$" ) </dev/null >/dev/null 2>&1 6>&- 7>&- 9>&- {f}>&- &
					sws=${sg%/.godot}; echo "gpu.sh: import skipped in $wsid on $(hostname): cloned .godot of the same tree from ${sws#$HOME/gpu/ws/}" | tee "$ilog" >&2
					return 0
				fi
				mv -T ".godot-old.$$" .godot 2>/dev/null
			fi
		fi
		rm -rf "$tmp"
	done
	return 1
}
idone=0
if [ "$ireuse" != 0 ] && [ "$(head -1 "$istamp" 2>/dev/null)" = "$tkey" ] && [ ! -e "$imark" ] && [ -f "$ccache" ] && [ "${n:-0}" = 0 ]; then
	idone=1; echo "gpu.sh: import skipped in $wsid on $(hostname): its .godot is already the import of this tree" | tee "$ilog" >&2
fi
if [ "$idone" = 0 ]; then
# The incomplete marker goes on when the import starts (import_once): set here, a job that only waited made its good copy
# useless to link from, and the others of its game took it for a cold one (2026-12-23).
mkdir -p .godot/imported; rm -f "$istamp"; [ "${n:-0}" = 0 ] || : > "$imark"
it0=$(date +%s)
exec {itl}>>"$HOME/gpu/suite/import.$ikey.$tkey.lock"
while ! flock -n "$itl"; do
	iwait_left || { echo "gpu.sh: BUSY another import of this $project tree on $(hostname) is still running after ${iwait}s; job given back" >&2; exit 75; }
	sleep 3
done
import_clone && idone=1
fi
if [ "$idone" = 0 ]; then
# Cold (no complete workspace of the game yet): one import per game at a time. A waiter goes on as soon as the running
# cold import completes, linking its outputs. 2026-11-29: past the wait the job is given back, never imported beside.
exec {il}>>"$HOME/gpu/suite/import.$ikey.lock"
isd=$(import_sib)
if [ -z "$isd" ]; then
	while ! flock -n "$il"; do
		isd=$(import_sib) && break
		iwait_left || { echo "gpu.sh: BUSY another import of $project on $(hostname) is still running after ${iwait}s; job given back" >&2; exit 75; }
		sleep 5
	done
	[ -n "$isd" ] || isd=$(import_sib)
fi
# 2026-11-29: a host-wide slot count caps imports across all projects: GPU_IMPORT_SLOTS at a time (default 4, 0 = no
# cap; 2026-12-15: a fifth of the box's CPUs when that is more, 8 on PH's 40), each slot a suite/importslot.<n>.lock,
# waited for up to GPU_IMPORT_LOCK_WAIT s like the locks above. The slot fd is held until the import ends.
# 2026-12-23: in adaptive mode 1 there is no such count: each import passes the gate (share_take), where the box's CPU and
# memory decide. The 8 slots held ph at 45% CPU with 43 jobs waiting.
# 2026-12-24: but an import that must test more than GPU_IMPORT_HEAVY_N (2000) assets reads gigabytes; eight side by side on
# ph's one spinning disk took 16-55 min each. In mode 1 those alone share GPU_IMPORT_HEAVY_SLOTS (3) slots.
iheavy=${GPU_IMPORT_HEAVY_N:-2000} todo=0
import_link
icpu=$(( $(nproc 2>/dev/null || echo 4) / 5 )); [ "$icpu" -gt 4 ] || icpu=4
[ "${GPU_ADAPT_MODE:-0}" != 1 ] || { icpu=0; [ "${todo:-0}" -le "$iheavy" ] || icpu=${GPU_IMPORT_HEAVY_SLOTS:-3}; }
islots=${GPU_IMPORT_SLOTS:-$icpu}; isl=
if [ "$islots" != 0 ]; then
	while [ -z "$isl" ]; do
		for k in $(seq 1 "$islots"); do
			exec {isl}>>"$HOME/gpu/suite/importslot.$k.lock"
			flock -n "$isl" && break 2
			exec {isl}>&-; isl=
		done
		iwait_left || { echo "gpu.sh: BUSY no import slot on $(hostname) after ${iwait}s; job given back" >&2; exit 75; }
		sleep 5
	done
fi
# A sibling may have finished while this one waited for its slot.
if [ -n "$isl" ] && [ "${todo:-0}" -gt "$iheavy" ] && [ $(( $(date +%s) - it0 )) -gt 20 ]; then isd=$(import_sib); import_link; fi
echo "gpu.sh: importing $wsid on $(hostname) after $(( $(date +%s) - it0 ))s waiting ($([ -n "$isd" ] && echo "warm, linking ${isd#$HOME/gpu/ws/}" || echo cold), $todo assets to test)" >&2
# One godot import under the box's lock; between two of them a waiting GPU job gets its start.
import_once() {
	share_take "${GPU_IMPORT_EST_S:-300}" "$who" import "$(( min_gb > 2 ? min_gb : 2 ))" "$itimeout" || exit 75
	: > "$imark"
	unit=gpu-job-$$-$RANDOM; : > "$ilog"; log_watch "$ilog"
	in_slice nice -n 5 timeout -k 30 "$itimeout" "$GODOT" --headless --path . --import >"$ilog" 2>&1 </dev/null 6>&- 7>&- 9>&- {f}>&- {il}>&- {itl}>&-
	irc=$?
	log_unwatch
	share_park
	if [ -s "$flood" ]; then cat "$flood" >&2; tail -n 3 "$ilog" | cut -c1-300 >&2; echo "__GPU_SUITE_RC=67"; exit 0; fi
}
while :; do
	itry=$((itry + 1))
	import_once
	# A stale class cache (a script gained a class_name or a member since the last run here) reads as
	# "Could not resolve external class member"; one import over a cleared cache fixes it, so retry once.
	if grep -qE 'SCRIPT ERROR|Parse error|Could not resolve' "$ilog"; then
		rm -f .godot/global_script_class_cache.cfg .godot/uid_cache.bin
		import_once
	fi
	grep -qE 'SCRIPT ERROR|Parse error|Could not resolve' "$ilog" && break
	n=$(import_heal .godot/imported)
	miss=$(import_missing .)
	# The stamp goes on before the marker comes off, so a clone never sees a complete .godot without it.
	if [ "$irc" = 0 ] && [ "${n:-0}" = 0 ] && [ "${miss:-0}" = 0 ]; then printf '%s\n%s\n' "$(import_tkey)" "$tkey" > "$istamp"; rm -f "$imark"; break; fi
	: > "$imark"
	import_fit .godot/editor/filesystem_cache10 >/dev/null  # an entry whose output is missing is tested again
	echo "gpu.sh: import of $project on $(hostname) incomplete after try $itry (rc=$irc$([ "$irc" = 124 ] && echo ", timed out after ${itimeout}s"), $miss outputs missing, $n cut short, load $(cut -d' ' -f1 /proc/loadavg))" >&2
	if [ "$itries" != 0 ] && [ "$itry" -ge "$itries" ]; then
		echo "gpu.sh: BUSY the import of $project on $(hostname) is still incomplete after $itry tries; kept for the next job here to resume, job given back" >&2
		exit 75
	fi
done
echo "gpu.sh: imported $wsid on $(hostname) in $(( $(date +%s) - it0 ))s from the first wait" >&2
exec {il}>&-; [ -z "$isl" ] || exec {isl}>&-
fi
[ -z "${itl:-}" ] || exec {itl}>&-
# A parse error only shows as a suite hung until its timeout; stop here and say it.
if grep -qE 'SCRIPT ERROR|Parse error|Could not resolve' "$ilog"; then
	echo "gpu.sh: import of $project failed on the box:"
	grep -E -A2 'SCRIPT ERROR|Parse error|Could not resolve class' "$ilog" | head -15
	echo "__GPU_SUITE_RC=1"; exit 0
fi
# The disk filled (or the import was killed) while it wrote: the suite would load the cut-short files. They are removed
# now, so the next import here rebuilds them; this job goes back to the queue rather than run on a broken import.
n=$(import_heal .godot/imported)
if [ "${n:-0}" != 0 ]; then
	echo "gpu.sh: BUSY the import on $(hostname) wrote $n cut-short files ($(df -BG --output=avail . 2>/dev/null | tail -1 | tr -d ' ') free); removed, job given back" >&2
	exit 75
fi
fi
[ "$kind" = tool ] && export PATH=$HOME/gpu/bin:$PATH
while [[ ${1:-} =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do export "$1"; shift; done
# kind=parse (hv shard's parse pass): game.sh's own parse_all over the imported copy; the file list comes from the git shim.
PARSE_BOX='RED= GRN= OFF=; eval "$(sed -n "/^PARSE_NOISE=/,/^}/p" game.sh)"; parse_all; f=$?; [ "$f" = 0 ] && echo "  ok   every script parses"; exit "$f"'
if [ "$kind" = godot ]; then set -- "$GODOT" "$@"; elif [ "$kind" = tool ]; then :; elif [ "$kind" = parse ]; then set -- bash -c "$PARSE_BOX" _; else set -- ./game.sh "$@"; fi
# The job runs under a small bash in the same scope that reports the scope's peak memory and CPU time
# when it ends (the numbers SUITE_SLOTS/SUITE_MAX_GB are tuned from): a "__GPU_STATS" line for dev02 and
# a row in ~/gpu/suite/stats.tsv here. timeout's TERM is passed on to the job.
share_take "${GPU_EST_S:-300}" "$who" run "$min_gb" "$limit" || exit 75
t0=$(date +%s) out=0 outmax=$(( ${GPU_LOG_MAX_MB:-200} * 1048576 ))
unit=gpu-job-$$-$RANDOM; log_watch .godot/test-logs
oseen=$HOME/gpu/suite/$wsid.seen osec=; : > "$oseen"; sw=; [ "$kind" = tool ] || stall_watch
in_slice nice -n 5 timeout -k 30 "$limit" bash -c '
	cg=/sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)
	trap "kill -TERM \$c 2>/dev/null" TERM INT HUP
	"$@" & c=$!
	wait $c; rc=$?
	while kill -0 $c 2>/dev/null; do wait $c; rc=$?; done
	pk=$(cat "$cg/memory.peak" 2>/dev/null || echo 0); us=$(awk "/^usage_usec/ {print \$2}" "$cg/cpu.stat" 2>/dev/null)
	ok=$(awk "/^oom_kill / {print \$2}" "$cg/memory.events" 2>/dev/null)
	echo "__GPU_STATS peak_mb=$((pk / 1048576)) cpu_s=$(( ${us:-0} / 1000000 )) oom_kill=${ok:-0}"
	exit $rc' _ "$@" </dev/null 6>&- 7>&- 9>&- {f}>&- 2>&1 | while IFS= read -r -n 1000000 line; do
		if [[ $line == __GPU_STATS* ]]; then
			line="$line wall_s=$(( $(date +%s) - t0 ))"
			printf '%s\t%s\t%s\t%s\n' "$(date +%FT%T)" "$wsid" "${line#__GPU_STATS }" "$*" >> "$HOME/gpu/suite/stats.tsv"
		fi
		printf '%s\n' "$line"
		[ "$SECONDS" = "$osec" ] || { osec=$SECONDS; : > "$oseen"; }
		out=$((out + ${#line} + 1))
		if [ "$outmax" != 0 ] && [ "$out" -gt "$outmax" ]; then
			job_flood "this job printed more than ${GPU_LOG_MAX_MB:-200} MB (GPU_LOG_MAX_MB, 0 = no limit); ended. It repeated: ${line:0:200}"; break
		fi
	done
rc=${PIPESTATUS[0]}
log_unwatch
[ -z "$sw" ] || { kill "$sw"; wait "$sw"; } 2>/dev/null
# rc 67: ended for its output, 124: for its time (timeout -k gives 137 when the job ignored TERM). Neither is worth a retry elsewhere.
if [ -s "$flood" ]; then rc=67; cat "$flood"; rm -f "$flood"
elif { [ "$rc" = 124 ] || [ "$rc" = 137 ]; } && [ $(( $(date +%s) - t0 )) -ge "$limit" ]; then rc=124; echo "gpu.sh: ended after its time limit of $limit s on $(hostname)"; fi
# kind=tool: the files the job wrote (newer than the stamp), for dev02 to copy back. Not addons (but an addon's native/bin,
# which dev02 takes only from its native build.sh job), .godot, .git. find does not follow the links to sibling addons.
if [ "$kind" = tool ]; then
	find . -type f -newer "$ws/.tool-stamp" -not -path './.godot/*' -not -path './.git/*' -not \( -path './addons/*' -not -path './addons/*/native/bin/*' \) -not -path './.stores/*' -printf '%P\n' 2>/dev/null | head -n 20001 > "$HOME/gpu/suite/$wsid.changed"
fi
# A hung or failed suite often has only the engine's real message in its log.
if [ "$rc" -ne 0 ]; then
	grep -hE -A2 'SCRIPT ERROR|Parse error|Could not resolve class' .godot/test-logs/*.log 2>/dev/null | head -15
fi
# Snapshot the logs while this job still holds the workspace lock: once the lock is gone, the next job
# of the same worktree takes the workspace and wipes .godot/test-logs before dev02 has copied them back
# (2026-11-11: hv shard merge jobs failed with "every shard's log is there" missing).
if [ "${kind:-game}" = game ] && [ -d .godot/test-logs ]; then
	find "$HOME/gpu/logs" -mindepth 1 -maxdepth 1 -mtime +1 -exec rm -rf {} + 2>/dev/null
	snap="$HOME/gpu/logs/$wsid.$$"
	mkdir -p "$snap" && cp -a .godot/test-logs/. "$snap/" && echo "__GPU_LOGS=$snap"
fi
echo "__GPU_SUITE_RC=$rc"
EOF

# What the current box (set_box) can take right now, as one line: "<free> <total> <free GB> <state> <util>" (util: one
# token from util_now, cpu/load/gpu/vram; callers that read four fields must name a fifth). state cpu = adaptive mode
# and no CPU headroom.
# state is ok, mem (free slots but not the memory beyond the reserve), gpu (an exclusive GPU job holds it), gate (one is waiting), reserved (one has picked it, reserve_state), person (the desktop
# guard), or full. Used to send a job to the box with the most room, and by `capacity`/`status`.
box_capacity() {
	"${SSHQ[@]}" "bash -c $(printf '%q' "${ADAPT_ENV:-}"$'\n'"$GUARD_FN"$'\n''cd ~/gpu 2>/dev/null || { echo "0 0 0 nodir"; exit 0; }
slots=$1 guard=$2 reserve=$3 need=$4 adapt=$5 cost=$6; free=0; state=ok
# 2026-12-05: a dead disk under ~/gpu (PH sdb I/O errors) made every lock open fail, which read as state gpu, 0/64
# slots and blank running lines. A failing write probe is state io: the box is out, not busy.
: >> .lock 2>/dev/null || { echo "0 $slots 0 io"; exit 0; }
for n in $(seq 1 "$slots"); do [ -e "suite.$n.lock" ] || { free=$((free+1)); continue; }; exec {f}>>"suite.$n.lock"; flock -n "$f" && free=$((free+1)); exec {f}>&-; done
avail=$(awk '"'"'/MemAvailable/ {print int($2/1048576)}'"'"' /proc/meminfo)
# Free slots the memory beyond the reserve can also feed (a suite needs ~need GB to start).
room=$(( (avail - reserve) / need )); [ "$room" -ge 0 ] || room=0
[ "$free" -le "$room" ] || { free=$room; [ "$free" = 0 ] && state=mem; }
# Adaptive mode: the slots up to the ceiling that the CPU headroom can also feed (adapt_room; no sample = slots alone).
if [ "$adapt" = 1 ] && [ "$state" = ok ] && cpu_room=$(adapt_room "$cost") && [ "$free" -gt "$cpu_room" ]; then
	free=$cpu_room; [ "$free" = 0 ] && state=cpu
fi
if [ "$adapt" = 1 ] && [ "$state" = ok ] && jobs_short "${GPU_ROOM_WAIT_S:-25}"; then free=0 state=cpu; fi
exec 9>>.lock; flock -n -s 9 || state=gpu
[ $state = ok ] && ! flock -n .gate true && state=gate
if [ "${GPU_PLAN:-0}" = 1 ]; then [ $state != ok ] || plan_fits 60 || state=reserved
elif [ $state = ok ] && [ "$adapt" = 1 ] && [ "$(reserve_state)" = hold ]; then state=reserved; fi
[ $state = ok ] && [ "$guard" = 1 ] && person_here && state=person
[ $state = ok ] && [ "$free" = 0 ] && state=full
[ $state = ok ] || free=0
echo "$free $slots $avail $state $(util_now)"') _ $SCAN_SLOTS $DESKTOP_GUARD $SUITE_RESERVE_GB $SUITE_MIN_GB $ADAPT $ADAPT_COST" 2>/dev/null || echo "0 0 0 down"
}

# Makes ws/<project>/<project> on a box before the first copy, and for a worktree whose
# workspace has no .godot yet, seeds it with a copy of the repository's .godot (the main
# checkout's workspace, else the newest workspace of another worktree of the same repo):
# a cold import of game-fatal-contact is ~3 min and ~600 MB per new worktree, the copy makes it
# incremental. .godot/imported is hard-linked, the rest copied: Godot writes every file to a temporary
# and renames it into place (FileAccessUnix, import_heal's <file>-XXXXXX), so a reimport in one copy
# replaces its own link and never touches the other copies, and up to SUITE_VARIANTS+1 copies of a
# worktree share one ~1.8 GB import cache instead of each holding its own (PH filled its disk with
# them, 2026-11-27). The source is skipped while a suite holds its lock, and the class/uid caches are
# dropped so the import that REMOTE_SUITE runs first rebuilds them for this tree. Never fails the offer.
# A 4th argument is another destination, relative to ~/gpu: `run` seeds godot/<project> with it (2026-11-27). Before, a run
# of a worktree PH had never run imported every asset cold into godot/<project> (30+ min for FC at PH's load, past the
# bench's setup timeout) even when a suite workspace of the same worktree or repo held a finished import.
read -r -d '' SEED_WS <<'EOF' || true
set -u
project=$1 repo=$2 wsid=${3:-$1} dst=${4:-}
cd ~/gpu 2>/dev/null || exit 1
if [ -n "$dst" ]; then
	mkdir -p "$dst" suite || exit 1
else
	dst=ws/$wsid/$project
	mkdir -p "$dst" suite || exit 1
	[ -n "$repo" ] && printf '%s\n' "$repo" > "ws/$wsid/.repo"
fi
[ -e "$dst/.godot" ] && exit 0
# Sources, best first: this worktree's own first workspace (a second copy, ~N, of the same tree imports
# almost nothing), the repository's main checkout, the newest workspace of the same repository. A
# workspace's inner directory is its name without the ~N. Each is skipped while a suite holds its lock.
cands=
[ "$wsid" != "$project" ] && cands=$project
if [ -n "$repo" ]; then
	cands="$cands $repo $(ls -td ws/*/.repo 2>/dev/null | while read -r m; do
		p=${m#ws/}; p=${p%/.repo}; [ "$(cat "$m" 2>/dev/null)" = "$repo" ] && echo "$p"; done)"
fi
src=
for p in $cands; do
	[ "$p" != "$wsid" ] || continue
	[ -f "ws/$p/${p%%~*}/.godot/global_script_class_cache.cfg" ] || continue
	# A workspace whose import was cut short (REMOTE_SUITE's marker) would hand its gaps on to this one.
	[ ! -e "ws/$p/${p%%~*}/.godot/.gpu-import-incomplete" ] || continue
	# 2026-12-24: nor one whose own import has not run yet (no outputs).
	[ -n "$(ls -U "ws/$p/${p%%~*}/.godot/imported" 2>/dev/null | head -n 1)" ] || continue
	exec 6>>"suite/$p.lock"
	if flock -n 6; then src=$p; break; fi
	exec 6>&-
done
[ -n "$src" ] || exit 0
tmp=$dst/.godot-seed.$$
rm -rf "$tmp"
sg=ws/$src/${src%%~*}/.godot
if mkdir -p "$tmp" && (cd "$sg" && find . -mindepth 1 -maxdepth 1 ! -name imported -exec cp -a --reflink=auto {} "$OLDPWD/$tmp/" \;) 2>/dev/null \
	&& { [ ! -d "$sg/imported" ] || cp -al "$sg/imported" "$tmp/imported" 2>/dev/null || { rm -rf "$tmp/imported"; cp -a --reflink=auto "$sg/imported" "$tmp/imported"; }; }; then
	rm -rf "$tmp/test-logs" "$tmp/global_script_class_cache.cfg" "$tmp/uid_cache.bin" "$tmp/.gpu-import-incomplete" "$tmp/.gpu-imported"
	# Never pass on an output a full disk cut short in the source (import_heal, from GUARD_FN).
	n=$(import_heal "$tmp/imported"); [ "${n:-0}" = 0 ] || echo "gpu.sh: dropped $n cut-short import outputs from $src's .godot before seeding $wsid" >&2
	mv -T "$tmp" "$dst/.godot" 2>/dev/null && echo "gpu.sh: seeded $wsid's .godot on this box from $src" >&2
fi
rm -rf "$tmp"
exit 0
EOF

# Failed copies of a worktree to a box (2026-11-08): after GPU_COPY_FAIL_MAX (5) failed rsyncs of THIS job
# (worktree + command) to a box, that box is not offered the job again. State is a file per box, job and submission in
# $HEAVY_DIR, because heavy runs a fresh `offer` every 15 s. A successful copy resets the count.
# The submission is the process that calls `offer` (heavy: pid + start time), so a new one starts at 0 (gpu-copyfail-stale-1).
# The job is the `offer` command line (JOB_ARGS): offer_on bumped with its own unwrapped arguments while `offer` counted the
# command line, so the two keys never met and no box was ever blocked (fixed 2026-11-15). A count is one read of the file:
# another job may empty or remove it at any moment.
job_hash() { printf '%s\n' "${PROJ_DIR:-$PWD}|$*" | md5sum | cut -c1-16; }
submission_id() { printf '%s-%s' "$PPID" "$(sed 's/.*) //' "/proc/$PPID/stat" 2>/dev/null | cut -d' ' -f20)"; }
copyfail_file() { local b=$1; shift; printf '%s/gpu-copyfail.%s.%s.%s' "${HEAVY_DIR:-/var/tmp/heavy}" "$b" "$(job_hash "$@")" "$(submission_id)"; }
copyfail_count() { local n; n=$(cat "$(copyfail_file "$@")" 2>/dev/null) || n=0; [[ $n =~ ^[0-9]+$ ]] || n=0; echo "$n"; }
copyfail_bump() { local f n; f=$(copyfail_file "$@"); n=$(copyfail_count "$@"); mkdir -p "$(dirname "$f")"; echo $((n + 1)) >"$f"; }
copyfail_reset() { rm -f "$(copyfail_file "$@")"; }

# Down markers, $HEAVY_DIR/gpu-down.<box>: "<first miss> <last miss> <misses in a row>", written by a handshake that got no
# answer, removed by one that did. Every reader goes through down_read/box_down, which read the file once and treat a
# marker that vanished meanwhile as "up": `[[ -e $down ]]` then `stat` lost that race to a job removing it and the arithmetic
# on stat's empty output aborted the offer, rc 1 and the suite never ran (2026-11-14). A box counts as down only after
# GPU_DOWN_AFTER (default 2) misses in a row, for GPU_DOWN_S (default 300) after the last one: one slow handshake from a busy
# box marked it down for every job while the next reply cleared it again, and GPU_BOX-pinned jobs exited 69 on that flap.
# An empty marker (the older format) is one miss at its mtime that counts as down.
down_file() { printf '%s/gpu-down.%s' "${HEAVY_DIR:-/var/tmp/heavy}" "$1"; }
down_read() {
	local s= l= n=
	{ read -r s l n || true; } 2>/dev/null <"$1" || return 1
	if ! [[ $s =~ ^[0-9]+$ && $l =~ ^[0-9]+$ && $n =~ ^[0-9]+$ ]]; then
		l=$(stat -c %Y "$1" 2>/dev/null) || return 1
		s=$l n=${GPU_DOWN_AFTER:-2}
	fi
	echo "$s $l $n"
}
box_down() {
	local s l n
	read -r s l n < <(down_read "$1") || return 1
	(( n >= ${GPU_DOWN_AFTER:-2} && $(date +%s) - l < ${GPU_DOWN_S:-300} ))
}
# mark_down <marker>: one more miss; prints the misses in a row. A miss after GPU_DOWN_S of quiet starts a new run.
mark_down() {
	local f=$1 s l n now t
	now=$(date +%s)
	if read -r s l n < <(down_read "$f") && (( now - l < ${GPU_DOWN_S:-300} )); then n=$((n + 1)); else s=$now n=1; fi
	mkdir -p "$(dirname "$f")" 2>/dev/null || true
	t="$f.tmp.$$"
	{ echo "$s $now $n" >"$t" && mv -f "$t" "$f"; } 2>/dev/null || rm -f "$t"
	echo "$n"
}

# The boxes this offer tries, one per line: suite_boxes minus those down. A job pinned with GPU_BOX whose boxes are all
# marked down is not failed on the marker alone: each pinned box is asked directly (box_capacity), and one that answers
# is cleared and offered. Only when none answers and every one has been down GPU_PIN_DOWN_S (default 600; 0 = never)
# since its first miss does the job fail (69); before that it waits (75), like a busy box.
offer_boxes() {
	local b order=() s l n now
	for b in $(suite_boxes); do box_down "$(down_file "$b")" || order+=("$b"); done
	if [[ ${#order[@]} == 0 && -n ${GPU_BOX:-} ]]; then
		local old=1
		for b in $(suite_boxes); do
			if [[ $( set_box "$b"; box_capacity ) != *" down" ]]; then
				rm -f "$(down_file "$b")"; order+=("$b")
				echo "gpu.sh: $b was marked down but answers; offering it" >&2
				continue
			fi
			mark_down "$(down_file "$b")" >/dev/null
			now=$(date +%s)
			if read -r s l n < <(down_read "$(down_file "$b")"); then :; else s=$now; fi
			(( ${GPU_PIN_DOWN_S:-600} > 0 && now - s >= ${GPU_PIN_DOWN_S:-600} )) || old=0
		done
		if [[ ${#order[@]} == 0 ]]; then
			if [[ $old == 1 ]]; then
				echo "gpu.sh: GPU_BOX='$GPU_BOX' pins this job and every pinned box has been down ${GPU_PIN_DOWN_S:-600}+ s; not running it elsewhere" >&2
				return 69
			fi
			[[ ${GPU_OFFER_VERBOSE:-0} == 1 ]] && echo "gpu.sh: GPU_BOX='$GPU_BOX' is not answering; waiting (fails after ${GPU_PIN_DOWN_S:-600} s down)" >&2
			return 75
		fi
	fi
	# A capture (gpu.sh shot) is waiting for a GPU box: suites keep to the CPU boxes (ph) until it has run, so overflow
	# suites stop filling the slots and the shared lock the captures need (starvation, 2026-11-30). GPU_SHOT_PRIORITY=0
	# turns this off. A suite with no CPU box left simply waits for heavy's own queue.
	if [[ ${GPU_SHOT_PRIORITY:-1} != 0 && ${#order[@]} -gt 0 ]] && declare -F shot_waiting >/dev/null && shot_waiting; then
		local keep=() g
		for b in "${order[@]}"; do
			for g in ${GPU_SHOT_BOXES:-staging staging02}; do [[ $b == "$g" ]] && continue 2; done
			keep+=("$b")
		done
		# With no CPU box left (ph excluded) the holdback would empty the list and stall every suite while GPU boxes sit
		# idle (37 jobs waited 70+ min on an 8/8-free staging02, 2026-12-01): then hold back only the last box in the
		# order (the weakest, where captures queue) and let suites use the others.
		if [[ ${#keep[@]} == 0 && ${#order[@]} -gt 1 ]]; then keep=("${order[@]:0:${#order[@]}-1}"); fi
		order=("${keep[@]}")
	fi
	[[ ${#order[@]} == 0 ]] || printf '%s\n' "${order[@]}"
}

# Capture waiters leave a marker "<epoch> <project>" in GPU_SHOT_WAIT_DIR, named after the shot's pid; it counts only
# while that pid lives, so a killed shot never blocks suites.
SHOT_WAIT_DIR=${GPU_SHOT_WAIT_DIR:-/var/tmp/gpu-shot-wait}
shot_waiting() {
	local f p
	for f in "$SHOT_WAIT_DIR"/gpu-shot-wait.*; do
		[[ -e $f ]] || continue
		p=${f##*.}
		if [[ -d /proc/$p ]]; then
			# Only a waiter that has waited GPU_SHOT_GATE_AFTER_S (default 120; 0 = gate at once) holds suites off the GPU
			# boxes: a capture that is served within seconds must not leave idle boxes empty (queue stall, 2026-12-01).
			read -r t _ <"$f" 2>/dev/null || t=0
			[[ $t =~ ^[0-9]+$ ]] || t=0
			(( $(date +%s) - t >= ${GPU_SHOT_GATE_AFTER_S:-120} )) && return 0
			continue
		fi
		rm -f "$f" 2>/dev/null
	done
	return 1
}

# Infrastructure kills (2026-11-15): the laptop's memory cap OOM-killed suites (rc 143/137 and no suite output), and agents
# read them as real failures. A job the box killed (rc 137 or 143: the box's own `timeout` gives 124, a suite failure is a
# small number) or that lost a process to the OOM killer (oom_kill in its scope's memory.events, sent in __GPU_STATS) is
# reported as such and given back (75), and the box is not offered this job again for GPU_INFRA_FORGET_S (default 6 h), so the
# next offer goes to another box. After GPU_INFRA_RETRIES (default 2; 0 = no limit) such kills of one job its rc stands.
infra_file() { local b=$1; shift; printf '%s/gpu-infra.%s.%s' "${HEAVY_DIR:-/var/tmp/heavy}" "$b" "$(job_hash "$@")"; }
infra_count() { # <box, or * for all boxes> job...: kills within GPU_INFRA_FORGET_S
	local b=$1 d=${HEAVY_DIR:-/var/tmp/heavy} h; shift
	h=$(job_hash "$@")
	if [[ $b == '*' ]]; then set -- "$d"/gpu-infra.*."$h"; else set -- "$d/gpu-infra.$b.$h"; fi
	{ cat "$@" 2>/dev/null || true; } | awk -v t=$(( $(date +%s) - ${GPU_INFRA_FORGET_S:-21600} )) '$1 ~ /^[0-9]+$/ && $1 >= t {n++} END {print n + 0}'
}
infra_reset() { rm -f "${HEAVY_DIR:-/var/tmp/heavy}"/gpu-infra.*."$(job_hash "$@")" 2>/dev/null || true; }
# infra_kill <rc> <oom kills> job...: 0 when this was an infra kill to retry elsewhere (the caller gives the job back).
infra_kill() {
	local rc=$1 oom=${2:-0} n max=${GPU_INFRA_RETRIES:-2} f; shift 2
	[[ $rc != 0 ]] || return 1
	[[ $rc == 137 || $rc == 143 || $oom != 0 ]] || return 1
	f=$(infra_file "$BOX" "$@"); mkdir -p "$(dirname "$f")" 2>/dev/null || true
	date +%s >>"$f" 2>/dev/null || true
	n=$(infra_count '*' "$@")
	echo "gpu.sh: INFRA KILL on $BOX: the job was killed (rc $rc$([[ $oom != 0 ]] && echo ", $oom process(es) OOM-killed in its scope")), not a suite failure" >&2
	if (( max == 0 || n <= max )); then
		echo "gpu.sh: giving it back to be run again on another box (infra kill $n, at most $( ((max)) && echo "$max" || echo unlimited) retries)" >&2
		return 0
	fi
	echo "gpu.sh: $n infra kills of this job in a row; not retrying again, rc $rc stands" >&2
	infra_reset "$@"
	return 1
}

# One try of the offer on box $1 (marker $2), in a subshell. set -e stops it at the first unchecked failure, which used to
# end the try with rc 1 and not a word (the unresolved_links abort, 2026-11-14): the ERR trap names the failing command.
offer_try() {
	local b=$1 down=$2
	set -eE
	# Only this process's own failures: -E also runs the trap inside $(...), where a failure can be checked by the caller.
	OFFER_PID=$BASHPID
	trap 'rc=$?; [[ $BASHPID == "$OFFER_PID" ]] && echo "gpu.sh: offer to $b stopped (rc $rc) at gpu.sh line $LINENO: $BASH_COMMAND" >&2' ERR
	set_box "$b"
	if [[ ${UW_KIND:-} == tool || ${UW_KIND:-} == parse ]]; then offer_on "$down" "$UW_KIND" "${UW_ENV[@]}" "${UW_REST[@]}"
	else offer_on "$down" "${UW_REST[0]}" "${UW_ENV[@]}" "${UW_REST[@]:1}"; fi
}

# Puts the offer order by measured room (2026-12-23: the fixed "ph first" order gave ph 2050 suites a day, staging02 66 and
# staging 30, with both GPU boxes at 0-20% CPU and ph overloaded). Arguments: the boxes in the default order. Printed first:
# GPU boxes that take suites now and hold this project's copy, most room first; and, once ph is at GPU_SPREAD_CPU (50) % CPU,
# GPU boxes that hold another copy of its repo (only the delta is uploaded). Then ph, then boxes that hold neither: uploads
# share two 7 MB/s slots, and a full copy took 13 minutes with a suite slot held. Boxes that take nothing now go last. Only the order changes: every box is still offered, and admission still decides there.
# Left alone: a pinned job, a GPU_SUITE_BOXES other than the default list (/etc/heavy.conf exports that one for every job), tool and real-time jobs, GPU_ADAPTIVE=0, GPU_RANK=0.
rank_boxes() {
	if [[ ${GPU_RANK:-1} == 0 || ${ADAPT:-1} != 1 || -n ${GPU_BOX:-} || ${GPU_SUITE_BOXES:-ph staging02 staging} != "ph staging02 staging" || ${UW_KIND:-} == tool || $# -lt 2 ]] || realtime_job; then
		printf '%s\n' "$@"; return 0
	fi
	local b free state util c room repo spread=1 warm=() near=() cold=() rest=() none=()
	repo=$(sync_repo_id "${PROJ_DIR:-$PWD}") || repo=
	for b in "$@"; do
		room=$(box_room "$b") || room=
		read -r free _ _ state util <<<"${room%%$'\n'*}" || true
		[[ ${free:-} =~ ^[0-9]+$ ]] || free=0
		if [[ $b == ph ]]; then
			c=${util#cpu=}; c=${c%%[%.,]*}
			[[ $state == ok && $c =~ ^[0-9]+$ ]] && (( c < ${GPU_SPREAD_CPU:-50} )) && spread=0
		fi
		if [[ $state != ok || $free == 0 ]]; then none+=("$b")
		elif [[ $b == ph ]]; then rest+=("$b")
		elif [[ $room == *$'\n'"$project~src "* ]]; then warm+=("$free $b")
		elif [[ -n $repo && $room$'\n' == *"~src $repo"$'\n'* ]]; then near+=("$free $b")
		else cold+=("$free $b"); fi
	done
	{
		[[ ${#warm[@]} == 0 ]] || printf '%s\n' "${warm[@]}" | sort -k1,1nr -s | cut -d' ' -f2
		[[ $spread == 0 || ${#near[@]} == 0 ]] || printf '%s\n' "${near[@]}" | sort -k1,1nr -s | cut -d' ' -f2
		[[ ${#rest[@]} == 0 ]] || printf '%s\n' "${rest[@]}"
		[[ $spread == 1 || ${#near[@]} == 0 ]] || printf '%s\n' "${near[@]}" | sort -k1,1nr -s | cut -d' ' -f2
		[[ ${#cold[@]} == 0 ]] || printf '%s\n' "${cold[@]}" | sort -k1,1nr -s | cut -d' ' -f2
		[[ ${#none[@]} == 0 ]] || printf '%s\n' "${none[@]}"
	}
}
# box_capacity's line for a box, then one "<project>~src <repo>" line per finished copy it holds; at most GPU_ROOM_CACHE_S (20) s old, so many waiters on this host share one login.
box_room() {
	local f t; f=${GPU_CACHE_DIR:-$HOME/.cache/gpu}/room.$1
	if t=$(stat -c %Y "$f" 2>/dev/null) && (( $(date +%s) - t < ${GPU_ROOM_CACHE_S:-20} )) && [[ -s $f ]]; then cat "$f"; return 0; fi
	mkdir -p "${f%/*}" 2>/dev/null || true
	t=$( exec </dev/null; set_box "$1"; box_capacity
		"${SSHQ[@]}" 'cd ~/gpu/ws 2>/dev/null && for d in *~src; do [ -f "$d/.tree-hash" ] && echo "$d $(cat "$d/.repo" 2>/dev/null)"; done' </dev/null 2>/dev/null || true )
	{ echo "$t" >"$f.$BASHPID" && mv -f "$f.$BASHPID" "$f"; } 2>/dev/null || rm -f "$f.$BASHPID" 2>/dev/null || true
	echo "$t"
}
# A box that answered "BUSY adaptive" is full for every job (one cost), so the other waiters on this host skip the ssh for
# GPU_BUSY_CACHE_S (5) seconds (2026-12-21: 12882 logins to ph in an hour, 9 MaxStartups drops). 0 = always ask.
busy_file() { echo "${GPU_CACHE_DIR:-$HOME/.cache/gpu}/busy.$1"; }
busy_mark() { local f; f=$(busy_file "$1"); mkdir -p "${f%/*}" 2>/dev/null && : > "$f" 2>/dev/null || true; }
busy_fresh() {
	local t; t=$(stat -c %Y "$(busy_file "$1")" 2>/dev/null) || return 1
	(( $(date +%s) - t < ${GPU_BUSY_CACHE_S:-5} ))
}

# One offer to the current box (set_box); runs in a subshell, so `exit` ends just this try.
offer_on() {
	local down=$1; shift
	who="$(whoami)@$(hostname -s) since $(date +%H:%M:%S): $project: $*"
	local need_gb; need_gb=$(learned_need_gb "$*")
	trap '' PIPE  # a box that vanishes mid-handshake is a 75, not a SIGPIPE death
	if busy_fresh "$BOX"; then
		[[ ${GPU_OFFER_VERBOSE:-0} != 1 ]] || echo "gpu.sh: $BOX said it was busy a moment ago; back to the local queue" >&2
		exit 75
	fi
	coproc LANE { exec "${SSH[@]}" "bash -c $(printf '%q' "GPU_IMPORT_TIMEOUT=$GPU_IMPORT_TIMEOUT GPU_IMPORT_TRIES=$GPU_IMPORT_TRIES GPU_IMPORT_LOCK_WAIT=$GPU_IMPORT_LOCK_WAIT GPU_STALL_S=${GPU_STALL_S:-600} GPU_IMPORT_HEAVY_SLOTS=${GPU_IMPORT_HEAVY_SLOTS:-3} GPU_EST_S=$(learned_est_s "$*") GPU_IMPORT_EST_S=${GPU_IMPORT_EST_S:-300} $ADAPT_ENV"$'\n'"$GUARD_FN"$'\n'"$REMOTE_SUITE") _ $(printf '%q ' \
		"$project" "$SUITE_SLOTS" "$need_gb" "$SUITE_MAX_GB" "$who" "$DESKTOP_GUARD" "${UW_LIMIT:-$(learned_limit_s "$*")}" "${UW_KIND:-game}" \
		"$SUITE_RESERVE_GB" "$SUITE_VARIANTS" "$(realtime_job && echo 1 || echo 0)" "$RT_MAX" "$RT_BUSY" "${@:2}")"; }
	lane_out=${LANE[0]} lane_in=${LANE[1]} lane_pid=$LANE_PID
	# bash closes the coproc fds when it reaps the ssh; a dup survives that, so the last read cannot hit EBADF.
	exec {lane_out}<&"${LANE[0]}"
	back_to_queue() {
		[[ -n "${1:-}" ]] && echo "gpu.sh: $1; back to the local queue" >&2
		exec {lane_in}>&- 2>/dev/null || true
		kill "$lane_pid" 2>/dev/null || true
		wait "$lane_pid" 2>/dev/null || true
		exit 75
	}
	reply=
	read -r -t "${GPU_HANDSHAKE_TIMEOUT:-30}" -u "$lane_out" reply || true
	if [[ -z $reply ]]; then
		local miss; miss=$(mark_down "$down")
		echo "gpu.sh: WARN $BOX did not answer in time (miss $miss in a row; skipped from ${GPU_DOWN_AFTER:-2}); not running it there" >&2
	else rm -f "$down"; fi
	# GPU_OFFER_VERBOSE=1 says why a box said no (heavy offers every 15 s, so it is quiet by default).
	[[ $reply != "BUSY adaptive:"* ]] || busy_mark "$BOX"
	[[ $reply == OK* ]] || back_to_queue "$([[ ${GPU_OFFER_VERBOSE:-0} == 1 ]] && echo "$BOX: ${reply:-no answer}")"
	# The workspace the box picked: <project>, or <project>~N when another copy of this tree runs there.
	local wsid=${reply#OK}; wsid=${wsid# }; : "${wsid:=$project}"
	[[ $wsid == "$project" || $wsid =~ ^"$project"~[0-9]+$ ]] || back_to_queue "$BOX answered '$reply'"
	echo "heavy: $BOX_DESC took this suite: $project${wsid#"$project"}: $*" >&2
	local sibs=() n kv
	for n in $(needed_siblings "$project"); do
		kv=$(stage_sibling "$n") || back_to_queue "staging $n on $BOX failed"
		sibs+=("$kv")
	done
	# The repository a worktree belongs to (~/wt/game-fatal-contact-x -> game-fatal-contact), for seeding its .godot.
	local repo=
	repo=$(git -C "$PROJ_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && repo=$(basename "$(dirname "$repo")") || repo=
	[[ $repo =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || repo=
	timeout -k 5 300 "${SSH[@]}" "bash -c $(printf '%q' "$GUARD_FN"$'\n'"$SEED_WS") _$(printf '%q ' "$project" "$repo" "$wsid")" </dev/null ||
		back_to_queue "cannot make the workspace on $BOX"
	local ex=() lk lt
	# A tool job is copied with links resolved, so a link into ANOTHER worktree would ship that worktree's files
	# (the 2026-11 stale-addon bug). Such a tree runs here instead.
	if [[ ${UW_KIND:-game} == tool ]]; then
		local fl ft
		while IFS= read -r fl; do
			ft=$(readlink -f "$fl" 2>/dev/null) || continue
			if [[ $ft == "$WT_ROOT"/* && $ft != "$PROJ_DIR"/* ]]; then
				back_to_queue "$fl points into another worktree ($ft); not copying it to $BOX"
			fi
		done < <(find "${PROJ_DIR%/}/" -maxdepth 2 -type l -not -path '*/.godot/*' 2>/dev/null)
	fi
	while IFS=$'\t' read -r _ lk lt; do ex+=(--exclude "/$lk"); done < <(linked_siblings "$PROJ_DIR")
	local loops=() ll
	while IFS= read -r ll; do
		[[ -n $ll ]] || continue
		loops+=("$ll"); ex+=(--exclude "/$ll")
		echo "gpu.sh: WARNING $PROJ_DIR/$ll is a link that loops; left out of the copy to $BOX. Remove it (a repeated \`ln -s\` into a directory link makes these)." >&2
	done < <(loop_links "$PROJ_DIR")
	local bad; bad=$(unresolved_except_loops "$PROJ_DIR" "${loops[@]}")
	if [[ -n $bad ]]; then
		copyfail_bump "$BOX" "${JOB_ARGS[@]}"
		echo "gpu.sh: $PROJ_DIR has links that dangle or loop; rsync --copy-links would stop with rc 23. Fix or remove them:" >&2
		sed 's/^/  /' <<<"$bad" >&2
		back_to_queue "not copying $project to $BOX ($(copyfail_count "$BOX" "${JOB_ARGS[@]}")/${GPU_COPY_FAIL_MAX:-5})"
	fi
	while IFS=$'\t' read -r _ lk lt; do ex+=(--exclude "/$lk"); done < <(linked_siblings "$PROJ_DIR")
	# One upload per tree per box; the workspace is filled from the box's copy (sync_ws).
	sync_ws "$wsid" "${ex[@]}" || {
			copyfail_bump "$BOX" "${JOB_ARGS[@]}"
			back_to_queue "copying $project to $BOX failed ($(copyfail_count "$BOX" "${JOB_ARGS[@]}")/${GPU_COPY_FAIL_MAX:-5})"
		}
	copyfail_reset "$BOX" "${JOB_ARGS[@]}"

	while IFS=$'\t' read -r _ lk lt; do
		"${SSHQ[@]}" "cd ~/gpu/ws/$wsid/$project && rm -rf ./$lk && mkdir -p ./$(dirname $lk) && ln -s $lt ./$lk" </dev/null ||
			back_to_queue "linking $lk into the workspace on $BOX failed"
	done < <(linked_siblings "$PROJ_DIR")
	local sibarg; sibarg=$(IFS=,; echo "${sibs[*]}"); : "${sibarg:=-}"
	[[ $sibarg == - ]] && sibarg=
	if [[ ${UW_KIND:-game} == game || ${UW_KIND:-game} == parse ]] && list=$(git -C "$PROJ_DIR" ls-files '*.gd' 2>/dev/null); then
		{ printf 'go git %s\n%s\n' "${sibarg:-,}" "$list" >&"$lane_in"; } 2>/dev/null || true
	elif [[ ${UW_KIND:-game} == tool ]] && list=$(cd "$PROJ_DIR" && git ls-files -co --exclude-standard 2>/dev/null | while IFS= read -r f; do [ -f "$f" ] && printf '%s\n' "$f"; done) && [[ -n $list ]]; then
		# Tool jobs get every non-ignored file (tracked or not), as `git ls-files -co --exclude-standard` lists them; the box
		# turns it into a throwaway repository so a script's own `git ls-files` works there.
		{ printf 'go git %s\n%s\n' "${sibarg:-,}" "$list" >&"$lane_in"; } 2>/dev/null || true
	else
		{ printf 'go none %s\n' "${sibarg:-,}" >&"$lane_in"; } 2>/dev/null || true
	fi
	exec {lane_in}>&-
	rc= logsnap= oom=0 nout=0
	while IFS= read -r line <&"$lane_out"; do
		if [[ $line == __GPU_SUITE_RC=* ]]; then rc=${line#*=}
		elif [[ $line == __GPU_LOGS=* ]]; then logsnap=${line#*=}
		elif [[ $line == __GPU_STATS* ]]; then
			# Per-job peak memory / CPU / wall time, for tuning the slots (hv shard reads it too).
			mkdir -p "$HOME/.fleet" 2>/dev/null
			printf '%s\t%s\t%s\t%s\t%s\n' "$(date +%FT%T)" "$BOX" "$wsid" "${line#__GPU_STATS }" "$*" >> "$HOME/.fleet/gpu-stats.tsv" 2>/dev/null
			echo "gpu.sh: $BOX ${line#__GPU_STATS }" >&2
			[[ $line =~ oom_kill=([0-9]+) ]] && oom=${BASH_REMATCH[1]}
		else printf '%s\n' "$line"; nout=$((nout + 1)); fi
	done
	wait "$lane_pid" 2>/dev/null || true
	# No exit code means the connection went mid-run: run it again here rather than
	# report a result nobody saw.
	[[ -n $rc ]] || { lane_pid=; back_to_queue "lost $BOX mid-run"; }
	if [[ ${UW_KIND:-game} == game ]]; then
		mkdir -p "$PROJ_DIR/.godot/test-logs"
		# The snapshot the box took under the workspace lock (see __GPU_LOGS above); the workspace's own
		# test-logs may already belong to the next job. A box without it: the workspace dir.
		local logsrc=${logsnap:-gpu/ws/$wsid/$project/.godot/test-logs}
		if "${SSHQ[@]}" "[ -d '$logsrc' ]"; then
			pull_back "the suite logs" -az --no-owner --no-group --omit-dir-times -e "$RSH" "$HOST:$logsrc/" "$PROJ_DIR/.godot/test-logs/"
			[[ -z $logsnap ]] || "${SSHQ[@]}" "rm -rf '$logsnap'" </dev/null >/dev/null 2>&1 || true
		else
			echo "gpu.sh: no suite logs on $BOX: the run stopped before any suite started (see the output above, e.g. missing addons/.stores links: run hv, which links them first)" >&2
		fi
	fi
	if [[ ${UW_KIND:-game} == tool ]]; then
		# Copy back what the job wrote. --update: never overwrite a file edited here meanwhile; no links, no deletes.
		local cl; cl=$(mktemp)
		# An addon's native build.sh job (UW_NATIVE=<addon>, a real directory here) also brings back addons/<addon>/native/bin.
		local keep=; [[ -n ${UW_NATIVE:-} && -d $PROJ_DIR/addons/$UW_NATIVE && ! -L $PROJ_DIR/addons && ! -L $PROJ_DIR/addons/$UW_NATIVE && ! -L $PROJ_DIR/addons/$UW_NATIVE/native ]] &&
			mkdir -p "$PROJ_DIR/addons/$UW_NATIVE/native/bin" && [[ ! -L $PROJ_DIR/addons/$UW_NATIVE/native/bin ]] && keep="addons/$UW_NATIVE/native/bin/"
		if "${SSHQ[@]}" "cat gpu/suite/$wsid.changed" </dev/null 2>/dev/null |
			awk -v keep="$keep" '(keep != "" && index($0, keep) == 1 && substr($0, length(keep) + 1) ~ /^[A-Za-z0-9_.+-]+$/) || $0 !~ /^(addons|\.stores|\.godot|\.git)(\/|$)/' > "$cl"; then
			local nfile; nfile=$(wc -l < "$cl")
			if (( nfile >= 20000 )); then echo "gpu.sh: tool wrote $nfile+ files; not copying them back from $BOX (see ~/gpu/ws/$wsid/$project there)" >&2
			elif (( nfile > 0 )); then
				echo "gpu.sh: copying $nfile file(s) written by the job back from $BOX" >&2
				pull_back "the tool's written files" -a --no-owner --no-group --omit-dir-times --update --no-links --files-from="$cl" -e "$RSH" "$HOST:gpu/ws/$wsid/$project/" "$PROJ_DIR/"
			fi
		fi
		rm -f "$cl"
	fi
	# A failure with nothing printed gets one line of why, never a bare rc (2026-11-14: agents read silent rc 1 as a suite failure).
	if [[ $rc != 0 && $nout == 0 ]]; then
		echo "gpu.sh: the job on $BOX exited $rc without printing anything (its import log there: ~/gpu/suite/$wsid.import.log)" >&2
	fi
	infra_kill "$rc" "$oom" "${JOB_ARGS[@]}" && { lane_pid=; back_to_queue "the infra kill on $BOX is not this job's result"; }
	infra_reset "${JOB_ARGS[@]}"
	# The job's lock is released: drop this name's older ws copies (~N) the box no longer needs, newest kept (3.5 GB each).
	# janitor.sh owns the rules (a held lock, a process using it or a touch within ACTIVE_MIN keeps a copy); a box without it skips this.
	[[ ${GPU_WS_GC:-1} == 0 ]] || "${SSHQ[@]}" '[ -x gpu/janitor.sh ] && gpu/janitor.sh dups' </dev/null >/dev/null 2>&1 || true
	exit "$rc"
}

# ---- shot: a screenshot tool on a real GPU --------------------------------------------------
#
# Runs on a box, as one ssh session: `probe` answers OK or BUSY, `run` takes the locks and
# runs the tool. Shots take ~/gpu/.lock SHARED (a suite does too, so a shot is not stuck
# behind a 90-minute suite; a bake or frame timing, which holds it exclusive, still keeps
# them out). The import runs in its own lane (lane_try); only the render takes one of the two
# shot slots. The tool sees `godot` and `xvfb-run` through shims
# that add --rendering-method forward_plus --rendering-driver vulkan --gpu-index <the NVIDIA
# card, found by name, not assumed to be 0>; a tool that asks for gl_compatibility
# (RENDERER=gl_compatibility, what the browser shell draws) or runs --headless is passed
# through untouched.
read -r -d '' REMOTE_SHOT <<'EOF' || true
set -u
mode=$1 project=$2 guard=$3 waits=$4 limit=$5; shift 5
cd ~/gpu || exit 3
if [ "$guard" = 1 ] && person_here; then exit 75; fi
flock -n .gate true || { echo "BUSY a GPU job is waiting"; exit 75; }
# shot_est <all|import|run>: seconds this capture will hold the box: its last render here (180 when unknown), and before it the import, about
# 10 min for a copy that has none yet. Every capture used to count as 180 s, so one with a 15 min first import took the suites'
# five-minute turn and kept a benchmark past its deadline waiting (staging02, 2026-12-23). GPU_SHOT_EST_S sets it by hand.
shot_est() {
	local r=
	[ -z "${GPU_SHOT_EST_S:-}" ] || { echo "$GPU_SHOT_EST_S"; return; }
	read -r r 2>/dev/null < "$HOME/gpu/shot/$project.took"; case $r in ''|*[!0-9]*) r=180 ;; esac
	[ "$1" != import ] || r=0
	if [ "$1" = run ]; then :
	elif [ -n "$(ls -A "$HOME/gpu/shot/$project/.godot/imported" 2>/dev/null | head -1)" ]; then r=$((r + 60))
	else r=$((r + ${GPU_SHOT_IMPORT_EST_S:-600})); fi
	echo "$r"
}
# After the probe the copy is made, so the run itself is refused only when a GPU job is past its deadline (plan_due).
{ [ "$mode" != probe ] && ! plan_late; } || plan_fits "$(shot_est all)" || { echo "BUSY planned for a GPU job"; exit 75; }
exec 9>>.lock
flock -s -w "$waits" 9 || { echo "BUSY a GPU job is running"; exit 75; }
g=$HOME/gpu
# slot_try: takes a free render slot (fd $f, number $slot). shot.<n>.who, "<pid> <since> <project> render", names its holder.
slot_try() {
	local n
	slot=
	for n in 1 2; do
		exec {f}>>"$g/shot.$n.lock"
		if flock -n "$f"; then slot=$n; [ "$mode" = probe ] || echo "$$ $(date +%s) $project render" 2>/dev/null > "$g/shot.$n.who"; return 0; fi
		exec {f}>&-
	done
	return 1
}
# who_live <file>...: "<project> (<phase>, N s), ..." for the holders whose process still lives.
who_live() {
	local x p t w ph held=
	for x in "$@"; do
		p= t= w= ph=; read -r p t w ph 2>/dev/null < "$x" || true
		[ -n "$ph" ] && kill -0 "$p" 2>/dev/null && held="$held${held:+, }$w ($ph, $(($(date +%s) - t)) s)"
	done
	echo "${held:+: $held}"
}
slots_busy() { echo "both shot slots$(who_live "$g/shot.1.who" "$g/shot.2.who")"; }
cold() { [ -z "$(ls -A "$g/shot/$project/.godot/imported" 2>/dev/null | head -1)" ]; }
# lane_try: takes a place in the import lane (fd $lane_fd, number $lane), or says why not in $lane_why. An import is CPU work;
# it used to hold a render slot, so two of them left the GPU idle with renders queued (2026-12-23). It needs a free place
# (GPU_SHOT_IMPORT_SLOTS, 0 = no cap), disk, RAM above the box's reserve, and CPU headroom as a suite does.
lane_try() {
	local max=${GPU_SHOT_IMPORT_SLOTS:-3} n held=0 young=0 free= now gate p t avail need disk v
	lane= lane_why=; now=$(date +%s)
	exec {gate}>>"$g/shotimport.gate"
	flock -w 10 "$gate" || { exec {gate}>&-; lane_why="its lane is locked"; return 1; }
	[ "$max" -gt 0 ] || max=64
	for n in $(seq 1 "$max"); do
		if flock -n "$g/shotimport.$n.lock" true; then free=${free:-$n}; continue; fi
		held=$((held + 1)); p= t=; read -r p t _ 2>/dev/null < "$g/shotimport.$n.who" || true
		[ "$((now - ${t:-0}))" -ge "${GPU_ADAPT_RAMP_S:-90}" ] || young=$((young + 1))
	done
	disk=$(df -BG --output=avail "$g" 2>/dev/null | tail -1 | tr -dc 0-9)
	avail=${GPU_FAKE_AVAIL_GB:-$(awk '/MemAvailable/ {print int($2/1048576)}' /proc/meminfo)}
	need=$((${GPU_SHOT_RESERVE_GB:-4} + ${GPU_SHOT_IMPORT_GB:-3} * (1 + young)))
	# A first import (minutes) leaves the last place to short ones.
	if [ -z "$free" ] || { [ "$max" -gt 1 ] && [ "$held" -ge $((max - 1)) ] && cold; }; then lane_why="$held of $max taken$(who_live "$g"/shotimport.*.who)"
	elif [ -n "$disk" ] && [ "$disk" -lt "${GPU_MIN_DISK_GB:-20}" ]; then lane_why="only ${disk}G disk free"
	elif [ "${avail:-99}" -lt "$need" ]; then lane_why="${avail}G RAM free, needs ${need}G"
	elif [ "$held" -gt 0 ] && [ "${GPU_ADAPT_MODE:-0}" = 1 ]; then
		# Only beside another import, or a box full of suites would never let a capture in. A busy GPU is no reason here.
		v=$(GPU_ADAPT_GPU_MAX=101 GPU_ADAPT_VRAM_MAX=101 adapt_check "${GPU_SHOT_IMPORT_COST:-2}" import) || true
		case $v in refuse*) lane_why="no CPU headroom (${v#refuse })" ;; esac
	fi
	if [ -z "$lane_why" ]; then
		exec {lane_fd}>>"$g/shotimport.$free.lock"
		if flock -n "$lane_fd"; then
			lane=$free
			[ "$mode" = probe ] || { echo "$$ $now $project import" > "$g/shotimport.$lane.who"; adapt_started; }
		else exec {lane_fd}>&-; lane_why="just taken"; fi
	fi
	exec {gate}>&-
	[ -n "$lane" ]
}
# shot.ahead/<pid>: a capture here that has no render slot yet (it imports, or waits for one).
ahead() { local x n=0; for x in "$g"/shot.ahead/*; do [ -e "$x" ] || continue; if kill -0 "${x##*/}" 2>/dev/null; then n=$((n + 1)); else rm -f "$x"; fi; done; echo "$n"; }
if [ "$mode" = probe ]; then
	# With both render slots taken, up to GPU_SHOT_AHEAD (2) captures still come in and import, so the next render is ready.
	slot_try || [ "$(ahead)" -lt "${GPU_SHOT_AHEAD:-2}" ] || { echo "BUSY $(slots_busy)"; exit 75; }
	# A box without xvfb-run cannot give a tool its display: every frame would be missing or
	# black, so it is not offered the job (exit 75 sends it elsewhere or runs it locally).
	command -v xvfb-run >/dev/null && command -v Xvfb >/dev/null || { echo "BUSY no xvfb-run/Xvfb installed (sudo apt install xvfb)"; exit 75; }
	# The sheet tools tile their frames with ffmpeg; without it the run ends with no image.
	command -v ffmpeg >/dev/null || { echo "BUSY no ffmpeg installed (sudo apt install ffmpeg)"; exit 75; }
	disk_gb=$(df -BG --output=avail "$HOME/gpu" 2>/dev/null | tail -1 | tr -dc 0-9)
	[ -z "$disk_gb" ] || [ "$disk_gb" -ge "${GPU_MIN_DISK_GB:-20}" ] || { echo "BUSY only ${disk_gb}G disk free (gpu.sh clean --apply)"; exit 75; }
	lane_try || { echo "BUSY import lane: $lane_why"; exit 75; }
	[ -e "shot/$project.stamp" ] && touch "shot/$project.stamp"
	echo OK; exit 0
fi
# wait_for <try> <why>: waits for a lane place or a render slot with the box's lock given up, at most GPU_PLAN_MAX_S (without
# planned starts the lock stays held, so only <waits>); then the capture goes back to dev02's queue. Ends when its ssh is gone.
wait_for() {
	local w0 max=$waits; w0=$(date +%s)
	[ "${GPU_PLAN:-0}" != 1 ] || { max=${GPU_PLAN_MAX_S:-900}; [ "$max" -gt 0 ] || max=900; }
	until "$1"; do
		[ $(($(date +%s) - w0)) -lt "$max" ] || { echo "BUSY $("$2")"; exit 75; }
		[ "$(ps -o ppid= -p $$ | tr -d ' ')" = "$PPID" ] || exit 75
		sleep 2
	done
}
lane_busy() { echo "import lane: $lane_why"; }
mkdir -p shot.ahead; : > "shot.ahead/$$"
trap 'plan_unnote; rm -f "$HOME/gpu/shot.ahead/$$"' EXIT; plan_note "$(shot_est import)"
mkdir -p shot shot-shim
exec 8>>"shot/$project.lock"
flock -w "$waits" 8 || { echo "BUSY $project is already being shot here"; exit 75; }
idx=$(vulkaninfo --summary 2>/dev/null | awk '/^GPU[0-9]+:/ {g=substr($1,4)+0} /deviceName.*NVIDIA/ {print g; exit}')
idx=${idx:-0}
cat > shot-shim/godot <<'SHIM'
#!/bin/sh
real=$HOME/gpu/bin/godot
# Every render after the tool's first asks run_yielding (below) whether it may start; the answer is ask.<pid> becoming run.<pid>.
if [ -d "${SHOT_YIELD:-}" ]; then
	: > "$SHOT_YIELD/run.$$"
	if ! mkdir "$SHOT_YIELD/used" 2>/dev/null; then
		mv "$SHOT_YIELD/run.$$" "$SHOT_YIELD/ask.$$"
		while [ -e "$SHOT_YIELD/ask.$$" ] && kill -0 "${SHOT_YIELD##*/}" 2>/dev/null; do sleep 0.3; done
	fi
fi
m= d= g= c= o=
for a in "$@"; do
	case $a in
		--headless) exec "$real" "$@" ;;
		--rendering-method|--rendering-method=*) m=1 ;;
		--rendering-driver|--rendering-driver=*) d=1 ;;
		--gpu-index|--gpu-index=*) g=1 ;;
		gl_compatibility) c=1 ;;
		opengl3|opengl3_es|--rendering-driver=opengl3*) o=1 ;;
	esac
done
# An OpenGL driver only pairs with gl_compatibility; a tool that pins one without a method
# must not be given forward_plus, which Godot rejects with it.
if [ -n "$o" ] && [ -z "$m" ]; then exec "$real" --rendering-method gl_compatibility "$@"; fi
[ -n "$c" ] && exec "$real" "$@"
[ -z "$m" ] && set -- --rendering-method forward_plus "$@"
[ -z "$d" ] && set -- --rendering-driver vulkan "$@"
[ -z "$g" ] && set -- --gpu-index "$SHOT_GPU_INDEX" "$@"
exec "$real" "$@"
SHIM
cat > shot-shim/xvfb-run <<'XSHIM'
#!/bin/sh
# Starts its own Xvfb and stops exactly that pid on exit, so a job killed by timeout leaves no
# server holding the lock fds. Skips xvfb-run's option parsing: tools call it as `xvfb-run -a cmd`.
while [ "${1#-}" != "$1" ]; do case $1 in -s|--server-args|-n|--server-num|-f|--auth-file|-e|--error-file) shift 2 ;; *) shift ;; esac; done
df=$(mktemp) || exit 3
Xvfb -displayfd 3 -screen 0 3840x2160x24 -nolisten tcp 3>"$df" >/dev/null 2>&1 &
xpid=$!
trap 'kill "$xpid" 2>/dev/null; rm -f "$df"' EXIT
trap 'exit 143' INT TERM HUP
n=0
while [ ! -s "$df" ]; do
	kill -0 "$xpid" 2>/dev/null || { echo "xvfb-run shim: Xvfb died" >&2; exit 3; }
	n=$((n+1)); [ $n -gt 100 ] && { echo "xvfb-run shim: Xvfb never gave a display" >&2; exit 3; }
	sleep 0.1
done
DISPLAY=":$(tr -d '\n' < "$df")" "$@"
XSHIM
chmod +x shot-shim/godot shot-shim/xvfb-run
export XDG_RUNTIME_DIR=/run/user/$(id -u) SHOT_GPU_INDEX=$idx PATH=$HOME/gpu/shot-shim:$PATH
cd "shot/$project" || exit 3
# The class cache lives here between runs; a stale one reads as "Identifier not declared". One from before the GS rename
# (Dot* classes) or older than an addon script (`find -L`: addons are symlinks) is dropped so the import rebuilds it.
ccache=.godot/global_script_class_cache.cfg
if [ -f "$ccache" ] && { grep -q 'class": &"Dot' "$ccache" || [ -n "$(find -L addons -name '*.gd' -newer "$ccache" -print -quit 2>/dev/null)" ]; }; then
	rm -f "$ccache" .godot/uid_cache.bin
fi
# import_seed: links the outputs this copy lacks from other copies of the same game here (config/name), complete ones first.
# Only where importer, uid and [params] agree; Godot then checks each source against the linked .md5 and imports what differs.
import_seed() {
	command -v python3 >/dev/null || return 0
	python3 -I - "$HOME/gpu" <<'PY'
import glob, os, re, sys
me, gpu = os.getcwd(), sys.argv[1]
def read(p):
	try:
		return open(p, encoding="utf-8", errors="replace").read()
	except OSError:
		return ""
def name(d):
	m = re.search(r'^config/name=(.*)$', read(d + "/project.godot"), re.M)
	return m and m.group(1)
def dests(t):
	m = re.search(r'^dest_files=\[(.*)\]\s*$', t, re.M)
	return re.findall(r'"res://(\.godot/imported/[^"/]+)"', m.group(1)) if m else []
def same(t):
	return re.findall(r'^(?:importer|uid)=.*$', t, re.M), t.partition("[params]")[2].strip()
mine = name(me)
if not mine:
	sys.exit()
donors = []
for pat in ("ws/*/*", "shot/*", "godot/*"):
	for d in glob.glob(gpu + "/" + pat):
		g = d + "/.godot/"
		if os.path.realpath(d) == os.path.realpath(me) or not os.path.isdir(g + "imported") or os.path.exists(g + ".gpu-import-incomplete") or name(d) != mine:
			continue
		whole = os.path.exists(g + (".gpu-shot-imported" if pat == "shot/*" else "global_script_class_cache.cfg"))
		donors.append((not whole, -os.path.getmtime(g + "imported"), d))
want = []
for d, dirs, files in os.walk(".", followlinks=True):
	if ".gdignore" in files:
		dirs[:] = []
		continue
	dirs[:] = [x for x in dirs if not x.startswith(".")]
	for f in files:
		if f.endswith(".import"):
			p = os.path.join(d, f)
			t = read(p)
			out = dests(t)
			if out and not all(map(os.path.exists, out)):
				want.append((p, t))
os.makedirs(".godot/imported", exist_ok=True)
for _, _, d in sorted(donors)[:4]:
	n, left = 0, []
	for p, t in want:
		o = read(os.path.join(d, p))
		out = dests(o)
		# An import of a linked folder can name its outputs differently: the donor's .import comes along, but only into this copy.
		own = os.path.realpath(p).startswith(os.path.realpath(me) + os.sep)
		# Godot writes the .md5 last, so an asset without one may still be half written there.
		md5 = {re.sub(r"(-[0-9a-f]{32})\..*$", r"\1.md5", x) for x in out}
		if not out or same(o) != same(t) or (o != t and not own) or not all(os.path.exists(os.path.join(d, x)) for x in set(out) | md5):
			left.append((p, t))
			continue
		try:
			for x in set(out) | md5:
				if os.path.exists(x):
					os.unlink(x)
				os.link(os.path.join(d, x), x)
			if o != t:
				with open(p + ".gpu", "w", encoding="utf-8") as f:
					f.write(o)
				os.replace(p + ".gpu", p)
			n += 1
		except OSError:
			left.append((p, t))
	if n:
		print("gpu.sh: seeded %d of %d missing imports from %s" % (n, len(want), os.path.relpath(d, gpu)), file=sys.stderr)
	want = left
	if not want:
		break
PY
}
# The import: seeded, then repeated until Godot exits 0 with every output there. It was one 900 s try with nothing checked, so a
# cold Fatal Contact copy (~22k files) was cut off and the capture rendered without its assets (2026-12-23).
istamp=.godot/.gpu-shot-imported ilog=$PWD/.godot/.gpu-import.log itry=0 miss=
mkdir -p .godot; rm -f "$istamp"
import_heal .godot/imported >/dev/null
if ! lane_try; then share_park; wait_for lane_try lane_busy; share_take "$(shot_est import)" "shot $project"; fi
import_seed
while :; do
	itry=$((itry + 1)) last=$miss
	nice -n 5 timeout "${GPU_SHOT_IMPORT_S:-900}" "$HOME/gpu/bin/godot" --headless --path . --import >"$ilog" 2>&1 </dev/null 8>&- 9>&- {lane_fd}>&-
	irc=$? cut=$(import_heal .godot/imported) miss=$(import_missing . 2>"$ilog.missing")
	if [ "$irc" = 0 ] && [ "${cut:-0}" = 0 ] && [ "${miss:-0}" = 0 ]; then : > "$istamp"; break; fi
	echo "gpu.sh: import of $project on $(hostname) incomplete after try $itry (rc=$irc, $miss outputs missing, $cut cut short)" >&2
	# Another try helps one that ran out of time or got further, not an asset that never imports.
	if [ "$itry" -ge "${GPU_SHOT_IMPORT_TRIES:-3}" ] || { [ "$irc" != 124 ] && [ "$miss" = "$last" ]; }; then
		cat "$ilog.missing" >&2; grep -E 'ERROR|Parse error' "$ilog" | head -5 >&2
		echo "gpu.sh: ERROR the import of $project on $(hostname) is incomplete, so nothing was rendered; what is done stays there and the next capture resumes it (log: ~/gpu/shot/$project/.godot/.gpu-import.log)"
		echo "__GPU_SHOT_NO_IMPORT"; exit 0
	fi
	[ "$(ps -o ppid= -p $$ | tr -d ' ')" = "$PPID" ] || exit 75
	share_park; share_take "$(shot_est import)" "shot $project"
done
exec {lane_fd}>&-
# Import and render are two stretches: a GPU job that waits goes in between them (share_take), and so does the wait for a slot.
share_park; wait_for slot_try slots_busy; rm -f "$HOME/gpu/shot.ahead/$$"
share_take "$(shot_est run)" "shot $project"
if [ "$guard" = 1 ] && person_here; then exit 75; fi
echo "__GPU_SHOT_START"
touch ../"$project".stamp
sleep 1
t0=$(date +%s)
paused=0
# run_yielding cmd...: the tool, giving the box up between two of its renders when a GPU job is past its deadline. One
# capture tool held staging02 for all its renders together, up to an hour, with a benchmark waiting and no suite running (2026-12-23).
# It yields only when that lets the job in: no render of its own is running, and nothing else but captures that yield too.
# If something else runs, its record is renewed instead, so it no longer makes room for others (plan_fits), and it goes on.
# The time it waits does not count towards <limit>.
run_yielding() {
	local y=$HOME/gpu/.yield/$$ tp a p f busy est=120 cut= rc=0 w0
	for f in "$HOME"/gpu/.yield/*; do kill -0 "${f##*/}" 2>/dev/null || rm -rf "$f"; done
	rm -rf "$y"; mkdir -p "$y" || return 3
	trap 'plan_unnote; rm -rf "$HOME/gpu/.yield/$$"' EXIT
	SHOT_YIELD=$y timeout -k 15 $((limit + 7200)) "$@" </dev/null 8>&- 9>&- {f_slot}>&- &
	tp=$!
	while kill -0 "$tp" 2>/dev/null; do
		if [ -z "$cut" ] && [ $(($(date +%s) - t0 - paused)) -ge "$limit" ]; then cut=1; kill "$tp" 2>/dev/null; fi
		for a in "$y"/ask.*; do
			[ -e "$a" ] || continue
			p=${a##*.}; kill -0 "$p" 2>/dev/null || { rm -f "$a"; continue; }
			busy=
			for f in "$y"/run.*; do
				[ -e "$f" ] || continue
				if kill -0 "${f##*.}" 2>/dev/null; then busy=own
				else est=$(($(stat -c %Y "$a") - $(stat -c %Y "$f"))); [ "$est" -ge 30 ] || est=30; rm -f "$f"; fi
			done
			if [ -z "$busy" ] && plan_late; then
				for f in "$HOME"/gpu/.running/*; do
					f=${f##*/}; [ "$f" != $$ ] && kill -0 "$f" 2>/dev/null && [ ! -d "$HOME/gpu/.yield/$f" ] && busy=other
				done
				if [ -n "$busy" ]; then plan_note "$est"
				else w0=$(date +%s); share_park; share_take "$est" "shot $project"; paused=$((paused + $(date +%s) - w0)); fi
			fi
			mv "$a" "$y/run.$p" 2>/dev/null; touch "$y/run.$p"
		done
		sleep 0.3
	done
	wait "$tp" || rc=$?
	[ -z "$cut" ] || rc=124
	return "$rc"
}
if [ "${GPU_PLAN:-0}" = 1 ]; then f_slot=$f; run_yielding "$@"; else timeout -k 15 "$limit" "$@" </dev/null 8>&- 9>&- {f}>&-; fi
rc=$?
case $rc in 0|124|137) echo $(($(date +%s) - t0 - paused)) > ../"$project".took ;; esac
find . -newer ../"$project".stamp -name '*.png' -not -path './.godot/*' > ../"$project".files
echo "__GPU_SHOT_RC=$rc"
EOF

# A frame under 2 KB, or with no pixel brighter than 8 of 255, is a failed render.
check_frame() {
	local f=$1 size
	[[ -f $f ]] || return 0
	size=$(stat -c %s "$f")
	if (( size < 2048 )); then echo "gpu.sh: ERROR $f is only $size bytes: the render failed" >&2; return 1; fi
	python3 -I - "$f" <<'PY' 2>/dev/null || { echo "gpu.sh: ERROR $f is all black: the render failed" >&2; return 1; }
import sys
try:
    from PIL import Image
except ImportError:
    sys.exit(0)  # no PIL: cannot judge, so do not reject
hi = Image.open(sys.argv[1]).convert("L").getextrema()[1]
sys.exit(0 if hi > 8 else 1)
PY
}

# One try on the current box (set_box), in a subshell: exit 75 = not taken, 76 = did not
# answer, else the tool's own exit code. SHOT_STAGE / SHOT_PULL are directories (the same
# absolute path on both sides): staged ones are copied over first, pulled ones copied back.
# Copy-back options: -rlt, never -a. The checkout frames go back to is often another user's (~/wt/<name> made by christian,
# the copy run as gamedev): -a's chgrp of "." failed "Operation not permitted", rsync ended rc 23 and the caller read it as
# "could not copy the frames back" (2026-12-06, gs_game_visual_judge.sh: "no clips under screenshots/anim_review").
# --omit-dir-times: setting a directory's mtime needs its owner too.
PULL_RS=(-rltz --omit-dir-times)

# pull_report <rsync rc> <what> <local dir> <newline list of paths under it, or "">: one line on a copy-back that did not
# exit 0. rc 23/24 is partial (an attribute or a vanished file): with a list, it says whether every listed file arrived.
pull_report() {
	local prc=$1 what=$2 dir=$3 list=$4 f n=0 miss=()
	if [[ ($prc == 23 || $prc == 24) && -n $list ]]; then
		while IFS= read -r f; do
			[[ -n $f ]] || continue
			n=$((n + 1)); [[ -s $dir/$f ]] || miss+=("$f")
		done <<<"$list"
		if (( ${#miss[@]} == 0 )); then
			echo "gpu.sh: $what: all $n file(s) came back from $BOX (rsync rc $prc: attributes only)" >&2
		else
			echo "gpu.sh: could not copy ${#miss[@]} of $n file(s) of $what back from $BOX (rsync rc $prc), e.g. ${miss[*]:0:3}" >&2
		fi
		return 0
	fi
	echo "gpu.sh: could not copy $what back from $BOX (rsync rc $prc)" >&2
}

# pull_back <what> <rsync args...>: a copy-back. rc 23/24 is partial, so a dry run of the same transfer lists what has
# still not arrived (size and time, so a stale local file counts): nothing left is said as such, else the files are named.
pull_back() {
	local what=$1 prc=0 drc=0 left; shift
	rsync "$@" || prc=$?
	(( prc != 0 )) || return 0
	if [[ $prc == 23 || $prc == 24 ]]; then
		left=$(rsync --dry-run --out-format='%n' "$@" 2>/dev/null) || drc=$?
		left=$(grep -v '/$' <<<"$left" || true)
		if [[ -n $left ]]; then
			echo "gpu.sh: could not copy $(wc -l <<<"$left") file(s) of $what back from $BOX (rsync rc $prc), e.g. $(head -3 <<<"$left" | tr '\n' ' ')" >&2
			return 0
		elif (( drc == 0 )); then
			echo "gpu.sh: $what: all files came back from $BOX (rsync rc $prc: attributes or vanished files only)" >&2
			return 0
		fi
	fi
	echo "gpu.sh: could not copy $what back from $BOX (rsync rc $prc)" >&2
}

# A probe's refusal. A busy box is normal (GPU_OFFER_VERBOSE shows it); anything else (disk full, no ffmpeg, a person at
# it) keeps refusing until somebody acts, so it is said even without verbose, once per GPU_REFUSED_NOTE_S (600) per box.
# 2026-12-22: the laptop sat idle under 20 GB free for hours while captures queued, and no log said why.
shot_refused() {
	local reply=$1 f="${SHOT_WAIT_DIR:-/var/tmp/gpu-shot-wait}/gpu-refused.$BOX" kind=stop
	# For shot_cmd, which runs this in a subshell: "queue" = the box is only busy and will take it later, "stop" = it needs somebody.
	case $reply in "BUSY a GPU job"*|"BUSY planned for a GPU job"|"BUSY both shot slots"*|"BUSY import lane"*|"BUSY "*" is already being shot here") kind=queue ;; esac
	[[ $reply != "BUSY import lane: only "*" disk free" ]] || kind=stop
	[[ -z ${SHOT_WHY:-} ]] || printf '%s %s\n' "$kind" "${reply#BUSY }" 2>/dev/null >"$SHOT_WHY" || true
	[[ $reply != "BUSY a GPU job"* ]] || shot_mark
	case $kind in
		queue) [[ ${GPU_OFFER_VERBOSE:-0} == 1 ]] || return 0 ;;
		*) if [[ ${GPU_OFFER_VERBOSE:-0} != 1 && -f $f ]] && (( $(date +%s) - $(stat -c %Y "$f") < ${GPU_REFUSED_NOTE_S:-600} )); then return 0; fi
		   printf '%s\n' "$reply" 2>/dev/null >"$f" || true ;;
	esac
	echo "gpu.sh: $BOX refuses the frame: $reply" >&2
}

# The waiter marker (shot_waiting): held only while a GPU job keeps this capture out, the one refusal suites help cause.
# It used to stand from the start of the capture to its end, so a capture that was copying its tree (30 min at 2 MB/s) or
# rendering counted as waiting and kept every suite off both GPU boxes (2026-12-22: staging02 at 45% cpu, 18 suites queued).
SHOT_MARK=
shot_mark() {
	local t=
	[[ -n ${SHOT_MARK:-} ]] || return 0
	read -r t _ 2>/dev/null <"$SHOT_MARK" || t=
	[[ $t =~ ^[0-9]+$ ]] || t=$(date +%s)
	printf '%s %s\n' "$t" "$project" 2>/dev/null >"$SHOT_MARK" || true
}
shot_cut_short() {
	local t= f=${SHOT_QUEUED:-} where="in the GPU queue"
	[[ -z ${SHOT_TAKEN:-} || ! -e $SHOT_TAKEN ]] || { f=$SHOT_TAKEN; where="on the GPU box, before its render started (copy, import or slot wait)"; }
	[[ -n $f && -e $f ]] || return 0
	read -r t _ 2>/dev/null <"$f" || t=
	[[ $t =~ ^[0-9]+$ ]] || t=$(date +%s)
	echo "gpu.sh: STOPPED $project after $(( $(date +%s) - t )) s $where: nothing was rendered. Something outside ended it (a timeout around this call?); give it more time, or set GPU_SHOT_QUEUE_S below that timeout for a clean refusal (75)" >&2
}
shot_unmark() { [[ -z ${SHOT_MARK:-} ]] || rm -f "$SHOT_MARK" 2>/dev/null || true; }

shot_on() {
	local down=$1 limit=$2; shift 2
	local reply rc= line= last= d
	trap '' PIPE
	reply=$("${SSHQ[@]}" "bash -c $(printf '%q' "${SHOT_ENV:-}"$'\n'"$GUARD_FN"$'\n'"$REMOTE_SHOT") _ probe $(printf '%q ' \
		"$project" "$DESKTOP_GUARD" 5 "$limit")" 2>/dev/null | tail -1) || true
	if [[ -z $reply ]]; then mark_down "$down" >/dev/null; exit 76; else rm -f "$down"; fi
	[[ $reply == OK ]] || { shot_refused "$reply"; exit 75; }
	# Taken: no longer queued, but not rendering either until the box says __GPU_SHOT_START (shot_cut_short).
	[[ -z ${SHOT_TAKEN:-} ]] || date +%s 2>/dev/null >"$SHOT_TAKEN" || true
	shot_unmark; rm -f "${SHOT_QUEUED:-}" 2>/dev/null || true
	wait_note E
	local rs=(-e "$RSH") lk lt kv lx=() relink=
	# Linked map folders go once per box into ~/gpu/sib and are linked into the copy, not copied with it (link_dirs).
	if [[ ${GPU_SHOT_STAGE_LINKS:-1} != 0 ]]; then
		while IFS=$'\t' read -r lk lt; do
			kv=$(stage_link_dir "$lt") || { echo "gpu.sh: staging $lk on $BOX failed; it goes with the copy" >&2; continue; }
			lx+=(--exclude "/$lk")
			relink+="rm -rf ./$(printf '%q' "$lk") && mkdir -p ./$(printf '%q' "$(dirname "$lk")") && ln -sfn ~/gpu/sib/$kv ./$(printf '%q' "$lk") && "
		done < <(link_dirs "$SHOT_DIR")
	fi
	sync_loopsafe "$SHOT_DIR" "$project" "shot/$project" return "${lx[@]}" || { rc=$?; echo "gpu.sh: copying $project to $BOX failed" >&2; (( rc != 3 )) || { echo "gpu.sh: ERROR the tree cannot be hashed, so no box can take it; NOT falling back to llvmpipe" >&2; exit 3; }; exit 75; }
	if [[ -n $relink ]]; then
		"${SSHQ[@]}" "cd ~/gpu/shot/$project && ${relink}true" </dev/null || { echo "gpu.sh: linking the staged map folders into shot/$project on $BOX failed" >&2; exit 75; }
	fi
	for d in "${SHOT_STAGE[@]}"; do
		"${SSHQ[@]}" "mkdir -p $(printf '%q' "$d")" && rsync -az "${rs[@]}" "$d/" "$HOST:$d/" || exit 75
	done
	echo "gpu.sh: $BOX_DESC takes this frame: $project: $*" >&2
	while IFS= read -r line; do
		# Not the tool's result: no frames to copy back, no other box, no llvmpipe. The box has said why.
		if [[ $line == __GPU_SHOT_NO_IMPORT ]]; then exit 70; fi
		if [[ $line == __GPU_SHOT_START ]]; then rm -f "${SHOT_TAKEN:-}" 2>/dev/null || true; continue; fi
		if [[ $line == __GPU_SHOT_RC=* ]]; then rc=${line#*=}; else last=$line; printf '%s\n' "$line"; fi
	done < <("${SSH[@]}" "bash -c $(printf '%q' "${SHOT_ENV:-}"$'\n'"$GUARD_FN"$'\n'"$REMOTE_SHOT") _ run $(printf '%q ' \
		"$project" "$DESKTOP_GUARD" 20 "$limit" "$@")" 2>&1)
	# No exit code: the box refused after the probe (a lock was taken meanwhile) or the link
	# went. Run it somewhere else rather than report a result nobody saw.
	if [[ -z $rc && $last == "BUSY "* ]]; then shot_refused "$last"; exit 75; fi
	[[ -n $rc ]] || { echo "gpu.sh: $BOX gave no result" >&2; exit 75; }
	local files prc=0
	files=$("${SSHQ[@]}" "cat ~/gpu/shot/$project.files" 2>/dev/null </dev/null)
	rsync "${PULL_RS[@]}" "${rs[@]}" --files-from=":gpu/shot/$project.files" "$HOST:gpu/shot/$project/" "$SHOT_DIR/" || prc=$?
	(( prc == 0 )) || pull_report "$prc" "the frames" "$SHOT_DIR" "$files"
	for d in "${SHOT_PULL[@]}"; do
		mkdir -p "$d"; prc=0; rsync "${PULL_RS[@]}" "${rs[@]}" "$HOST:$d/" "$d/" || prc=$?
		(( prc == 0 )) || pull_report "$prc" "$d" "$d" ""
	done
	# A black or tiny PNG looks like a result; fail loudly instead (rc 1 if the tool said 0).
	local f bad=0
	while IFS= read -r f; do
		[[ -n $f ]] || continue
		check_frame "$SHOT_DIR/$f" || bad=1
	done <<<"$files"
	# 77 = blank: shot_cmd stops offloading and renders here, with a visible message.
	if [[ $bad == 1 && $rc == 0 ]]; then
		echo "gpu.sh: WARN $BOX returned a blank frame (see above); discarding it" >&2
		while IFS= read -r f; do [[ -n $f ]] && rm -f "$SHOT_DIR/$f"; done <<<"$files"
		exit 77
	fi
	exit "$rc"
}

# May the shot in UW_ENV/UW_REST (see unwrap) render here although no box took it? Yes when asked to stay
# local (GPU_OFFLOAD=0), opted in (GPU_LLVMPIPE_OK=1), or for the llvmpipe goldens of tools/visual_check.sh.
llvmpipe_ok() {
	local kv
	[[ ${GPU_LLVMPIPE_OK:-0} == 1 ]] && return 0
	for kv in "${UW_ENV[@]}"; do [[ $kv == GPU_LLVMPIPE_OK=1 || $kv == GPU_OFFLOAD=0 ]] && return 0; done
	[[ ${UW_REST[0]#./} == tools/visual_check.sh ]]
}

# gpu.sh shot [--route] [--stage DIR]... [--pull DIR]... [--timeout SEC] <project> <command...>
# The command runs in the project's folder on a box, and is `tools/*.sh`, `xvfb-run ...` or
# `godot ...`. Every new or changed *.png under the project comes back to the same path.
# A box that is only busy (its shot slots, its import lane, a GPU job, this project's own shot) keeps the capture queued, up to GPU_SHOT_QUEUE_S
# (3600; 0 = no limit): it says so with each box's reason, and `gpu.sh queue` counts it. It used to give up after 90 s without
# saying why, while both boxes' slots were taken by captures that were still importing (2026-12-23).
# An import that stays incomplete after its tries (GPU_SHOT_IMPORT_TRIES of GPU_SHOT_IMPORT_S seconds) is exit 70, nothing rendered.
# Neither box taking it (that limit, or for GPU_SHOT_WAIT seconds down, out of disk, a person at the desktop)
# is exit 75 (79 with --route, heavy's hook) unless llvmpipe_ok allows rendering here, which
# prints one WARN line (with --route: exit 75, so heavy queues it locally).
shot_cmd() {
	local route=0 limit=${GPU_SHOT_TIMEOUT:-900} b rc deadline lf warn= t0 qmax=${GPU_SHOT_QUEUE_S:-3600} queued=0 why= said_t=0 kind msg
	SHOT_STAGE=() SHOT_PULL=()
	while [[ $# -gt 0 ]]; do
		case $1 in
			--route) route=1; shift ;;
			--stage) SHOT_STAGE+=("${2:?--stage needs a directory}"); shift 2 ;;
			--pull) SHOT_PULL+=("${2:?--pull needs a directory}"); shift 2 ;;
			--timeout) limit=${2:?--timeout needs seconds}; shift 2 ;;
			*) break ;;
		esac
	done
	project=$(proj_name "${1:-}"); shift || true
	# SHOT_DIR: the checkout the frames come from and go back to; a builder worktree (~/wt/<name>, set by
	# route_cmd) or ~/godot/<project>. The box keeps one shot copy per name, so worktrees do not collide.
	if [[ -n ${SHOT_DIR:-} ]]; then [[ -f $SHOT_DIR/project.godot && $project == "$(basename "$SHOT_DIR")" ]] || die "SHOT_DIR $SHOT_DIR is not the project $project"
	else project_dir "$project"; SHOT_DIR=$(proj_src "$project"); fi
	# The real directory: rsync 3.5 refuses to write through a symlink another user owns (rc 3, no frames back).
	SHOT_DIR=$(cd -P "$SHOT_DIR" && pwd) || die "SHOT_DIR $SHOT_DIR cannot be entered"
	[[ $# -gt 0 ]] || die "shot $project: which command?"
	unwrap "$@"
	case ${UW_REST[0]} in tools/*.sh|./tools/*.sh|xvfb-run|godot) ;;
		./game.sh|game.sh) [[ ${UW_REST[1]:-} == shot ]] || die "only ./game.sh shot runs on a box" ;; *) die "shot runs tools/*.sh, xvfb-run or godot, not '${UW_REST[0]}'" ;; esac
	[[ ${UW_REST[0]} != *..* ]] || die "no .. in the command"
	# RENDERER, RESOLUTION and SHOT_* are what the screenshot tools read; carry them across.
	local envs=() v
	for v in RENDERER RESOLUTION; do [[ -n ${!v:-} ]] && envs+=("$v=${!v}"); done
	for v in ${!SHOT_@}; do [[ $v == SHOT_STAGE || $v == SHOT_PULL ]] || envs+=("$v=${!v}"); done
	[[ ${#envs[@]} == 0 ]] || set -- env "${envs[@]}" "$@"
	if [[ "${GPU_OFFLOAD:-1}" != 0 ]]; then
		mkdir -p "${HEAVY_DIR:-/var/tmp/heavy}" "$SHOT_WAIT_DIR"
		chmod 1777 "$SHOT_WAIT_DIR" 2>/dev/null || true
		SHOT_MARK="$SHOT_WAIT_DIR/gpu-shot-wait.$BASHPID"
		SHOT_QUEUED="$SHOT_WAIT_DIR/gpu-shot-queue.$BASHPID" SHOT_WHY="$SHOT_WAIT_DIR/gpu-shot-why.$BASHPID" SHOT_TAKEN="$SHOT_WAIT_DIR/gpu-shot-taken.$BASHPID"
		# The queue or taken file still there at the exit means a signal (a caller's timeout under the queue wait) ended it: say so.
		trap 'shot_unmark; shot_cut_short; rm -f "$SHOT_QUEUED" "$SHOT_WHY" "$SHOT_TAKEN" 2>/dev/null || true' EXIT
		t0=$(date +%s); deadline=$(( t0 + ${GPU_SHOT_WAIT:-90} ))
		while :; do
			local answered=0 mine=0 busy=0 round; round=$(date +%s); why=
			for b in ${GPU_SHOT_BOXES:-staging staging02}; do
				down=$(down_file "$b")
				if box_down "$down"; then why+="; $b: down"; continue; fi
				# Two shots of one project on one box would rsync over each other's copy, so dev02 holds one lock
				# per project and box (2026-11-08; it was one per project, which kept the second GPU idle while
				# a project's shots queued): a second shot of the project takes the other GPU at the same time.
				exec {lf}>>"${HEAVY_DIR:-/var/tmp/heavy}/gpu-shot.$project.$b.lock"
				if ! flock -n "$lf"; then exec {lf}>&-; mine=1; why+="; $b: another shot of $project"; continue; fi
				rm -f "$SHOT_WHY" 2>/dev/null || true
				set +e
				( set -e; set_box "$b"; shot_on "$down" "$limit" "$@" )
				rc=$?
				rm -f "$SHOT_TAKEN" 2>/dev/null || true
				set -e
				exec {lf}>&-
				[[ $rc != 76 ]] && answered=1
				if [[ $rc == 77 ]]; then warn="$b returned a blank frame"; answered=0; break 2; fi
				[[ $rc == 75 || $rc == 76 ]] || exit "$rc"
				kind= msg=; read -r kind msg 2>/dev/null <"$SHOT_WHY" || true
				[[ -n $msg ]] || { if [[ $rc == 76 ]]; then msg="no answer"; else msg="did not take it (see above)"; fi; }
				[[ $kind != queue ]] || busy=1
				why+="; $b: $msg"
			done
			why=${why#; }
			# No GPU job refused it in this round: what it waits for now (a slot, a person, its own shots) is not the suites'.
			[[ ! -e $SHOT_MARK ]] || (( $(stat -c %Y "$SHOT_MARK" 2>/dev/null || echo "$round") >= round )) || shot_unmark
			# Waiting behind this project's own shots does not count against GPU_SHOT_WAIT (it used to block on the lock).
			(( mine == 0 )) || deadline=$(( $(date +%s) + ${GPU_SHOT_WAIT:-90} ))
			# A box that is only busy keeps it queued; one missed answer then does not end the wait either.
			if (( busy == 1 && ( qmax == 0 || $(date +%s) - t0 < qmax ) )); then
				deadline=$(( $(date +%s) + ${GPU_SHOT_WAIT:-90} ))
			fi
			if (( busy == 1 || mine == 1 )); then
				[[ -e $SHOT_QUEUED ]] || printf '%s %s\n' "$t0" "$project" 2>/dev/null >"$SHOT_QUEUED" || true
				queued=1
				# The first time, then at most once per 5 min: the holders' seconds change every round.
				if (( $(date +%s) - said_t >= 300 )); then
					echo "gpu.sh: $project is queued for a GPU box ($(( $(date +%s) - t0 )) s so far): $why" >&2; said_t=$(date +%s)
				fi
			fi
			[[ ( $answered == 1 || $mine == 1 || $queued == 1 ) && $(date +%s) -lt $deadline ]] || break
			# Inside a heavy job the queue is not the job's own time; the next round's probe counts as waiting too.
			wait_note E; wait_note B
			sleep $(( mine == 1 ? 5 : 10 ))
		done
		wait_note E
		shot_unmark
		rm -f "$SHOT_QUEUED" "$SHOT_WHY" 2>/dev/null || true
		warn=${warn:-no GPU box took the frame in $(( $(date +%s) - t0 )) s (${why:-no box to ask})}
	fi
	if [[ -n $warn ]] && ! llvmpipe_ok; then
		echo "gpu.sh: REFUSED $project: $warn; not rendering on this VM's CPU (llvmpipe). Retry later, or set GPU_LLVMPIPE_OK=1 to render here anyway" >&2
		# heavy's hook reads 75 as "queue it here", so a refusal is 79 there; heavy turns it into 75.
		[[ $route == 1 ]] && exit 79
		exit 75
	fi
	if [[ $route == 1 ]]; then
		[[ -z $warn ]] || echo "gpu.sh: WARN $warn; rendering on dev02's CPU (llvmpipe), not a real GPU" >&2
		exit 75
	fi
	echo "gpu.sh: WARN ${warn:-GPU_OFFLOAD=0}; rendering here on the CPU (llvmpipe), not a real GPU" >&2
	cd "$SHOT_DIR"
	if [[ -z ${HEAVY_HELD:-} ]] && command -v heavy >/dev/null; then exec heavy --lane check -- "$@"; fi
	exec "$@"
}

# heavy's hook for every job it is about to queue (before it takes a slot): exit 75 = not
# ours, queue it here. Screenshot tools go to a real GPU first, always; a game suite goes to
# the boxes' CPUs first only for HEAVY_PREFER_OFFLOAD=1 (the nightly runner), otherwise only
# once it has had to wait (`offer`).
route_cmd() {
	[[ "${GPU_OFFLOAD:-1}" != 0 ]] || exit 75
	project="${PWD#"$ROOT"/}"
	local in_wt=0
	# A builder worktree (~/wt/<name>) goes straight to the offer-first rule below, as offer_eligible
	# already accepts it; before 2026-11-08 this check sent every worktree suite to dev02's own slot
	# first, so prefer-offload never applied to builders (PH sat 11/12 idle while dev02 swapped).
	if [[ "$PWD" == "$WT_ROOT"/* && "${PWD#"$WT_ROOT"/}" != */* && ( -f "$PWD/project.godot" || -e "$PWD/.git" ) ]]; then in_wt=1
	else [[ "$PWD" == "$ROOT/$project" && "$project" != */* && ( -f "$PWD/project.godot" || -e "$PWD/.git" ) ]] || exit 75; fi
	unwrap "$@"
	# A worktree's screenshot tools go to a GPU box too (SHOT_DIR, 2026-11-08); a publish only runs from ~/godot.
	if [[ $in_wt == 1 ]]; then project=${PWD#"$WT_ROOT"/}; export SHOT_DIR=$PWD; fi
	case "${UW_REST[0]:-}" in
		tools/publish*.sh|./tools/publish*.sh)
			[[ $in_wt == 0 ]] || exit 75
			# On by default (a dev publish ran end to end from the box); GPU_PUBLISH=0, in the env or the command's, keeps it here.
			local kv want=${GPU_PUBLISH:-1}
			for kv in "${UW_ENV[@]}"; do [[ $kv == GPU_PUBLISH=* ]] && want=${kv#GPU_PUBLISH=}; done
			[[ $want == 1 ]] || exit 75
			publish_cmd --route "$@" ;;
		tools/screenshot*.sh|./tools/screenshot*.sh|tools/shot*.sh|./tools/shot*.sh|tools/camera_check*.sh|./tools/camera_check*.sh|tools/render*.sh|./tools/render*.sh|tools/filmstrip*.sh|./tools/filmstrip*.sh|tools/*_shot.sh|./tools/*_shot.sh|tools/*_shots.sh|./tools/*_shots.sh|tools/*_screenshot.sh|./tools/*_screenshot.sh|tools/*_preview.sh|./tools/*_preview.sh|tools/*killview*.sh|./tools/*killview*.sh|tools/verify_ui*.sh|./tools/verify_ui*.sh|./game.sh|game.sh)
			# `game.sh test` is not a shot: fall through to the offload-first rule below (it used to `exit 75` here, so a
			# suite took a dev02 slot before any box was asked; the offer only ran once it had had to wait).
			if [[ ${UW_REST[0]} != *game.sh || ${UW_REST[1]:-} == shot ]]; then
				local pre=() cmd=("${UW_REST[@]}")
				[[ -z $UW_LIMIT ]] || pre=(--timeout "$UW_LIMIT")
				[[ ${#UW_ENV[@]} == 0 ]] || cmd=(env "${UW_ENV[@]}" "${cmd[@]}")
				shot_cmd --route "${pre[@]}" "$project" "${cmd[@]}"
			fi ;;
	esac
	local sentinel="${HEAVY_DIR:-/var/tmp/heavy}/prefer-offload"
	# Offload first by default (2026-11-04): the staging boxes sit idle while dev02 queues. HEAVY_PREFER_OFFLOAD=0 keeps a job here.
	if [[ ${HEAVY_PREFER_OFFLOAD:-1} == 1 ]] || [[ -e $sentinel && $(( $(date +%s) - $(stat -c %Y "$sentinel") )) -lt 43200 ]]; then exec "${BASH_SOURCE[0]}" offer "$@"; fi
	exit 75
}

# publish_extra_siblings DIR: siblings a publish copies although no argument names them: the project's
# .gpu-siblings and $GPU_SIBLINGS (opt-in; a script that reaches ../<x> by itself needs <x> on the box).
publish_extra_siblings() {
	{ [[ -f $1/.gpu-siblings ]] && sed 's/#.*//' "$1/.gpu-siblings"; printf '%s\n' ${GPU_SIBLINGS:-}; } | tr -d ' \r' | grep -v '^$'
}

# publish_host_addons_resolves DIR: 0 when publish_pack.sh --host-addons gives the same answer in the box's copy.
# The copy resolves addons/ links (--copy-links), and publish_pack.sh also matches an addon by the repo its link
# points into (zee-gs-weapons ships addons/zee_weapons); that match is lost in the copy. 1 when a link's repo
# name differs from its folder name (normalised to underscores), so the publish has to stay local.
publish_host_addons_resolves() {
	local l n repo
	for l in "$1"/addons/*; do
		[[ -L $l ]] || continue
		n=$(basename "$l" | tr - _)
		repo=$(readlink -f "$l" | sed -n 's|.*/\([^/]*\)/addons/[^/]*$|\1|p' | tr - _)
		[[ -z $repo || $repo == "$n" ]] || return 1
	done
	return 0
}

# gpu.sh publish [--local-ok] [env K=V...] tools/publish*.sh [args]   (run from a project directory)
# Runs a pack publish on a staging box (default staging02, GPU_PUBLISH_BOX) because dev02 is short of
# memory. The project, the gs-cloud checkout and every ../sibling the command names are copied to the
# box with addon links resolved (the publisher excludes only what publish.sh says, same as here); the
# token is the box's own ~/.config/gs/creator-token-<dev|prod>, chosen from the site and never sent,
# printed or put in argv. Afterwards content.lock.json, the --lock file and --out dir come back, and the
# exit code is the publish's. With --route (heavy's hook) a box that is down is exit 75 = run it here.
publish_cmd() {
	local route=0
	[[ ${1:-} == --route ]] && { route=1; shift; }
	local fail=die; [[ $route == 1 ]] && fail=defer
	defer() { echo "gpu.sh: publish stays on dev02: $*" >&2; exit 75; }
	unwrap "$@"
	local project="${PWD#"$ROOT"/}"
	[[ "$PWD" == "$ROOT/$project" && "$project" != */* && -f "$PWD/project.godot" ]] || $fail "run it from a project directory under $ROOT"
	local cmd=("${UW_REST[@]}") envs=() kv
	[[ ${cmd[0]:-} == tools/publish*.sh || ${cmd[0]:-} == ./tools/publish*.sh ]] || $fail "not a publish command: ${cmd[*]:0:1}"
	for kv in "${UW_ENV[@]}"; do
		[[ $kv == GPU_PUBLISH=* ]] && continue
		[[ ${kv%%=*} =~ (TOKEN|KEY|SECRET|PASS|CRED) && ${kv%%=*} != GS_CLI_TOKEN_FILE ]] && $fail "a secret in the command's environment stays local"
		envs+=("$kv")
	done
	[[ -z ${GS_CLI_TOKEN:-} ]] || $fail "GS_CLI_TOKEN is set; it would have to travel, so it stays local"
	local ha
	for ha in "${cmd[@]:1}"; do
		[[ $ha == --host-addons || $ha == --host-addons=* ]] || continue
		publish_host_addons_resolves "$PWD" || $fail "--host-addons matches linked addons by repo name, which the box's copy cannot; run with GPU_PUBLISH=0"
		break
	done
	set_box "$(box_or_fallback ${GPU_PUBLISH_BOX:-staging02})"
	"${SSHQ[@]}" true 2>/dev/null || $fail "$BOX_DESC does not answer"
	local rroot="$REMOTE_HOME/$REMOTE_ROOT" rhome=$REMOTE_HOME

	# Arguments: local paths under the tree or $HOME become the box's; --lock, --out and --site are noted.
	local args=() lockfiles=("$PWD/content.lock.json") outs=() site=${GS_SITE:-} has_token=0 a prev= v
	for kv in "${envs[@]}"; do [[ $kv == GS_SITE=* ]] && site=${kv#GS_SITE=}; [[ $kv == GS_CLI_TOKEN_FILE=* ]] && has_token=1; done
	[[ -z ${GS_CLI_TOKEN_FILE:-} ]] || has_token=1
	for a in "${cmd[@]:1}"; do
		case $prev in
			--site) site=$a ;;
			--token-file) has_token=1 ;;
			--lock) v=$a; [[ $v == /* ]] || v=$PWD/$v; lockfiles+=("$v") ;;
			--out) v=$a; [[ $v == /* ]] || v=$PWD/$v; outs+=("$v") ;;
		esac
		[[ $a == --site=* ]] && site=${a#--site=}
		prev=$a
		a=${a//"$ROOT"/$rroot}; a=${a//"$HOME"/$rhome}
		args+=("$a")
	done
	if [[ $has_token == 0 ]]; then
		case $site in
			*moddingcommunity.com*) envs+=("GS_CLI_TOKEN_FILE=$rhome/.config/gs/creator-token-prod") ;;
			*tmcdev.net*|*dev.dotgames.org*) envs+=("GS_CLI_TOKEN_FILE=$rhome/.config/gs/creator-token-dev") ;;
		esac
	fi
	local tok
	for kv in "${envs[@]}"; do [[ $kv == GS_CLI_TOKEN_FILE=* ]] && { tok=${kv#*=}; "${SSHQ[@]}" "[ -s $(printf '%q' "$tok") ]" || $fail "no token file $tok on $BOX_DESC"; }; done

	# Projects to copy: this one, gs-cloud, and every $ROOT/<name> or ../<name> the arguments name
	# (not the ../ references in scripts: some siblings are GBs; list those in .gpu-siblings). Links are resolved in the copy.
	local want=("$project" gs-cloud) n
	for a in "${cmd[@]:1}"; do
		[[ $a == "$ROOT"/* ]] && { n=${a#"$ROOT"/}; want+=("${n%%/*}"); }
		[[ $a == ../* ]] && { n=${a#../}; want+=("${n%%/*}"); }
	done
	while read -r n; do want+=("$n"); done < <(publish_extra_siblings "$PWD")
	local rs=(-e "$RSH") seen=" "
	for n in "${want[@]}"; do
		[[ $seen == *" $n "* || ! $n =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ || ! -d $ROOT/$n ]] && continue
		seen+="$n "
		echo "gpu.sh: copying $n to $BOX_DESC" >&2
		# Once per tree per box like every other copy (sync_tree); GPU_SYNC_ONCE=0 is the old direct upload. __pycache__ is no
		# longer left out: the tree hash must match what sync_project and the suite copies upload, and python ignores a stale .pyc.
		sync_dir_once "$ROOT/$n" "$n" "$fail" || $fail "copying $n failed"
	done
	# A lock or output path outside the tree is copied over at the same absolute path.
	for v in "${lockfiles[@]}"; do
		[[ $v == "$ROOT"/* ]] && continue
		"${SSHQ[@]}" "mkdir -p $(printf '%q' "$(dirname "$v")")"
		[[ ! -e $v ]] || rsync -a "${rs[@]}" "$v" "$HOST:$v"
	done
	for v in "${outs[@]}"; do "${SSHQ[@]}" "mkdir -p $(printf '%q' "$v")"; done

	local rcmd limit=${UW_LIMIT:-3600}
	rcmd="cd $(printf '%q' "$rroot/$project") && export GODOT=\${GODOT:-$rhome/gpu/bin/godot} && { timeout 600 \"\$GODOT\" --headless --path $(printf '%q' "$rroot/gs-cloud") --import >/dev/null 2>&1 || true; } && exec nice -n 5 timeout -k 30 $limit env ${envs[@]+$(printf '%q ' "${envs[@]}")}$(printf '%q ' "${cmd[0]}" "${args[@]}")"
	local rc=0
	"${SSH[@]}" "flock -o -s ~/gpu/.lock bash -lc $(printf '%q' "$rcmd")" || rc=$?

	# Results come back even after a failure: a publish that died after finalize has already written the lock line.
	for v in "${lockfiles[@]}"; do
		local rv=$v; [[ $v == "$ROOT"/* ]] && rv="$rroot/${v#"$ROOT"/}"
		rsync -a "${rs[@]}" "$HOST:$rv" "$v" 2>/dev/null || true
	done
	for v in "${outs[@]}"; do
		local rv=$v; [[ $v == "$ROOT"/* ]] && rv="$rroot/${v#"$ROOT"/}"
		mkdir -p "$v"; rsync -a "${rs[@]}" "$HOST:$rv/" "$v/" || true
	done
	exit "$rc"
}

# Python jobs that hold a whole map in memory (BSP converters, route planners, nav emulation)
# pegged dev02's ~11 GB beside two suites (2026-10-20), and they never went through heavy.
# They run on staging02 (31 GB) instead, the laptop when the desktop is off (weekends), and
# under heavy here only when neither answers.
#
# The box's user is gamedev and cannot write /home/christian, so every staged directory is
# mirrored under $PY_ROOT at its own absolute path, the command runs from the mirror of $PWD
# with HOME pointed at the mirror of ~ (so ~/mapsrc resolves), and an argument naming a
# path under ~ is rewritten. Scratch scripts that hard-code /home/christian/godot/gs-map/
# tools/bsp still import it: the mirror of that directory is staged always and put on
# PYTHONPATH. Dependencies (numpy, matplotlib, pillow) live in a venv on the box, made on
# first use. Results come back by rsync without --delete, over the same directories.
# mirror_units SCRIPT: the directories a scratch script names by absolute path that py --mirror would stage, one per line.
# A unit is the first directory under /tmp, /var/tmp, $WT_ROOT or $ROOT, or under another /home/<user>/ (so ~/mapsrc is a unit and
# is far over the size cap). Only existing directories count; a path that does not exist yet is an output the script makes.
mirror_units() {
	local t u base
	grep -oE '/(tmp|var/tmp|home/[A-Za-z0-9_-]+)(/[A-Za-z0-9_.+-]+){1,4}' "$1" 2>/dev/null | sort -u | while read -r t; do
		base=
		for u in "$WT_ROOT" "$ROOT" /tmp /var/tmp "$HOME"; do
			[[ $t == "$u"/* ]] && { base=$u; break; }
		done
		[[ -n $base ]] || base=$(cut -d/ -f1-3 <<<"$t")
		u=$base/$(cut -d/ -f1 <<<"${t#"$base"/}")
		[[ -d $u ]] && echo "$u"
	done | sort -u
}

py_cmd() {
	local stage=() pull=() d mirror=0
	while [[ $# -gt 0 ]]; do
		case $1 in
			--stage) stage+=("$(realpath "${2:?--stage needs a directory}")"); shift 2 ;;
			--pull) pull+=("$(realpath "${2:?--pull needs a directory}")"); shift 2 ;;
			--mirror) mirror=1; shift ;;
			--) shift; break ;;
			*) break ;;
		esac
	done
	[[ $# -gt 0 ]] || die "py: which command? (gpu.sh py [--stage DIR] -- python3 script.py ...)"
	local top
	top=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
	[[ ${#stage[@]} -gt 0 ]] || stage=("$top")
	[[ ${#pull[@]} -gt 0 ]] || pull=("$top")
	stage+=("$ROOT/gs-map-convert")
	# --mirror (2026-11-11): a scratch script that hard-codes absolute paths (/tmp/x/regen.sh reading /home/gamedev/wt/y). Every
	# directory it names (mirror_units) is staged under $PY_ROOT, the script runs from a rewritten copy whose paths point at the
	# mirror, and the directories come back with --update. A unit over GPU_MIRROR_MAX_MB (default 2048) makes the whole job run
	# here under heavy: not partial staging. Only the named script is rewritten, not other scripts it calls. Not automatic.
	local units=() mscript= mi=-1 i u sz oversize=0
	if [[ $mirror == 1 ]]; then
		i=0
		for u in "$@"; do
			if [[ $i -gt 0 && $u =~ \.(sh|py)$ && -f $u && $mscript == "" ]]; then mscript=$(realpath "$u"); mi=$i; fi
			i=$((i+1))
		done
		[[ -n $mscript ]] || die "py --mirror: no .sh or .py script among the arguments"
		mapfile -t units < <(mirror_units "$mscript")
		for u in "${units[@]}"; do
			sz=$(du -sm "$u" 2>/dev/null | cut -f1)
			if [[ ${sz:-0} -gt ${GPU_MIRROR_MAX_MB:-2048} ]]; then echo "gpu.sh py --mirror: $u is ${sz} MB (cap ${GPU_MIRROR_MAX_MB:-2048}); running here" >&2; oversize=1; fi
		done
	fi

	local box=
	if [[ ${GPU_OFFLOAD:-1} != 0 ]]; then
		for b in ${GPU_BOX:-ph staging02 staging}; do
			set_box "$b"
			if "${SSHQ[@]}" true 2>/dev/null; then box=$b; break; fi
		done
	fi
	if [[ -z $box || $oversize == 1 ]]; then
		[[ $oversize == 1 ]] && echo "gpu.sh py: a mirrored directory is over the cap; running here under heavy" >&2 || echo "gpu.sh py: no box answers; running here under heavy" >&2
		exec heavy -- "$@"
	fi
	local PY_ROOT="$REMOTE_HOME/gpu/py/root" PY_VENV="$REMOTE_HOME/gpu/py/venv"
	echo "gpu.sh py: on $BOX_DESC: $*" >&2
	"${SSH[@]}" "{ [ -x $PY_VENV/bin/python3 ] || python3 -m venv $PY_VENV; } && { $PY_VENV/bin/python3 -c 'import numpy, matplotlib, PIL, scipy, trimesh' 2>/dev/null || $PY_VENV/bin/pip -q install numpy matplotlib pillow scipy trimesh; }" >&2 ||
		die "py: could not make the venv on $BOX"
	local rs=(-e "$RSH")
	for d in "${stage[@]}"; do
		[[ -d $d ]] || continue
		"${SSHQ[@]}" "mkdir -p $(printf '%q' "$PY_ROOT$d")"
		rsync -az --delete --copy-links --exclude '.git/' --exclude '.godot/' "${rs[@]}" "$d/" "$HOST:$PY_ROOT$d/" ||
			die "py: copying $d to $BOX failed"
	done
	local args=() a
	if [[ $mirror == 1 ]]; then
		for u in "${units[@]}"; do
			[[ -d $u ]] || continue
			"${SSHQ[@]}" "mkdir -p $(printf '%q' "$PY_ROOT$u")"
			rsync -az --delete --copy-links --exclude '.git/' --exclude '.godot/' "${rs[@]}" "$u/" "$HOST:$PY_ROOT$u/" ||
				die "py: copying $u to $BOX failed"
		done
		pull+=("${units[@]}")
		# The rewritten copy: every unit prefix (not preceded or followed by a path character) points at the mirror.
		local rw
		rw=$(mktemp) || die "py: mktemp failed"
		cp "$mscript" "$rw"
		for u in "${units[@]}"; do
			sed -E -i "s#(^|[^A-Za-z0-9_./+-])$(printf '%s' "$u" | sed 's/[.+]/\\&/g')(/|[^A-Za-z0-9_.+-]|\$)#\\1$PY_ROOT$u\\2#g" "$rw"
		done
		"${SSHQ[@]}" "mkdir -p $(printf '%q' "$PY_ROOT/.mirror")"
		rsync -az "${rs[@]}" "$rw" "$HOST:$PY_ROOT/.mirror/${mscript##*/}" || die "py: copying the script to $BOX failed"
		rm -f "$rw"
	fi
	i=0
	for a in "$@"; do
		if [[ $mirror == 1 && $i == "$mi" ]]; then
			a="$PY_ROOT/.mirror/${mscript##*/}"
		else
			for u in "${units[@]:-}"; do [[ -n $u && ( $a == "$u" || $a == "$u"/* ) ]] && a="$PY_ROOT$a"; done
		fi
		i=$((i+1))
		[[ $a == "$PY_ROOT"/* ]] || { [[ $a == "$HOME"/* || $a == "$HOME" ]] && a="$PY_ROOT$a"; }
		[[ $a == python || $a == python3 ]] && a="$PY_VENV/bin/python3"
		args+=("$a")
	done
	local cmd
	# 2026-12-21: one unwelded-mesh job grew to 76 GB and took the dev VM's network down; ph also hosts live services.
	cmd="ulimit -v ${GPU_PY_MEM_KB:-33554432}; mkdir -p $(printf '%q' "$PY_ROOT$PWD") && cd $(printf '%q' "$PY_ROOT$PWD") && HOME=$(printf '%q' "$PY_ROOT$HOME") PYTHONPATH=$(printf '%q' "$PY_ROOT$ROOT/gs-map-convert")\${PYTHONPATH:+:\$PYTHONPATH} MPLBACKEND=Agg flock -o -s ~/gpu/.lock timeout ${GPU_TIMEOUT:-3600} $(printf '%q ' "${args[@]}")"
	local rc=0
	"${SSH[@]}" "bash -lc $(printf '%q' "$cmd")" || rc=$?
	for d in "${pull[@]}"; do
		mkdir -p "$d"
		pull_back "$d" -az --no-owner --no-group --omit-dir-times --update --exclude '.git/' --exclude '.godot/' "${rs[@]}" "$HOST:$PY_ROOT$d/" "$d/"
	done
	return "$rc"
}

case "${1:-}" in
	queue)
		# Depth and wait of heavy jobs and captures, duplicates and orphans (tools/gpu_queue.sh summary|reap|check).
		exec bash "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/gpu_queue.sh" "${2:-summary}" "${@:3}" ;;
	status)
		bash "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/gpu_queue.sh" summary 2>/dev/null || true
		for b in ${GPU_BOX:-staging staging02}; do
		set_box "$b"
		echo "== $BOX_DESC"
		"${SSHQ[@]}" 'nvidia-smi --query-gpu=name,driver_version,utilization.gpu,memory.used,memory.total --format=csv,noheader;
			uptime;
			if flock -n ~/gpu/.lock true 2>/dev/null; then echo "lock: free";
			elif flock -n -s ~/gpu/.lock true 2>/dev/null; then echo "lock: shared by suites, imports or captures (more can join)";
			else echo "lock: HELD by an exclusive GPU job"; fi;
			for n in 1 2; do
				if flock -n ~/gpu/shot.$n.lock true 2>/dev/null; then echo "shot slot $n: free"; continue; fi
				p= t= w= ph=; read -r p t w ph 2>/dev/null < ~/gpu/shot.$n.who || true
				if [ -n "$ph" ] && kill -0 "$p" 2>/dev/null; then echo "shot slot $n: $w, $ph for $(($(date +%s) - t)) s"; else echo "shot slot $n: taken (holder not recorded)"; fi
			done
			for x in ~/gpu/shotimport.*.lock; do
				[ -e "$x" ] && ! flock -n "$x" true 2>/dev/null || continue
				p= t= w= ph=; read -r p t w ph 2>/dev/null < "${x%.lock}.who" || true
				echo "import lane: ${w:-?}, for $(($(date +%s) - ${t:-0})) s"
			done;
			echo "disk: $(df -BG --output=avail ~/gpu | tail -1 | tr -dc 0-9)G free (a shot or suite needs 20G)";
			for w in ~/gpu/suite.*.who; do [ -e "$w" ] || continue; flock -n "${w%.who}.lock" true 2>/dev/null ||
				echo "$(basename "${w%.who}"): $(cat "$w")"; done;
			vulkaninfo --summary 2>/dev/null | grep -E "^GPU[0-9]|deviceName" | paste - - | sed "s/ \+/ /g"' || echo "(unreachable)"
		done
		;;
	clean)
		# Old layout: ~/gpu/suite/<project>/ was the project copy. Now it is ~/gpu/ws/<project>, and
		# suite/ holds only <project>.lock, .ls-files, .import.log and .shim, so any directory there
		# (but .shim) is dead weight. A directory whose project lock is held is skipped.
		shift
		apply=0
		[[ ${1:-} == --apply ]] && apply=1
		for b in ${GPU_SUITE_BOXES:-ph staging02 staging}; do
			set_box "$b"
			echo "== $BOX"
			"${SSHQ[@]}" "apply=$apply"'; cd ~/gpu/suite 2>/dev/null || { echo "  no suite dir"; exit 0; }
				for d in */; do d=${d%/}; [ -d "$d" ] || continue; [ "$d" = .shim ] && continue
					if [ "$apply" != 1 ]; then
						if [ -e "$d.lock" ] && ! flock -n "$d.lock" true 2>/dev/null; then echo "  skip $d (running)"; continue; fi
						echo "  would remove $d ($(du -sh "$d" 2>/dev/null | cut -f1))"; continue
					fi
					# The lock is held only for the rename; the du and rm -rf run with it free.
					exec 5>>"$d.lock" && flock -n 5 || { exec 5>&-; echo "  skip $d (running)"; continue; }
					g=.gone.$d.$$; mv -T "$d" "$g" || { exec 5>&-; continue; }; exec 5>&-
					sz=$(du -sh "$g" 2>/dev/null | cut -f1)
					rm -rf "$g" && echo "  removed $d ($sz)"
				done' || echo "  (unreachable)"
			# Per-worktree copies nobody used for GPU_CLEAN_DAYS (default 2) days: ws/<id>, shot/<project>.
			"${SSHQ[@]}" "bash -c $(printf '%q' "$GUARD_FN"$'\n'"prune_stale ${GPU_CLEAN_DAYS:-2} $apply")" || echo "  (unreachable)"
		done
		;;
	janitor-install)
		# Same janitor ph has run since 11-07: stdin to `cat >` so no scp is needed; the cron line is added only when absent.
		shift
		jsrc=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/janitor.sh
		[ -r "$jsrc" ] || die "janitor.sh not found next to gpu.sh"
		for b in ${*:-${GPU_SUITE_BOXES:-ph staging02 staging}}; do
			set_box "$b"
			echo "== $BOX"
			"${SSHQ[@]}" 'mkdir -p ~/gpu && cat > ~/gpu/janitor.sh.new && chmod +x ~/gpu/janitor.sh.new && mv ~/gpu/janitor.sh.new ~/gpu/janitor.sh
				crontab -l 2>/dev/null | grep -qF "gpu/janitor.sh" || { crontab -l 2>/dev/null; echo "*/10 * * * * $HOME/gpu/janitor.sh"; } | crontab -
				crontab -l | grep -F "gpu/janitor.sh"' < "$jsrc" || echo "  (unreachable)"
		done
		;;
	util-install)
		# util_sample.sh on each box, every minute (~/gpu/util.tsv); same install as janitor-install.
		shift
		usrc=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/util_sample.sh
		[ -r "$usrc" ] || die "util_sample.sh not found next to gpu.sh"
		for b in ${*:-${GPU_SUITE_BOXES:-ph staging02 staging}}; do
			set_box "$b"
			echo "== $BOX"
			"${SSHQ[@]}" 'mkdir -p ~/gpu && cat > ~/gpu/util_sample.sh.new && chmod +x ~/gpu/util_sample.sh.new && mv ~/gpu/util_sample.sh.new ~/gpu/util_sample.sh
				crontab -l 2>/dev/null | grep -qF "gpu/util_sample.sh" || { crontab -l 2>/dev/null; echo "* * * * * $HOME/gpu/util_sample.sh"; } | crontab -
				crontab -l | grep -F "gpu/util_sample.sh"; ~/gpu/util_sample.sh' < "$usrc" || echo "  (unreachable)"
		done
		;;
	util-summary)
		# Per box over the last N hours (default 24): CPU % and load/threads (avg, p95), GPU, VRAM and RAM % (avg, p95), RAM free (min),
		# suites running (avg, max), minutes an exclusive GPU job held the box, and from ~/gpu/admit.tsv how often adaptive
		# disagreed with the static count (extra = static full but adaptive would admit; fewer = the other way).
		# Posted daily from gamedev's crontab on dev02: nightly note gpu-adaptive-admission-1 "$(gpu.sh util-summary)"
		# (the text goes as an argument: nightly note does not read stdin through its sudo wrapper).
		hrs=${2:-24}
		[[ $hrs =~ ^[0-9]+$ ]] || die "util-summary [hours]"
		echo "utilisation, last ${hrs} h ($(date '+%F %H:%M')), admission mode $(adapt_mode):"
		for b in ${GPU_SUITE_BOXES:-ph staging02 staging}; do
			set_box "$b"
			"${SSHQ[@]}" "since=\$((\$(date +%s) - $hrs * 3600)) box=$b"'
				cat ~/gpu/util.tsv.1 ~/gpu/util.tsv 2>/dev/null | awk -F"\t" -v since="$since" -v box="$box" "
					function p95(a, n,   i, j, t) { for (i = 2; i <= n; i++) { t = a[i]; for (j = i - 1; j > 0 && a[j] > t; j--) a[j + 1] = a[j]; a[j + 1] = t }
						return n ? a[int((n - 1) * 0.95) + 1] : 0 }
					\$1 >= since { n++; thr = \$3; l = \$4 / \$3 * 100; ls += l; L[n] = l
						if (\$5 != \"-\") { nc++; cs += \$5; C[nc] = \$5 }
						if (\$8 != \"-\") { ng++; gs += \$8; G[ng] = \$8 }
						if (\$6 > 0) { r = (\$6 - \$7) / \$6 * 100; rs += r; R[n] = r }
						if (\$10 > 0) { nv++; v = \$9 / \$10 * 100; vs += v; V[nv] = v }
						if (mn == \"\" || \$7 < mn) mn = \$7; tot = \$6; ss += \$11; if (\$11 > sm) sm = \$11; ex += \$12 }
					END { if (!n) { printf \"%-10s no samples (gpu.sh util-install %s)\n\", box, box; exit }
						printf \"%-10s cpu %d%% avg %d%% p95 | load/thr %d%% avg %d%% p95 (%d thr) | gpu %s | vram %s | ram %d%% avg %d%% p95, free min %.0f/%.0f GB | suites %.1f avg %d max | excl %d min | %d samples\n\",
							box, nc ? cs / nc : 0, p95(C, nc), ls / n, p95(L, n), thr, ng ? sprintf(\"%d%% avg %d%% p95\", gs / ng, p95(G, ng)) : \"-\", nv ? sprintf(\"%d%% avg %d%% p95\", vs / nv, p95(V, nv)) : \"-\", rs / n, p95(R, n), mn, tot, ss / n, sm, ex, n }"
				awk -F"\t" -v since="$since" "\$1 >= since { n++; if (\$3 == \"full\" && \$4 ~ /^admit/) x++; if (\$3 == \"admit\" && \$4 ~ /^refuse/) f++; if (\$3 == \"-\") r++; if (\$3 ~ /^gate/ && \$4 ~ /^refuse/) g++ }
					END { if (n) printf \"           admission: %d decisions, adaptive would add %d, would refuse %d; adaptive refused %d, staged jobs waited for room %d min\n\", n, x, f, r, g }" ~/gpu/admit.tsv 2>/dev/null; true' ||
				echo "$b (unreachable)"
		done
		;;
	capacity)
		# One line per box: the slots heavy can still hand it. heavy --status prints this.
		echo "admission: $(adapt_mode) (0 static, log = static + record, 1 adaptive; GPU_ADAPTIVE or ${HEAVY_DIR:-/var/tmp/heavy}/gpu-adaptive)"
		for b in ${GPU_SUITE_BOXES:-ph staging02 staging}; do
			set_box "$b"
			read -r free total gb state util < <(box_capacity)
			printf '%-10s %s/%s suite slots free, %s GB free, %s, %s\n' "$BOX" "$free" "$total" "$gb" "$state" "${util//,/ }"
			if [ "$state" = io ]; then echo "           disk I/O error under ~/gpu (nightly ph-sdb-io-errors-1): box is out of the pool"; continue; fi
			"${SSHQ[@]}" 'for w in ~/gpu/suite.*.who; do [ -e "$w" ] || continue; flock -n "${w%.who}.lock" true 2>/dev/null ||
				{ r=$(cat "$w" 2>/dev/null) && [ -n "$r" ] && echo "           running: $r"; }; done' 2>/dev/null || true
			"${SSHQ[@]}" "bash -c $(printf '%q' "${RESERVE_ENV:-}"$'\n'"$GUARD_FN"$'\n''fair_pos')" 2>/dev/null | sed 's/^/           queue: /' || true
		done
		;;
	fair)
		# Queue position and wait estimate of the exclusive line (and suite offers waiting) on each box.
		for b in ${2:-${GPU_BOX:-staging staging02}}; do
			set_box "$b"; echo "== $BOX_DESC"
			"${SSHQ[@]}" "bash -c $(printf '%q' "${RESERVE_ENV:-}"$'\n'"$GUARD_FN"$'\n''fair_pos')" || echo "(unreachable)"
		done
		;;
	shot)
		shift
		shot_cmd "$@"
		;;
	route)
		shift
		route_cmd "$@"
		;;
	publish)
		shift
		publish_cmd "$@"
		;;
	blender)
		# Blender 4.3 on the desktop's RTX 2070 (Cycles: pass `--cycles-device OPTIX` after the
		# script/scene, or set it in the script). Directories named --stage are copied over and
		# --pull ones copied back, at the same absolute path: put the .blend and the output there.
		#   ./gpu.sh blender --stage ~/work/scene --pull ~/work/scene/out -- -b ~/work/scene/a.blend -o ~/work/scene/out/f_#### -f 1
		shift
		set_box "${GPU_BOX:-$(box_or_fallback staging02)}"
		SHOT_STAGE=() SHOT_PULL=()
		while [[ $# -gt 0 ]]; do
			case $1 in
				--stage) SHOT_STAGE+=("${2:?--stage needs a directory}"); shift 2 ;;
				--pull) SHOT_PULL+=("${2:?--pull needs a directory}"); shift 2 ;;
				--) shift; break ;;
				*) break ;;
			esac
		done
		rs=(-e "$RSH")
		for d in "${SHOT_STAGE[@]}"; do "${SSHQ[@]}" "mkdir -p $(printf '%q' "$d")" && rsync -az "${rs[@]}" "$d/" "$HOST:$d/"; done
		# Shared lock, like a suite or a shot: a render does not need the box to itself and must not wait out a suite.
		rc=0; "${SSH[@]}" "flock -o -s ~/gpu/.lock timeout ${GPU_TIMEOUT:-1800} $REMOTE_HOME/gpu/blender/blender $(printf '%q ' "$@")" || rc=$?
		for d in "${SHOT_PULL[@]}"; do mkdir -p "$d"; rsync "${PULL_RS[@]}" "${rs[@]}" "$HOST:$d/" "$d/" || true; done
		exit "$rc"
		;;
	py)
		shift
		py_cmd "$@"
		;;
	sync)
		sync_project "${2:-}"
		;;
	run)
		project=$(proj_name "${2:-}")
		project_dir "$project"
		shift 2
		# A function so excl can pick the box again when this one stays busy; set -e is off
		# inside it (excl calls it in a || list), hence the explicit returns.
		run_on_box() {
		# `pull` reads this to look on the box that ran it.
		mkdir -p "$HOME/.cache" && echo "$BOX" > "$HOME/.cache/gpu-last-box.$project" || return
		sync_project "$project" || return
		# Seed godot/<project>/.godot from a finished import on the box (this worktree's suite workspace, else its repo's), as
		# offer_on does for a suite workspace, so the import below is incremental instead of cold. Never fails the run.
		local repo=
		repo=$(git -C "$(proj_src "$project")" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && repo=$(basename "$(dirname "$repo")") || repo=
		[[ $repo =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || repo=
		timeout -k 5 300 "${SSH[@]}" "bash -c $(printf '%q' "$GUARD_FN"$'\n'"$SEED_WS") _$(printf '%q ' "$project" "$repo" "run:$project" "${REMOTE_ROOT#gpu/}/$project")" </dev/null || true
		# A project directory the box has not seen has no .godot (sync leaves it out), and a
		# non-editor run of that never finishes: it spun for 24 minutes holding the lock. Import
		# first, headless, whenever the class cache is missing or a source is newer than it (new glbs left
		# "Cannot open file .godot/imported/...scn" on a box that had imported before).
		# Shared, not exclusive: an import needs no GPU and must not stop the box taking suites (remote_shared).
		# A parse error there exits 3 with the errors printed (RUN_IMPORT), instead of a run that idles until GPU_TIMEOUT.
		remote_shared "import.$project" bash -c "$RUN_IMPORT" run-import "$REMOTE_HOME/$REMOTE_ROOT/$project" \
			"$REMOTE_HOME/gpu/bin/godot" "$REMOTE_HOME/gpu/run-import.$project.log" "$IMPORT_ERR_RE" || return
		idx=$GPU_INDEX
		[[ -n $idx ]] || idx=$("${SSHQ[@]}" "vulkaninfo --summary 2>/dev/null | awk '/^GPU[0-9]+:/ {g=substr(\$1,4)+0} /deviceName.*NVIDIA/ {print g; exit}'" 2>/dev/null) || true
		local xrun=(xvfb-run -a -s "-screen 0 1920x1080x24")
		if [[ ${GPU_XORG:-0} == 1 ]]; then
			ensure_xorg || return
			xrun=(env DISPLAY=:90)
		fi
		# Same rule as the shot shim: a run that asks for the compatibility renderer gets OpenGL, not a forced Vulkan driver.
		local drv=(--rendering-driver vulkan --gpu-index "${idx:-0}") a gl=0
		for a in "$@"; do
			case $a in
				gl_compatibility|--rendering-method=gl_compatibility) gl=1; drv=() ;;
				opengl3|opengl3_es|--rendering-driver=opengl3*) gl=1; drv=(); [[ " $* " == *" --rendering-method"* ]] || drv=(--rendering-method gl_compatibility) ;;
			esac
		done
		# --import needs no window: a windowed (Vulkan, Xvfb) --import crashes with signal 11 on game-airdrift and
		# game-playlot on the laptop's 1660 Ti (2026-11-15), the same projects import fine with --headless.
		local imp=0
		for a in "$@"; do [[ $a == --import ]] && imp=1; done
		if [[ $imp == 1 && " $* " != *" --headless "* ]]; then
			remote_run timeout -k 15 "${GPU_TIMEOUT:-1800}" "$REMOTE_HOME/gpu/bin/godot" --headless --path "$REMOTE_HOME/$REMOTE_ROOT/$project" "$@"
			return
		fi
		[[ $gl == 0 || ${GPU_XORG:-0} == 1 ]] || echo "gpu.sh: WARN gl_compatibility under Xvfb is Mesa's software GL, not the card; set GPU_XORG=1" >&2
		if [[ ${GPU_RELEASE:-0} == 1 ]]; then
			run_release "$project" "${xrun[@]}" -- "${drv[@]}" -- "$@"
			return
		fi
		remote_run bash -c "$RUN_WATCH" run-watch "${GPU_PARSE_WINDOW:-120}:${GPU_LOG_MAX_MB:-200}" "$REMOTE_HOME/gpu/run.$project.log" "$RUN_ERR_RE" \
			timeout -k 15 "${GPU_TIMEOUT:-1800}" "${xrun[@]}" \
			"$REMOTE_HOME/gpu/bin/godot" --path "$REMOTE_HOME/$REMOTE_ROOT/$project" \
			"${drv[@]}" "$@"
		}
		RUN_CLASS=$(run_class "$@")
		# The key is the import's: a run and an import of one project share its .godot and never overlap.
		remote_run() {
			if plan_on && [[ $RUN_CLASS != quiet ]]; then remote_beside "$RUN_CLASS" "import.$project" "$@"; else remote_locked "$@"; fi
		}
		excl run_on_box "$@"
		;;
	exec)
		shift
		[[ $# -gt 0 ]] || die "exec what?"
		excl remote_locked "$@"
		;;
	pull)
		set -- "$1" "$(proj_name "${2:-}")" "${@:3}"
		project_dir "$2"
		[[ -n "${3:-}" ]] || die "pull which path inside $2?"
		[[ -n ${GPU_BOX:-} || ! -f "$HOME/.cache/gpu-last-box.$2" ]] || set_box "$(cat "$HOME/.cache/gpu-last-box.$2")"
		# dest is a directory the path lands IN (rsync semantics), by default its own folder here.
		dest="${4:-$(proj_src "$2")/$(dirname "$3")}"
		mkdir -p "$dest"
		GPU_RSYNC_CLASS=bulk rsync -az -e "$RSH" "$HOST:$REMOTE_ROOT/$2/$3" "$dest/"
		;;
	browser-shot)
		url="${2:-}"; out="${3:-}"
		[[ -n "$url" && -n "$out" ]] || die "browser-shot <url> <out.png>"
		# --virtual-time-budget lets a page that loads for a while get there before the frame.
		# A page picture times nothing: it runs beside the suites (one at a time, the profile directory is shared).
		RUN_CLASS=light
		browser_shot() { if plan_on; then remote_beside light browser-shot "$@"; else remote_locked "$@"; fi; }
		excl browser_shot bash -c "rm -rf /tmp/gpu-chrome && timeout 180 google-chrome $CHROME_COMMON $CHROME_GPU_FLAGS \
			--user-data-dir=/tmp/gpu-chrome --virtual-time-budget=${GPU_PAGE_MS:-30000} \
			--screenshot=/tmp/gpu-browser-shot.png $(printf '%q' "$url") >/dev/null 2>&1; ls /tmp/gpu-browser-shot.png"
		mkdir -p "$(dirname "$out")"
		timeout -k 5 "${GPU_SCP_TIMEOUT:-120}" scp -q -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 "$HOST:/tmp/gpu-browser-shot.png" "$out"
		echo "$out"
		;;
	cdp)
		port="${2:-9222}"
		# Holds the lock for as long as the tunnel is up: a frame timing taken while a
		# bake runs is worthless. It refuses at once when the lock is taken (flock -n)
		# rather than queueing: a tunnel that waits looks exactly like a dead one, and
		# the queued process outlives the ssh that asked for it. Chrome is tied to this ssh's stdin, not to the ssh
		# itself: a dropped ssh does not kill a remote process, and an orphaned Chrome
		# held the lock (2026-10-18). When the tunnel ends, cat sees EOF and Chrome goes.
		echo "Chrome on $BOX_DESC, DevTools at http://127.0.0.1:$port (stop: kill this command)"
		# The trap kills both halves of the pipeline: killing this script alone left
		# tail and ssh running, so the tunnel (and the lock) outlived it.
		trap 'pkill -P $$ 2>/dev/null' EXIT INT TERM
		tail -f /dev/null | ssh "${SSH_OPTS[@]}" -o ExitOnForwardFailure=yes -L "$port:127.0.0.1:$port" ${GPU_CDP_SERVE:+-R "$GPU_CDP_SERVE:127.0.0.1:$GPU_CDP_SERVE"} "$HOST" \
			"$(cdp_lock_chain) bash -c 'rm -rf /tmp/gpu-chrome-cdp; google-chrome $CHROME_COMMON $CHROME_GPU_FLAGS \
			--user-data-dir=/tmp/gpu-chrome-cdp --remote-debugging-address=127.0.0.1 --remote-debugging-port=$port about:blank \
			>/dev/null 2>&1 & c=\$!; cat >/dev/null; kill \$c; wait \$c' || echo 'gpu.sh: $BOX_DESC is busy (lock held); ./gpu.sh status' >&2" &
		wait
		;;
	cdp-run)
		# Runs a web-client check (Playwright or any script) against the real GPU's Chrome: finds an idle
		# box, opens the cdp tunnel, runs the command with GPU_CDP_URL=http://127.0.0.1:<port> in its
		# environment (the check does chromium.connectOverCDP(process.env.GPU_CDP_URL) instead of
		# chromium.launch, which falls back to SwiftShader), then closes the tunnel. --serve PORT also
		# tunnels this machine's PORT to the box, so a page served here loads in that Chrome.
		# The cdp lock is exclusive and refuses at once, so only a box with no suite or shot running
		# can take it; this waits GPU_CDP_WAIT seconds (default 300) for one, and exits 75 if none frees.
		shift
		cport=9222 cserve=
		while [[ $# -gt 0 ]]; do
			case $1 in
				--port) cport=${2:?--port needs a number}; shift 2 ;;
				--serve) cserve=${2:?--serve needs a port}; shift 2 ;;
				--) shift; break ;;
				*) break ;;
			esac
		done
		[[ $# -gt 0 ]] || die "cdp-run [--port N] [--serve PORT] -- <command...>"
		# A box is idle only when no suite holds its lock, and suites are offered all day, so polling alone
		# starves (release smoke 9f0cccc waited 1800 s on two full boxes, 2026-11-29). After the first
		# miss it holds ~/gpu/.gate on the least busy box, as an exclusive job does, so offer refuses new
		# suites there and the running ones drain; it drops the gate just before cdp takes it itself.
		# The holder's stdin is a sleep bounded by the wait, so nothing outlives this command.
		cdl=$(( $(date +%s) + ${GPU_CDP_WAIT:-300} )) cbox= gbox= gpid=
		cdp_ungate() { if [[ -n $gpid ]]; then kill "$gpid" 2>/dev/null || true; wait "$gpid" 2>/dev/null || true; gpid=; fi; }
		trap cdp_ungate EXIT INT TERM
		while :; do
			best= bscore=
			for b in ${GPU_BOX:-${GPU_EXCL_BOXES:-staging02 staging}}; do
				set_box "$b"
				score=
				read -r score _ < <(box_excl_score "$([[ $(adapt_mode) == 1 ]] && echo 1 || echo 0)") || true
				[[ -n $score ]] || continue
				# The gate this command holds adds 100 to that box's score.
				[[ -n $gpid && $b == "$gbox" ]] && score=$((score - 100))
				if [[ $score == 0 ]]; then cbox=$b; break; fi
				if [[ -z $bscore ]] || (( score < bscore )); then best=$b bscore=$score; fi
			done
			[[ -z $cbox ]] || break
			[[ $(date +%s) -lt $cdl ]] || { echo "gpu.sh cdp-run: no box is idle (suites or a GPU job are running); not run" >&2; exit 75; }
			if [[ -z $gpid && -n $best ]] && (( bscore < 100 )); then
				set_box "$best"
				"${SSH[@]}" "cd ~/gpu 2>/dev/null && exec flock -o .gate cat >/dev/null" < <(exec sleep $(( cdl - $(date +%s) + 30 ))) &
				gpid=$! gbox=$best
				echo "gpu.sh cdp-run: holding the gate on $BOX_DESC so its $bscore suite(s) drain" >&2
			fi
			sleep 10
		done
		cdp_ungate; trap - EXIT INT TERM; sleep 2
		GPU_BOX=$cbox GPU_CDP_SERVE=$cserve "${BASH_SOURCE[0]}" cdp "$cport" >&2 &
		cpid=$!
		trap 'kill "$cpid" 2>/dev/null || true; wait "$cpid" 2>/dev/null || true' EXIT INT TERM
		up=0
		for _ in $(seq 1 60); do
			kill -0 "$cpid" 2>/dev/null || break
			if curl -fs -m 2 "http://127.0.0.1:$cport/json/version" >/dev/null 2>&1; then up=1; break; fi
			sleep 1
		done
		[[ $up == 1 ]] || { echo "gpu.sh cdp-run: Chrome on $cbox did not come up (lock taken meanwhile?)" >&2; exit 75; }
		echo "gpu.sh cdp-run: Chrome on $BOX_DESC, GPU_CDP_URL=http://127.0.0.1:$cport" >&2
		rc=0; GPU_CDP_URL="http://127.0.0.1:$cport" "$@" || rc=$?
		exit "$rc"
		;;
	both)
		# gpu.sh both [--boxes "staging staging02"] <command...>: the same GPU job on both GPU boxes at once,
		# each pinned to its box (GPU_BOX, GPU_EXCL_BOXES and GPU_SHOT_BOXES set to it, SHOT_BOX too for a
		# screenshot tool that names its files), output lines prefixed [box]; "{box}" in an argument becomes
		# the box name. For a windowed benchmark or a shot set that should be measured on both cards, e.g.
		#   tools/gpu.sh both ./game.sh perf --out .godot/perf/{box}.json      (each box against its own GPU's baseline)
		#   tools/gpu.sh both tools/gpu.sh run game-fatal-contact --quit-after 600 res://tools/client_bench.tscn
		# Exit: the highest of the per-box exit codes.
		shift
		boxes=${GPU_BOTH_BOXES:-staging staging02}
		[[ ${1:-} == --boxes ]] && { boxes=${2:?--boxes needs a list}; shift 2; }
		[[ $# -gt 0 ]] || die "both: which command?"
		pids=() n=0
		for b in $boxes; do
			args=("${@//\{box\}/$b}")
			# Tools that name their work directory by the second (perf_budget.sh) must not start in the same one.
			(( n++ == 0 )) || sleep 2
			( export GPU_BOX=$b GPU_EXCL_BOXES=$b GPU_SHOT_BOXES=$b SHOT_BOX=$b
			  "${args[@]}" 2>&1 | sed -u "s/^/[$b] /"; exit "${PIPESTATUS[0]}" ) &
			pids+=($!)
		done
		rc=0
		for pid in "${pids[@]}"; do r=0; wait "$pid" || r=$?; (( r > rc )) && rc=$r; done
		exit "$rc"
		;;
	eligible)
		# heavy asks before it lets a GPU_BOX-pinned job skip the local slots: exit 0 when `offer` could run this job on a box.
		shift
		offer_eligible "$@"
		;;
	offer)
		# Called by heavy while a build-lane job waits. 75 (EX_TEMPFAIL) is "not taken":
		# heavy keeps waiting here and offers again later. Any other code is the suite's.
		shift
		# Dead agents leave duplicate jobs behind; reap them at most every GPU_REAP_EVERY_S (default 300; 0 = never).
		if (( ${GPU_REAP_EVERY_S:-300} > 0 )); then
			rs=${HEAVY_DIR:-/var/tmp/heavy}/gpu-reap.stamp
			if [[ ! -e $rs ]] || (( $(date +%s) - $(stat -c %Y "$rs" 2>/dev/null || echo 0) >= ${GPU_REAP_EVERY_S:-300} )); then
				touch "$rs" 2>/dev/null && bash "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/gpu_queue.sh" reap >/dev/null 2>&1 || true
			fi
		fi
		offer_eligible "$@" || { [[ ${GPU_OFFER_VERBOSE:-0} == 1 ]] && echo "gpu.sh: not a suite these boxes can run" >&2; exit 75; }
		# The boxes by measured room (rank_boxes), dev02 last.
		# A real-time suite (REALTIME_SUITES above) skips ph and the laptop: staging02, then dev02.
		JOB_ARGS=("$@")
		rc=0; order=$(offer_boxes) || rc=$?
		[[ $rc == 0 ]] || exit "$rc"
		[[ -z $order ]] || order=$(rank_boxes $order)
		# A box whose copies of this job failed GPU_COPY_FAIL_MAX times is no longer offered it.
		blocked=0
		order=$(for b in $order; do
			if (( $(copyfail_count "$b" "$@") >= ${GPU_COPY_FAIL_MAX:-5} )); then echo "$b" >&3; continue; fi
			echo "$b"
		done 3>"${TMPDIR:-/tmp}/gpu-blocked.$$")
		[[ -s ${TMPDIR:-/tmp}/gpu-blocked.$$ ]] && blocked=1
		rm -f "${TMPDIR:-/tmp}/gpu-blocked.$$"
		# A box that killed this job (infra_kill) is skipped for it, unless that leaves none.
		kept=$(for b in $order; do (( $(infra_count "$b" "$@") > 0 )) || echo "$b"; done)
		[[ -z $kept ]] || order=$kept
		# A sharded suite (hv shard sets HV_SHARD=1) must never fall back to importing on dev02: once copies
		# to every usable box have failed, fail it (69) instead of 75, which leaves it to the local queue.
		if [[ -z $order && $blocked == 1 && ${HV_SHARD:-0} == 1 ]]; then
			echo "gpu.sh: copies of this sharded suite failed ${GPU_COPY_FAIL_MAX:-5}x on every box left; not falling back to dev02" >&2
			exit 69
		fi
		for b in $order; do
			# A box that did not answer is skipped for 5 minutes: heavy offers every 15 s,
			# and a 10 s connect timeout each time would be most of the wait.
			down=$(down_file "$b")
			box_down "$down" && continue
			set +e
			( offer_try "$b" "$down" )
			rc=$?
			set -e
			[[ $rc == 75 ]] || exit "$rc"
		done
		exit 75
		;;
	*)
		sed -n '3,/^# Examples:/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'
		exit 2
		;;
esac
