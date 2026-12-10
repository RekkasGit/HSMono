# Define the separate project/target
project(HSMono LANGUAGES C CXX)

add_library(HSMono SHARED
    src/hsmono.cpp
    src/hsmono_imgui.cpp
    src/app_domains.cpp
    src/mono_loader.cpp
    src/mono_runtime.cpp
)

# Dear ImGui: the scripts draw into the client's own ImGui context (host->imgui_context), which needs this plugin to
# compile the very same Dear ImGui with the same settings (docs/plugins.md). So it takes the client's checkout and the
# client's imgui target's definitions, and compiles the core alone (no backends: the client renders).
if(NOT DEFINED imgui_SOURCE_DIR OR NOT TARGET imgui)
    message(FATAL_ERROR "HSMono needs the client's Dear ImGui (build it from the client's CMakeLists.txt)")
endif()
target_sources(HSMono PRIVATE
    ${imgui_SOURCE_DIR}/imgui.cpp
    ${imgui_SOURCE_DIR}/imgui_draw.cpp
    ${imgui_SOURCE_DIR}/imgui_tables.cpp
    ${imgui_SOURCE_DIR}/imgui_widgets.cpp
    ${imgui_SOURCE_DIR}/misc/cpp/imgui_stdlib.cpp)
target_include_directories(HSMono SYSTEM PRIVATE ${imgui_SOURCE_DIR} ${imgui_SOURCE_DIR}/misc/cpp)
target_compile_definitions(HSMono PRIVATE $<TARGET_PROPERTY:imgui,INTERFACE_COMPILE_DEFINITIONS>)
# This copy's symbols stay inside the plugin: ImGui::* must neither take over the client's nor be taken over by them
# (Linux and macOS; Windows exports nothing unmarked). The plugin's own exports are marked (HAILSTONE_API).
set_target_properties(HSMono PROPERTIES CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN ON)

# Mono is loaded at run time (mono_runtime.h), so no Mono library is linked. dlopen needs libdl on older glibc;
# CMAKE_DL_LIBS is empty where it is not needed (Windows, macOS, glibc 2.34+).
target_link_libraries(HSMono PRIVATE ${CMAKE_DL_LIBS})

# Paths here are relative to plugins/hsmono/
target_include_directories(HSMono PRIVATE "${CMAKE_SOURCE_DIR}/sdk")
target_include_directories(HSMono SYSTEM PRIVATE mono/include/mono-2.0)


set_target_properties(HSMono PROPERTIES PREFIX "" LIBRARY_OUTPUT_DIRECTORY ${HAILSTONE_TREE_DIR}/plugins/hsmono$<0:>
                                            RUNTIME_OUTPUT_DIRECTORY ${HAILSTONE_TREE_DIR}/plugins/hsmono/$<0:>)

install(TARGETS HSMono LIBRARY DESTINATION plugins COMPONENT examples EXCLUDE_FROM_ALL) # a MODULE is a LIBRARY

# A release as a Hailstone add-on, from this build (tools/release.cmake; tools/release.sh does the same after building
# both platforms in the client's release containers). Build the target hsmono_release (in Visual Studio as any other):
# it packs this build's HSMono, with Mono in runtime/mono/ on Windows, and the other platform's library when
# HSMONO_RELEASE_OTHER names one, into plugins/hsmono/release/<version>/. Not part of a normal build.
set(HSMONO_RELEASE_MIN_CLIENT "" CACHE STRING "hsmono_release: the oldest Hailstone it works with (required)")
set(HSMONO_RELEASE_VERSION "" CACHE STRING "hsmono_release: the add-on's version (default: HSMono's own, .0)")
set(HSMONO_RELEASE_KEY "" CACHE FILEPATH "hsmono_release: the secret key file the manifest is signed with (keep it off GitHub)")
set(HSMONO_RELEASE_OTHER "" CACHE STRING
    "hsmono_release: the other platform's library, built elsewhere, as PLATFORM=FILE (linux-x64=/path/HSMono.so)")
set(HSMONO_MONO_FRAMEWORK "" CACHE PATH
    "hsmono_release: a checkout of RekkasGit/MQ2Mono-Framework64 (default: cloned into a cache folder when needed)")
if(CMAKE_SYSTEM_NAME STREQUAL "Windows" AND CMAKE_SIZEOF_VOID_P EQUAL 8)
    set(hsmono_platform windows-x64)
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64)$")
    set(hsmono_platform linux-x64)
endif()
if(hsmono_platform)
    # The client's tools/make_addon.py writes the manifest and zips: Python is needed for a release alone.
    find_package(Python3 COMPONENTS Interpreter QUIET)
    set(hsmono_platforms "${hsmono_platform}=$<TARGET_FILE:HSMono>")
    if(HSMONO_RELEASE_OTHER)
        string(APPEND hsmono_platforms "|${HSMONO_RELEASE_OTHER}")
    endif()
    set(hsmono_sign "")
    set(hsmono_needs HSMono)
    if(HSMONO_RELEASE_KEY AND TARGET hailstone_sign)
        set(hsmono_sign "$<TARGET_FILE:hailstone_sign>")
        list(APPEND hsmono_needs hailstone_sign)
    endif()
    add_custom_target(hsmono_release
        COMMAND "${CMAKE_COMMAND}" "-DCLIENT=${CMAKE_SOURCE_DIR}" "-DPLATFORMS=${hsmono_platforms}"
                "-DMIN_CLIENT=${HSMONO_RELEASE_MIN_CLIENT}" "-DVERSION=${HSMONO_RELEASE_VERSION}"
                "-DKEY=${HSMONO_RELEASE_KEY}" "-DSIGN=${hsmono_sign}" "-DPYTHON=${Python3_EXECUTABLE}"
                "-DMONO_FRAMEWORK=${HSMONO_MONO_FRAMEWORK}" -P "${CMAKE_CURRENT_SOURCE_DIR}/tools/release.cmake"
        COMMENT "HSMono release (tools/release.cmake)"
        USES_TERMINAL VERBATIM)
    add_dependencies(hsmono_release ${hsmono_needs})
endif()

# Link against parent targets if needed
# target_link_libraries(HSMono PRIVATE MQ2Main)