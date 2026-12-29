#!/bin/bash
# tools/release.sh, run on a copy of the client checkout on the local disk, for a checkout kept on a network share (a
# CIFS folder shared with Windows): the share holds no symlinks and its clock runs apart from this machine's, which
# trips MSVC's unpack, Wine and ninja. Takes release.sh's options as they are:
#
#   tools/release_local.sh                  signed with ~/hailstone-keys/author.key
#   tools/release_local.sh --unsigned       a build to review
#   tools/release_local.sh --lib windows-x64=<HSMono.dll>
#                                           Linux built here, packed with a Windows library built on Windows
#
#   1. Copies the client checkout, HSMono's clone in plugins/hsmono with it (git folders included, for the version and
#      the commit), into LOCAL_COPY (default ~/local-build/<checkout's folder name>). Build folders, .docker, .claude,
#      .github and HSMono's release/ stay out; the copy's own are kept from run to run, so a build there is
#      incremental and MSVC, ccache and Wine's home stay.
#   2. Runs the copy's tools/release.sh with the options given.
#   3. Copies the copy's release/ back into this checkout's release/ (a version's folder replaced, others kept).
#
# Edit and commit here, not in the copy: each run overwrites it. Environment: LOCAL_COPY, HAILSTONE_CLIENT (the client
# checkout; default ../.. from here), and release.sh's own (HAILSTONE_SIGN defaults to this client's
# build/hailstone_sign, which the copy leaves out).
set -euo pipefail

die() { echo "release_local.sh: $*" >&2; exit 1; }
here=$(cd "$(dirname "$0")/.." && pwd -P)
client=$(cd "${HAILSTONE_CLIENT:-$here/../..}" && pwd -P)
copy=${LOCAL_COPY:-$HOME/local-build/$(basename "$client")}
command -v rsync >/dev/null || die "needs rsync"
if [ "$(cd "$client/plugins/hsmono" 2>/dev/null && pwd -P)" != "$here" ]; then
    die "$client/plugins/hsmono is not this checkout ($here): set HAILSTONE_CLIENT to the client it is cloned into"
fi
case $(cd "$(dirname "$copy")" 2>/dev/null && pwd -P)/ in "$client"/*) die "LOCAL_COPY is inside the checkout" ;; esac

# 1. Copy. Anchored folder patterns: a bare build* would leave out tools/docker/build.sh too. Excluded paths in the
# copy are kept by --delete, which is what keeps its build folders.
echo "== copying $client to $copy"
mkdir -p "$copy"
rsync -a --delete \
    --exclude=/.claude/ --exclude=/.docker/ --exclude=/.github/ \
    --exclude=/build/ --exclude='/build-*/' --exclude=/dist/ \
    --exclude=/plugins/hsmono/build/ --exclude=/plugins/hsmono/release/ \
    "$client/" "$copy/"

# 2. Build, pack (and sign or upload, as asked), from where this was started, so a relative --key still resolves.
export HAILSTONE_SIGN=${HAILSTONE_SIGN:-$client/build/hailstone_sign}
stamp=$(mktemp)
trap 'rm -f "$stamp"' EXIT
"$copy/plugins/hsmono/tools/release.sh" "$@"

# 3. Bring back what this run made (release.sh makes a version's folders anew), not older versions the copy still
# holds, which could stand over one signed here since.
if [ -d "$copy/plugins/hsmono/release" ]; then
    mkdir -p "$here/release"
    find "$copy/plugins/hsmono/release" -mindepth 1 -maxdepth 1 -type d -newer "$stamp" -print0 |
    while IFS= read -r -d '' dir; do
        name=$(basename "$dir")
        # Emptied, not removed: Windows refuses to remove a folder that is open there (Explorer), and the share
        # passes that on ("Device or resource busy").
        mkdir -p "$here/release/$name"
        find "${here:?}/release/$name" -mindepth 1 -delete
        cp -R "$dir/." "$here/release/$name/"
        echo "copied back: $here/release/$name"
    done
fi
