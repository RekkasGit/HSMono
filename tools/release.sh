#!/bin/bash
# Makes an HSMono release as a Hailstone add-on, start to finish, on Linux (or WSL2) with Docker:
#
#   tools/release.sh [--key <secret-key-file> | --unsigned] [--platform linux-x64|windows-x64 ...]
#                    [--lib <platform>=<file> ...] [--build-only] [--accept-msvc-license] [--no-build] [--upload]
#
# The version is HSMono's own (src/hsmono.hpp kHsMonoVersion), .0; the oldest Hailstone it works with is fixed in
# tools/release.cmake (MIN_CLIENT).
#
#   1. Builds HSMono alone in the client's release containers (the client's tools/docker/build.sh with
#      BUILD_TARGETS=HSMono): linux-x64 on Ubuntu 24.04, so it loads wherever the client's own release does, and
#      windows-x64 with MSVC under Wine. Into the client's build-<platform>/hailstone/plugins/hsmono/.
#   2. Packs them with tools/release.cmake (as the hsmono_release target does after a Visual Studio build): a zip a
#      platform, Mono in the Windows one's runtime/mono/ (MQ2Mono-Framework64 is cloned into a cache folder the first
#      time), the manifest by the client's make_addon.py, signed with the key and checked.
#   3. With --upload: makes the GitHub release v<version> on RekkasGit/HSMono with the three files, at the commit that
#      was built, which must be pushed already. Without it the files wait in release/<version>/, and the commands to
#      upload them (gh, or the web page) are printed.
#
# --key                  the secret key file the manifest is signed with (default ~/hailstone-keys/author.key, as the
#                        client's tools/make_addon_simple.py makes it; or make one once with hailstone_sign keygen).
#                        Keep it off GitHub and back it up: players' clients pin the first key.
# --unsigned             instead of --key: a build to review, not to publish. Each zip is also unpacked into
#                        release/<version>-review/<platform>/ to look through. Sign it afterwards with
#                        tools/release.sh --no-build (packs the same files again, then signs), or
#                        hailstone_sign sign <file> release/<version>/hailstone-addon.txt. Refuses --upload.
# --platform             build and pack only these (default both, less any --lib gives); a release for one alone warns
# --lib                  pack this library for its platform instead of building it here: one built on another machine,
#                        as windows-x64=<HSMono.dll> from Visual Studio (Release or RelWithDebInfo, target HSMono)
# --build-only           stop after the build and print where each library is: nothing packed or signed. For the machine
#                        that builds only one platform; the other one packs both, with --lib
# --accept-msvc-license  the first Windows build downloads MSVC and the Windows SDK (about 3.3 GB, into the client's
#                        .docker/msvc) under Microsoft's licence, which this accepts. Not needed once it is there, or
#                        with MSVC_DIR set to an install.
# --no-build             pack what the last build left
#
# Linux here and Windows on a Windows machine: python tools\build_windows.py there (or build the target HSMono in Visual
# Studio), then here
#   tools/release.sh --lib windows-x64=<client>/build/x64/hailstone/plugins/hsmono/HSMono.dll
# builds linux-x64 alone and packs and signs both. A library that is not of this version, or a Debug one, is refused.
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

usage="usage: tools/release.sh [--key <secret-key-file> | --unsigned] [--platform linux-x64|windows-x64 ...]
                        [--lib <platform>=<file> ...] [--build-only] [--accept-msvc-license] [--no-build] [--upload]"
die() { echo "release.sh: $*" >&2; exit 1; }
key= build=1 build_only=0 upload=0 unsigned=0 platforms=()
declare -A libs=()
while [ $# -gt 0 ]; do
    case $1 in
        --key) key=${2:?$usage}; shift 2 ;;
        --unsigned) unsigned=1; shift ;;
        --platform)
            case ${2:-} in linux-x64|windows-x64) platforms+=("$2") ;; *) die "--platform: linux-x64 or windows-x64" ;; esac
            shift 2 ;;
        --lib)
            case ${2:-} in linux-x64=?*|windows-x64=?*) ;; *) die "--lib: linux-x64=<file> or windows-x64=<file>" ;; esac
            lib=${2#*=}
            [ -f "$lib" ] || die "--lib: $lib: no such file"
            libs[${2%%=*}]=$(realpath "$lib"); shift 2 ;;
        --build-only) build_only=1; shift ;;
        --accept-msvc-license) export MSVC_ACCEPT_LICENSE=1; shift ;;
        --no-build) build=0; shift ;;
        --upload) upload=1; shift ;;
        -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        *) echo "$usage" >&2; exit 1 ;;
    esac
done
# What is built here: the platforms asked for, or both, less those --lib gives.
[ ${#platforms[@]} -gt 0 ] || for platform in linux-x64 windows-x64; do
    [ -n "${libs[$platform]:-}" ] || platforms+=("$platform")
done
for platform in "${platforms[@]}"; do
    [ -z "${libs[$platform]:-}" ] || die "$platform: --platform (build it here) or --lib (built elsewhere), not both"
done
if [ $build_only = 1 ]; then
    [ $build = 1 ] || die "--build-only and --no-build: one or the other"
    [ $upload = 0 ] || die "--build-only makes no release to --upload"
    [ ${#libs[@]} = 0 ] || die "--build-only packs nothing, so it takes no --lib"
fi

# Everything that can be found wrong before an hour of building.
if [ $build_only = 1 ]; then
    : # nothing is signed
elif [ $unsigned = 1 ]; then
    [ -z "$key" ] || die "--unsigned and --key: one or the other"
    [ $upload = 0 ] || die "--unsigned cannot --upload: players' clients pin the first key they see, so a release is signed"
else
    [ -n "$key" ] || key=$HOME/hailstone-keys/author.key
    [ -f "$key" ] || die "$key: no such key file (give --key, make one: $client/build/hailstone_sign keygen $key,
             or --unsigned for a build to review): every published release is signed"
    [ -x "$sign" ] || die "$sign: not built (build the client: cmake --build $client/build --target hailstone_sign)"
fi
for tool in git cmake python3; do command -v $tool >/dev/null || die "needs $tool"; done
if [ "$(cd "$client/plugins/hsmono" 2>/dev/null && pwd -P)" != "$here" ]; then
    die "$client/plugins/hsmono is not this checkout ($here): set HAILSTONE_CLIENT to the client it is cloned into"
fi
if [ $build = 1 ] && [ ${#platforms[@]} -gt 0 ]; then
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
[ -n "$own" ] || die "src/hsmono.hpp: no kHsMonoVersion"
version=$own.0
# A library of another version (a stale build, or one from a checkout not brought up to date) must not go out under this
# one's number: the version is in the library as a string of its own.
check_lib() { # <platform> <file>
    [ -f "$2" ] || die "$1: $2 is not built"
    LC_ALL=C grep -qaP "(?<![0-9.])${own//./\\.}\\x00" "$2" ||
        die "$1: $2 is not HSMono $own (src/hsmono.hpp): build it again from this version"
    if [ "$1" = windows-x64 ] && LC_ALL=C grep -qai 'ucrtbased\.dll\|vcruntime140d\.dll' "$2"; then
        die "$1: $2 is a Debug build, which needs Visual Studio's own DLLs: build Release or RelWithDebInfo"
    fi
}
for platform in "${!libs[@]}"; do check_lib "$platform" "${libs[$platform]}"; done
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
    file=$client/build-$platform/hailstone/plugins/hsmono/$file
    check_lib "$platform" "$file"
    if [ $build_only = 1 ]; then echo "built $platform: $file"; fi
    packs+=("$platform=$file")
done
if [ $build_only = 1 ]; then exit 0; fi
for platform in "${!libs[@]}"; do packs+=("$platform=${libs[$platform]}"); done
joined=$(IFS='|'; echo "${packs[*]}")
cmake "-DCLIENT=$client" "-DPLATFORMS=$joined" \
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
    echo "not signed: sign with tools/release.sh --no-build, then publish"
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
