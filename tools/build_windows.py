#!/usr/bin/env python3
r"""Builds HSMono.dll for a release, on Windows with Visual Studio.

  python tools\build_windows.py
  python tools\build_windows.py --config RelWithDebInfo

The Windows half of a release whose Linux half is built on another machine. It builds the target HSMono alone in the
client's Visual Studio build folder (--build, default the client's build\x64), always from clean objects, then checks
that the DLL is of this version (src/hsmono.hpp kHsMonoVersion) and not a Debug one. It packs, signs and publishes
nothing: tools/release_local.sh --lib does that on Linux, with the command printed at the end.

The DLL lands in <build>\hailstone\plugins\hsmono\, the development client's own plugin folder.

Needs: the client checkout HSMono is cloned into as plugins\hsmono, its build folder configured for Visual Studio
(CMake says how when it is not there), and Python 3. No Docker, key or GitHub sign-in.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def die(message):
    sys.exit(f"build_windows.py: {message}")


def hsmono_version():
    path = os.path.join(REPO, "src", "hsmono.hpp")
    try:
        with open(path, encoding="utf-8-sig") as f:
            found = re.search(r'kHsMonoVersion = "([0-9.]+)"', f.read())
    except OSError as e:
        die(f"cannot read {path} for the version ({e})")
    if not found:
        die(f"{path}: no kHsMonoVersion")
    return found.group(1)


def cache_value(build, name):
    with open(os.path.join(build, "CMakeCache.txt"), encoding="utf-8", errors="replace") as f:
        found = re.search(rf"^{re.escape(name)}:[^=]*=(.*)$", f.read(), re.MULTILINE)
    return found.group(1).strip() if found else ""


def find_cmake(build):
    # The CMake that made the build folder, else the one on the PATH.
    made_with = cache_value(build, "CMAKE_COMMAND")
    if made_with and os.path.isfile(made_with):
        return made_with
    return shutil.which("cmake") or die("no cmake: install CMake, or run this from a Developer Command Prompt")


def remove_objects(build, config):
    # A checkout on a network share, whose clock runs apart from this machine's, can leave an old object looking newer
    # than its changed source, and MSBuild then keeps it. So HSMono's own objects go first (some ten files). Not
    # cmake --clean-first: with Visual Studio that cleans the whole client.
    folder = os.path.join(build, "plugins", "hsmono", "HSMono.dir", config)
    for root, _, files in os.walk(folder):
        for name in files:
            if name.lower().endswith(".obj"):
                os.remove(os.path.join(root, name))


def check_dll(path, version):
    # As tools/release.sh checks a --lib: the version is in the library as a string of its own.
    if not os.path.isfile(path):
        die(f"the build made no {path}")
    with open(path, "rb") as f:
        data = f.read()
    if not re.search(rb"(?<![0-9.])" + re.escape(version.encode("ascii")) + rb"\x00", data):
        die(f"{path} is not HSMono {version} (src/hsmono.hpp)")
    if re.search(rb"ucrtbased\.dll|vcruntime140d\.dll", data, re.IGNORECASE):
        die(f"{path} is a Debug build, which needs Visual Studio's own DLLs")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--client", default=os.environ.get("HAILSTONE_CLIENT", os.path.dirname(os.path.dirname(REPO))),
                    help="the Hailstone client checkout (default: HAILSTONE_CLIENT, else the one this is cloned into)")
    ap.add_argument("--build", help=r"its Visual Studio build folder (default: build\x64 in the client)")
    ap.add_argument("--config", choices=("Release", "RelWithDebInfo"), default="Release", help="default: Release")
    a = ap.parse_args()

    if sys.platform != "win32":
        die("this builds with Visual Studio, on Windows; on Linux use tools/release_local.sh")
    client = os.path.abspath(a.client)
    clone = os.path.join(client, "plugins", "hsmono")
    if not os.path.isdir(clone) or not os.path.samefile(clone, REPO):
        die(f"{clone} is not this checkout ({REPO}): give --client, the client it is cloned into")
    build = os.path.abspath(a.build or os.path.join(client, "build", "x64"))
    if not os.path.isfile(os.path.join(build, "CMakeCache.txt")):
        die(f'{build} is not configured. Once: cmake -S "{client}" -B "{build}" -A x64')
    if not cache_value(build, "CMAKE_GENERATOR").startswith("Visual Studio"):
        die(f"{build} is not a Visual Studio build folder: give --build")

    version = hsmono_version()
    dll = os.path.join(build, "hailstone", "plugins", "hsmono", "HSMono.dll")
    print(f"== building HSMono {version} ({a.config}) in {build}", flush=True)
    cmake = find_cmake(build)
    remove_objects(build, a.config)
    if subprocess.run([cmake, "--build", build, "--config", a.config, "--target", "HSMono", "--parallel"]).returncode:
        die("the build failed (above)")
    check_dll(dll, version)

    print(f"\nHSMono {version} for Windows: {dll}  {os.path.getsize(dll)} bytes")
    try:
        lib = os.path.relpath(dll, REPO).replace("\\", "/")
    except ValueError:  # on another drive
        lib = "<this HSMono.dll>"
    print("Next, on Linux, from plugins/hsmono (builds the Linux half, packs both and signs):\n"
          f"  tools/release_local.sh --lib windows-x64={lib}")


if __name__ == "__main__":
    main()
