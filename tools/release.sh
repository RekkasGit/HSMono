#!/bin/bash
# Makes an HSMono release as a Hailstone add-on, start to finish, on Linux (or WSL2) with Docker:
#
#   tools/release.sh --min-client <version> --key <secret-key-file> | --unsigned [--version <version>]
#                    [--platform linux-x64|windows-x64 ...] [--accept-msvc-license] [--no-build] [--upload]
#
#   1. Builds HSMono alone in the client's release containers (the client's tools/docker/build.sh with
#      BUILD_TARGETS=HSMono): linux-x64 on Ubuntu 24.04, so it loads wherever the client's own release does, and
#      windows-x64 with MSVC under Wine. Into the client's build-<platform>/hailstone/plugins/hsmono/.
#   2. Packs them with tools/release.cmake (as the hsmono_release target does after a Visual Studio build): a zip a
#      platform, Mono in the Windows one's runtime/mono/ (MQ2Mono-Framework64 is cloned into a cache folder the first
#      time), the manifest by the client's make_addon.py, signed with --key and checked.
#   3. With --upload: makes the GitHub release v<version> on RekkasGit/HSMono with the three files, at the commit that
#      was built, which must be pushed already. Without it the files wait in release/<version>/, and the commands to
#      upload them (gh, or the web page) are printed.
#
# --min-client           the oldest Hailstone it works with: the first with hosted add-ons and bundles (required)
# --key                  the secret key file the manifest is signed with (make one once with the client's
#                        hailstone_sign keygen, keep it off GitHub, back it up: players' clients pin the first key)
# --unsigned             instead of --key: a build to review, not to publish. Each zip is also unpacked into
#                        release/<version>-review/<platform>/ to look through. Sign it afterwards with
#                        tools/release.sh ... --key <file> --no-build (packs the same files again, then signs), or
#                        hailstone_sign sign <file> release/<version>/hailstone-addon.txt. Refuses --upload.
# --version              default: HSMono's own (src/hsmono.hpp kHsMonoVersion), .0
# --platform             build and pack only these (default both); a release for one alone warns
# --accept-msvc-license  the first Windows build downloads MSVC and the Windows SDK (about 3.3 GB, into the client's
#                        .docker/msvc) under Microsoft's licence, which this accepts. Not needed once it is there, or
#                        with MSVC_DIR set to an install.
# --no-build             pack what the last build left
#
# Needs: Docker with Compose v2 that this user may use (in the docker group), git, cmake, python3; the client checkout
# HSMono is cloned into as plugins/hsmono, with its build/hailstone_sign built; gh signed in, for --upload.
#
# Environment: HAILSTONE_CLIENT (the client checkout; default ../.. from here), HAILSTONE_SIGN (default the client's
# build/hailstone_sign), REPO (default RekkasGit/HSMono), MSVC_DIR, and release.cmake's MONO_FRAMEWORK, MONO_TAG, CAPS.
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd -P)
client=$(cd "${HAILSTONE_CLIENT:-$here/../..}" && pwd -P)
sign=${HAILSTONE_SIGN:-$client/build/hailstone_sign}
repo=${REPO:-RekkasGit/HSMono}

usage="usage: tools/release.sh --min-client <version> --key <secret-key-file> | --unsigned [--version <version>]
                        [--platform linux-x64|windows-x64 ...] [--accept-msvc-license] [--no-build] [--upload]"
die() { echo "release.sh: $*" >&2; exit 1; }
min_client= version= key= build=1 upload=0 unsigned=0 platforms=()
while [ $# -gt 0 ]; do
    case $1 in
        --min-client) min_client=${2:?$usage}; shift 2 ;;
        --version) version=${2:?$usage}; shift 2 ;;
        --key) key=${2:?$usage}; shift 2 ;;
        --unsigned) unsigned=1; shift ;;
        --platform)
            case ${2:-} in linux-x64|windows-x64) platforms+=("$2") ;; *) die "--platform: linux-x64 or windows-x64" ;; esac
            shift 2 ;;
        --accept-msvc-license) export MSVC_ACCEPT_LICENSE=1; shift ;;
        --no-build) build=0; shift ;;
        --upload) upload=1; shift ;;
        -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        *) echo "$usage" >&2; exit 1 ;;
    esac
done
[ ${#platforms[@]} -gt 0 ] || platforms=(linux-x64 windows-x64)

# Everything that can be found wrong before an hour of building.
[ -n "$min_client" ] || die "--min-client is required (the first Hailstone with hosted add-ons and bundles)"
if [ $unsigned = 1 ]; then
    [ -z "$key" ] || die "--unsigned and --key: one or the other"
    [ $upload = 0 ] || die "--unsigned cannot --upload: players' clients pin the first key they see, so a release is signed"
else
    [ -n "$key" ] || die "--key is required (or --unsigned for a build to review): every published release is signed"
    [ -f "$key" ] || die "$key: no such key file (make one: $client/build/hailstone_sign keygen <file>)"
    [ -x "$sign" ] || die "$sign: not built (build the client: cmake --build $client/build --target hailstone_sign)"
fi
for tool in git cmake python3; do command -v $tool >/dev/null || die "needs $tool"; done
if [ "$(cd "$client/plugins/hsmono" 2>/dev/null && pwd -P)" != "$here" ]; then
    die "$client/plugins/hsmono is not this checkout ($here): set HAILSTONE_CLIENT to the client it is cloned into"
fi
if [ $build = 1 ]; then
    command -v docker >/dev/null || die "needs Docker (with Compose v2)"
    if ! docker info >/dev/null 2>&1; then
        die "Docker refuses this user. Once: sudo usermod -aG docker $USER, then log out and in (or run: newgrp docker).
             Check with: docker info"
    fi
    if [[ " ${platforms[*]} " == *" windows-x64 "* ]] && [ -z "${MSVC_ACCEPT_LICENSE:-}" ] &&
            [ ! -x "${MSVC_DIR:-$HOME/opt/msvc}/bin/x64/cl" ] && [ ! -x "$client/.docker/msvc/bin/x64/cl" ]; then
        die "no MSVC for the Windows build yet: run with --accept-msvc-license to download it (about 3.3 GB, once),
             or set MSVC_DIR to an msvc-wine install"
    fi
fi
own=$(sed -n 's/.*kHsMonoVersion = "\([0-9.]*\)".*/\1/p' "$here/src/hsmono.hpp" | head -1)
[ -n "$version" ] || version=$own.0
commit=$(git -C "$here" rev-parse HEAD)
dirty=0
if ! git -C "$here" diff --quiet --ignore-cr-at-eol HEAD -- ||
        [ -n "$(git -C "$here" ls-files --others --exclude-standard -- src tools CMakeLists.txt)" ]; then
    dirty=1
fi
if [ $upload = 1 ]; then
    command -v gh >/dev/null || die "--upload needs gh, signed in (gh auth login)"
    [ $dirty = 0 ] || die "--upload: commit HSMono's changes first, so the release's tag names what was built"
    git -C "$here" fetch -q origin
    [ -n "$(git -C "$here" branch -r --contains "$commit")" ] || die "--upload: push $commit first (git push)"
    if gh release view "v$version" --repo "$repo" >/dev/null 2>&1; then die "v$version is released already on $repo"; fi
elif [ $dirty = 1 ]; then
    echo "warning: HSMono has uncommitted changes; the packages are built from the files as they are" >&2
fi

# 1. Build.
if [ $build = 1 ]; then
    for platform in "${platforms[@]}"; do
        echo "== building HSMono for $platform"
        (cd "$client" && BUILD_TARGETS=HSMono tools/docker/build.sh "$platform" --no-test)
    done
fi

# 2. Pack and sign.
packs=()
for platform in "${platforms[@]}"; do
    file=HSMono.so
    [ "$platform" = windows-x64 ] && file=HSMono.dll
    packs+=("$platform=$client/build-$platform/hailstone/plugins/hsmono/$file")
done
joined=$(IFS='|'; echo "${packs[*]}")
cmake "-DCLIENT=$client" "-DPLATFORMS=$joined" "-DMIN_CLIENT=$min_client" "-DVERSION=$version" \
      "-DKEY=$key" "-DSIGN=${key:+$sign}" "-DMONO_FRAMEWORK=${MONO_FRAMEWORK:-}" "-DMONO_TAG=${MONO_TAG:-}" \
      "-DCAPS=${CAPS:-}" -P "$here/tools/release.cmake"
out=$here/release/$version
ls -l "$out"

# A build to review: every zip unpacked beside, not in, release/<version>/ (whose files are what gets uploaded).
if [ $unsigned = 1 ]; then
    review=$here/release/$version-review
    rm -rf "$review"
    for zip in "$out"/*.zip; do
        platform=${zip%.zip}
        platform=${platform##*-$version-}
        mkdir -p "$review/$platform"
        (cd "$review/$platform" && cmake -E tar xf "$zip")
    done
    cp "$out/hailstone-addon.txt" "$review/"
    echo "review copy (unpacked): $review"
    echo "not signed: sign with tools/release.sh ... --key <file> --no-build, then publish"
    exit 0
fi

# 3. Publish.
if [ $upload = 1 ]; then
    gh release create "v$version" "$out"/* --repo "$repo" --target "$commit" --title "HSMono $version" \
        --notes "HSMono $version as a Hailstone add-on. Paste https://github.com/$repo into Add-ons to install it."
    echo "released v$version to https://github.com/$repo/releases/tag/v$version"
else
    cat <<EOF

Not uploaded. To publish, commit and push HSMono, then either:
  tools/release.sh ... --no-build --upload          (here, with gh)
  gh release create v$version "$out"/* --repo $repo --target <pushed commit> --title "HSMono $version"
or on https://github.com/$repo/releases/new: tag v$version, attach the three files in $out, publish (not as a
pre-release or a draft: the client reads the latest release).
EOF
fi
