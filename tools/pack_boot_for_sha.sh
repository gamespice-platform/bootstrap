#!/usr/bin/env bash
# Build a game's release pack for one commit the way gs-ci's release.yml does, then run gs-ci's check-pack-boot.sh on it
# against a released server. Exit code = check-pack-boot.sh's (0 boots, 1 does not, 2 could not judge); 9x = setup failed.
# It is the (c) of release_health.py's "The pack boots on a released server" supersede:
#   release_health.py repo OWNER/game-x --sha SHA --boot-cmd 'ssh ph-tmc-dev bash -s < tools/pack_boot_for_sha.sh'
# (release_health exports GS_BOOT_SLUG, GS_BOOT_SHA, GS_BOOT_SERVER; ssh does not forward them, so pass them inline:
#  --boot-cmd 'ssh ph-tmc-dev "GS_BOOT_SLUG=$GS_BOOT_SLUG GS_BOOT_SHA=$GS_BOOT_SHA GS_BOOT_SERVER=$GS_BOOT_SERVER bash -s" < tools/pack_boot_for_sha.sh').
# Needs: git, python3, unzip, zip (or a shim on PATH), network to github.com. Env: GS_CI_REF (default v1.4.14), GS_CLOUD_REF (default: the ref ci's release.yml checks out), DEPS_TOKEN (never printed).
set -uo pipefail
SLUG="${GS_BOOT_SLUG:?}"; SHA="${GS_BOOT_SHA:?}"; SERVER="${GS_BOOT_SERVER:?}"
W="${GS_BOOT_WORK:-$HOME/scratch/pack-boot-$$}"; rm -rf "$W"; mkdir -p "$W"; cd "$W" || exit 90
name="${SLUG#*/}"; url() { echo "https://${DEPS_TOKEN:+x-access-token:$DEPS_TOKEN@}github.com/$1.git"; }
git clone -q "$(url "$SLUG")" project && git -C project checkout -q "$SHA" || { echo "cannot check out $SLUG@$SHA" >&2; exit 92; }
# the game pins an older ci for the workflow; the check script comes from the newest ci tag that has the fix
CI_REF="${GS_CI_REF:-v1.4.14}"
git clone -q "$(url gamespice-platform/ci)" gs-ci && git -C gs-ci checkout -q "$CI_REF" || exit 90
CLOUD_REF="${GS_CLOUD_REF:-$(sed -n 's/^ *ref: \([0-9a-f]\{40\}\)$/\1/p' gs-ci/.github/workflows/release.yml | head -1)}"
git clone -q "$(url gamespice-platform/cloud)" gs-cloud && git -C gs-cloud checkout -q "$CLOUD_REF" || exit 91
GODOT="$(gs-ci/scripts/fetch-godot.sh --dest "$HOME/.godot-ci/$(gs-ci/scripts/fetch-godot.sh --version)")" || exit 93
export GODOT GS_CLOUD="$W/gs-cloud"
gs-ci/scripts/resolve-deps.sh project > resolve.log 2>&1 || { tail -15 resolve.log >&2; exit 94; }
timeout 900 "$GODOT" --headless --path project --import > import.log 2>&1 || true
gs-ci/scripts/package.sh project 0.0.0 --out dist --name "$name" --pack > package.log 2>&1 || { tail -15 package.log >&2; exit 95; }
export SERVER_COMPAT_OUT="$W/server-compat" GS_CORE="$W/project/addons/gs_core"
rc=0
for z in dist/*-pack.zip; do
    gs-ci/scripts/server-compat.sh "$z" --server-ref "$SERVER" > compat.log 2>&1 || { tail -8 compat.log >&2; exit 2; }
    gs-ci/scripts/check-pack-boot.sh "$z" --compat-out "$SERVER_COMPAT_OUT" --gs-cloud "$GS_CLOUD" > boot.log 2>&1 || rc=$?
    sed -E 's/(x-access-token:)[^@]*@/\1***@/' boot.log | tail -12
done
exit $rc
