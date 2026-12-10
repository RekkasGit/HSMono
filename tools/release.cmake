# Packs an HSMono release as a Hailstone add-on (the client's docs/addons.md "For authors" and "A plugin's own
# runtime"), from libraries already built. Run by tools/release.sh after its container builds, and by the
# hsmono_release target (CMakeLists.txt) after a build, Visual Studio's too:
#
#   cmake -DCLIENT=<client checkout> -DPLATFORMS="linux-x64=<HSMono.so>|windows-x64=<HSMono.dll>"
#         -DMIN_CLIENT=<version> [-DVERSION=<version>] [-DKEY=<secret-key-file> -DSIGN=<hailstone_sign>]
#         [-DPYTHON=<python>] [-DMONO_FRAMEWORK=<dir>] [-DMONO_TAG=<tag>] [-DCAPS=<caps>] [-DOUT_ROOT=<dir>]
#         -P tools/release.cmake
#
#   PLATFORMS       each platform's library, PLATFORM=FILE, '|' between them (';' would split a custom command's
#                   argument). One alone makes a release for that platform alone, with a warning.
#   MIN_CLIENT      the oldest Hailstone it works with: the first with hosted add-ons and bundles. Required: an older
#                   client refuses the Windows package, and nothing here can tell which release that is.
#   VERSION         the add-on's version; its first two numbers are HSMono's own (src/hsmono.hpp kHsMonoVersion,
#                   what /mono version says). Default: that version, .0.
#   KEY, SIGN       sign the manifest with the client's hailstone_sign (none: not signed).
#   PYTHON          runs the client's tools/make_addon.py, which writes the manifest and the zips and checks what
#                   they hold as the client will (default: python3 or python on the PATH).
#   MONO_FRAMEWORK  a checkout of RekkasGit/MQ2Mono-Framework64 (default: a shallow clone, made when missing, in a
#                   cache folder). Only a windows-x64 package takes Mono: runtime/mono/, the files
#                   tools/mono-runtime.txt names, and Mono's licence files from the release MONO_TAG
#                   (default mono-6.12.0.206; MIT asks that its notices go with the files).
#   CAPS            what it asks for (default below: E3 runs any command, reads, draws, sees chat, and HSMono changes
#                   one outgoing packet)
#   OUT_ROOT        where release/<version>/ goes (default: this checkout's release/)
#
# The packages and manifest land in <OUT_ROOT>/<version>/; tools/release.sh --upload, or a GitHub release made by hand,
# publishes them.
cmake_minimum_required(VERSION 3.25)

get_filename_component(HSMONO "${CMAKE_CURRENT_LIST_DIR}/.." ABSOLUTE)
foreach(required CLIENT PLATFORMS MIN_CLIENT)
    if(NOT DEFINED ${required} OR "${${required}}" STREQUAL "")
        message(FATAL_ERROR "release.cmake: ${required} is not set (see the top of tools/release.cmake)")
    endif()
endforeach()
if(NOT EXISTS "${CLIENT}/tools/make_addon.py")
    message(FATAL_ERROR "${CLIENT}: no tools/make_addon.py (CLIENT is the Hailstone client checkout)")
endif()
if(NOT DEFINED CAPS OR CAPS STREQUAL "")
    set(CAPS "read,commands,target,actions,move,chat,events,ui,packets")
endif()
if(NOT DEFINED MONO_TAG OR MONO_TAG STREQUAL "")
    set(MONO_TAG "mono-6.12.0.206")
endif()
if(NOT DEFINED OUT_ROOT OR OUT_ROOT STREQUAL "")
    set(OUT_ROOT "${HSMONO}/release")
endif()
if(NOT DEFINED PYTHON OR PYTHON STREQUAL "")
    find_program(PYTHON NAMES python3 python)
    if(NOT PYTHON)
        message(FATAL_ERROR "release.cmake: no Python found; the client's tools/make_addon.py needs it (set PYTHON)")
    endif()
endif()

# Where downloads are kept between releases: the framework's clone and Mono's licence files.
if(DEFINED ENV{LOCALAPPDATA})
    set(cache "$ENV{LOCALAPPDATA}/hsmono-release")
elseif(DEFINED ENV{XDG_CACHE_HOME} AND NOT "$ENV{XDG_CACHE_HOME}" STREQUAL "")
    set(cache "$ENV{XDG_CACHE_HOME}/hsmono-release")
else()
    set(cache "$ENV{HOME}/.cache/hsmono-release")
endif()
if(NOT DEFINED MONO_FRAMEWORK OR MONO_FRAMEWORK STREQUAL "")
    set(MONO_FRAMEWORK "${cache}/MQ2Mono-Framework64")
endif()

# The version: HSMono's own, which /mono version reports, is its start.
file(STRINGS "${HSMONO}/src/hsmono.hpp" own REGEX "kHsMonoVersion = \"[0-9.]+\"")
string(REGEX REPLACE ".*kHsMonoVersion = \"([0-9.]+)\".*" "\\1" own "${own}")
if(own STREQUAL "")
    message(FATAL_ERROR "src/hsmono.hpp: no kHsMonoVersion")
endif()
if(NOT DEFINED VERSION OR VERSION STREQUAL "")
    set(VERSION "${own}.0")
endif()
string(FIND "${VERSION}" "${own}." at)
if(NOT at EQUAL 0)
    message(FATAL_ERROR "VERSION ${VERSION} does not start with HSMono's own ${own}. (src/hsmono.hpp kHsMonoVersion)")
endif()

set(out "${OUT_ROOT}/${VERSION}")
set(stage "${OUT_ROOT}/stage-${VERSION}")
file(REMOVE_RECURSE "${out}" "${stage}")
file(MAKE_DIRECTORY "${out}" "${stage}")

# What of Mono goes into runtime/mono/: tools/mono-runtime.txt's lines, in order (a '-' line leaves out what an earlier
# one took). A glob's * stays in its folder, as the list says.
function(take_mono to)
    set(src "${MONO_FRAMEWORK}/resources/Mono/64bit")
    if(NOT IS_DIRECTORY "${src}")
        find_program(GIT NAMES git REQUIRED)
        message(STATUS "Cloning RekkasGit/MQ2Mono-Framework64 into ${MONO_FRAMEWORK} (about 640 MB)")
        get_filename_component(parent "${MONO_FRAMEWORK}" DIRECTORY)
        file(MAKE_DIRECTORY "${parent}")
        execute_process(COMMAND "${GIT}" clone --depth 1 https://github.com/RekkasGit/MQ2Mono-Framework64.git
                                "${MONO_FRAMEWORK}" COMMAND_ERROR_IS_FATAL ANY)
    endif()
    set(pairs "") # "<place>|<source>", both relative
    file(STRINGS "${HSMONO}/tools/mono-runtime.txt" lines)
    foreach(line IN LISTS lines)
        string(STRIP "${line}" line)
        if(line STREQUAL "" OR line MATCHES "^#")
            continue()
        endif()
        set(drop FALSE)
        if(line MATCHES "^- ")
            set(drop TRUE)
            string(SUBSTRING "${line}" 2 -1 line)
            string(STRIP "${line}" line)
        endif()
        set(place "")
        string(FIND "${line}" "->" arrow)
        if(arrow GREATER -1)
            string(SUBSTRING "${line}" 0 ${arrow} pattern)
            math(EXPR after "${arrow} + 2")
            string(SUBSTRING "${line}" ${after} -1 place)
            string(STRIP "${pattern}" pattern)
            string(STRIP "${place}" place)
        else()
            set(pattern "${line}")
        endif()
        file(GLOB found LIST_DIRECTORIES false RELATIVE "${src}" "${src}/${pattern}")
        if(NOT found)
            message(FATAL_ERROR "mono-runtime.txt: ${pattern} matches nothing in ${src}")
        endif()
        if(drop)
            set(kept "")
            foreach(pair IN LISTS pairs)
                string(FIND "${pair}" "|" bar)
                math(EXPR after "${bar} + 1")
                string(SUBSTRING "${pair}" ${after} -1 from)
                if(NOT from IN_LIST found)
                    list(APPEND kept "${pair}")
                endif()
            endforeach()
            set(pairs "${kept}")
            continue()
        endif()
        list(LENGTH found count)
        foreach(from IN LISTS found)
            if(place STREQUAL "")
                set(dest "${from}")
            elseif(count EQUAL 1)
                set(dest "${place}")
            else()
                get_filename_component(name "${from}" NAME)
                set(dest "${place}/${name}")
            endif()
            list(APPEND pairs "${dest}|${from}")
        endforeach()
    endforeach()
    list(REMOVE_DUPLICATES pairs)
    list(LENGTH pairs count)
    foreach(pair IN LISTS pairs)
        string(FIND "${pair}" "|" bar)
        string(SUBSTRING "${pair}" 0 ${bar} dest)
        math(EXPR after "${bar} + 1")
        string(SUBSTRING "${pair}" ${after} -1 from)
        get_filename_component(dir "${to}/${dest}" DIRECTORY)
        file(MAKE_DIRECTORY "${dir}")
        file(COPY_FILE "${src}/${from}" "${to}/${dest}")
    endforeach()
    message(STATUS "runtime/mono: ${count} files from ${MONO_FRAMEWORK}")
    # What HSMono (src/mono_runtime.cpp) looks for before it uses a runtime folder.
    foreach(needed mono-2.0-sgen.dll lib/mono/4.5/mscorlib.dll etc/mono/config)
        if(NOT EXISTS "${to}/${needed}")
            message(FATAL_ERROR "runtime/mono/${needed} is missing: src/mono_runtime.cpp needs it")
        endif()
    endforeach()

    set(notices "${cache}/notices-${MONO_TAG}")
    file(MAKE_DIRECTORY "${notices}")
    foreach(name LICENSE PATENTS.TXT THIRD-PARTY-NOTICES.TXT)
        if(NOT EXISTS "${notices}/${name}")
            message(STATUS "Fetching Mono's ${name} (${MONO_TAG})")
            file(DOWNLOAD "https://raw.githubusercontent.com/mono/mono/${MONO_TAG}/${name}" "${notices}/${name}.part"
                 TLS_VERIFY ON STATUS got)
            list(GET got 0 code)
            if(NOT code EQUAL 0)
                file(REMOVE "${notices}/${name}.part")
                message(FATAL_ERROR "Mono's ${name} could not be fetched: ${got}")
            endif()
            file(RENAME "${notices}/${name}.part" "${notices}/${name}")
        endif()
        file(COPY_FILE "${notices}/${name}" "${to}/${name}")
    endforeach()
    file(WRITE "${to}/README.txt"
"Mono (${MONO_TAG}, 64-bit Windows), as its installer lays it out, trimmed to what HSMono loads: the runtime, its class
libraries and their configuration. Taken from RekkasGit/MQ2Mono-Framework64; the list is HSMono's
tools/mono-runtime.txt. Mono is MIT licensed (LICENSE); its other notices are in THIRD-PARTY-NOTICES.TXT and
PATENTS.TXT. Source: https://github.com/mono/mono/tree/${MONO_TAG}
")
endfunction()

# Each platform's folder: its library, and Windows's Mono.
string(REPLACE "|" ";" platforms "${PLATFORMS}")
set(platform_args "")
set(names "")
foreach(entry IN LISTS platforms)
    string(FIND "${entry}" "=" eq)
    if(eq LESS 1)
        message(FATAL_ERROR "PLATFORMS: ${entry} is not PLATFORM=FILE")
    endif()
    string(SUBSTRING "${entry}" 0 ${eq} platform)
    math(EXPR after "${eq} + 1")
    string(SUBSTRING "${entry}" ${after} -1 library)
    if(NOT EXISTS "${library}")
        message(FATAL_ERROR "${platform}: ${library} is not built")
    endif()
    file(MAKE_DIRECTORY "${stage}/${platform}")
    file(COPY "${library}" DESTINATION "${stage}/${platform}")
    if(platform STREQUAL "windows-x64")
        take_mono("${stage}/${platform}/runtime/mono")
    endif()
    list(APPEND platform_args --platform "${platform}=${stage}/${platform}")
    list(APPEND names "${platform}")
endforeach()
if(NOT "linux-x64" IN_LIST names OR NOT "windows-x64" IN_LIST names)
    message(WARNING "This release has a package for ${names} alone: players on the other system cannot install it. "
                    "Give both libraries (PLATFORMS, or HSMONO_RELEASE_OTHER for the hsmono_release target).")
endif()

# The manifest and the zips, by the client's own packer.
execute_process(COMMAND "${PYTHON}" "${CLIENT}/tools/make_addon.py" --name hsmono --kind plugin --version "${VERSION}"
                        --caps "${CAPS}" --min-client "${MIN_CLIENT}" --author RekkasGit
                        --description "Runs MQ2Mono's .NET scripts, such as E3Next, inside Hailstone."
                        --hosts apps=managed,native --bundles runtime/mono=managed,native
                        ${platform_args} --out "${out}"
                RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "make_addon.py refused the release (above)")
endif()

if(DEFINED KEY AND NOT KEY STREQUAL "")
    if(NOT DEFINED SIGN OR NOT EXISTS "${SIGN}")
        message(FATAL_ERROR "KEY is set but SIGN (the client's hailstone_sign) is not built")
    endif()
    execute_process(COMMAND "${SIGN}" sign "${KEY}" "${out}/hailstone-addon.txt" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${SIGN}" public "${KEY}" OUTPUT_VARIABLE public OUTPUT_STRIP_TRAILING_WHITESPACE
                    COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${SIGN}" verify "${public}" "${out}/hailstone-addon.txt" COMMAND_ERROR_IS_FATAL ANY)
else()
    message(WARNING "Not signed (KEY unset): players' clients pin the first key they see, so sign every release.")
endif()

file(REMOVE_RECURSE "${stage}")
message(STATUS "HSMono ${VERSION} is in ${out}: upload its files to a GitHub release v${VERSION} "
               "(tools/release.sh --upload does it with gh)")
