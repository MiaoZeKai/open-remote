# SPDX-License-Identifier: GPL-3.0-only
# OpenRemote original portions only. Copyright (c) 2026 pepedd864.
# See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
# Third-party materials retain their own licenses. See THIRD_PARTY.md.

# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(openremote_app LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "OpenRemote")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd4100)
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# LGPL 2.1+ FFmpeg DLLs (avcodec-62.dll, avutil-60.dll) + licenses/ built via
# scripts/build-windows-ffmpeg.sh, loaded dynamically at runtime for Intel QSV
# and hardware encoder fallback. Builds without the SDK use
# direct vendor SDKs or Media Foundation.
if(DEFINED ENV{OPENREMOTE_FFMPEG_SDK_DIR} AND NOT "$ENV{OPENREMOTE_FFMPEG_SDK_DIR}" STREQUAL "")
  file(TO_CMAKE_PATH "$ENV{OPENREMOTE_FFMPEG_SDK_DIR}" OPENREMOTE_FFMPEG_SDK)
  if(NOT EXISTS "${OPENREMOTE_FFMPEG_SDK}/bin/avcodec-62.dll" OR
     NOT EXISTS "${OPENREMOTE_FFMPEG_SDK}/bin/avutil-60.dll" OR
     NOT EXISTS "${OPENREMOTE_FFMPEG_SDK}/licenses/COPYING.LGPLv2.1")
    message(FATAL_ERROR "OPENREMOTE_FFMPEG_SDK_DIR is incomplete: ${OPENREMOTE_FFMPEG_SDK}")
  endif()
  install(FILES "${OPENREMOTE_FFMPEG_SDK}/bin/avcodec-62.dll"
    "${OPENREMOTE_FFMPEG_SDK}/bin/avutil-60.dll"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/ffmpeg" COMPONENT Runtime)
  install(DIRECTORY "${OPENREMOTE_FFMPEG_SDK}/licenses"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/ffmpeg" COMPONENT Runtime)
endif()

# The Go `open-remote` helper (WebRTC transport for remote sessions), built with
# `GOOS=windows go build -o .build/open-remote-windows.exe ./cmd/open-remote` at the
# repository root, or named by OPENREMOTE_HELPER_EXE.
set(OPENREMOTE_HELPER "$ENV{OPENREMOTE_HELPER_EXE}")
if(NOT OPENREMOTE_HELPER)
  set(OPENREMOTE_HELPER "${CMAKE_CURRENT_SOURCE_DIR}/../../../.build/open-remote-windows.exe")
endif()
if(EXISTS "${OPENREMOTE_HELPER}")
  install(FILES "${OPENREMOTE_HELPER}" DESTINATION "${CMAKE_INSTALL_PREFIX}" RENAME "open-remote.exe"
    COMPONENT Runtime)
else()
  message(WARNING "open-remote helper not found at ${OPENREMOTE_HELPER}: remote sessions will be unavailable")
endif()

# The virtual display driver, installed from Settings (`open-remote service
# vdd-install` reads vdd\MttVDD.inf next to it).
set(OPENREMOTE_VDD_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../packages/openremote_native/windows/vdd")
install(FILES "${OPENREMOTE_VDD_DIR}/MttVDD.inf" "${OPENREMOTE_VDD_DIR}/mttvdd.cat" "${OPENREMOTE_VDD_DIR}/MttVDD.dll"
  "${OPENREMOTE_VDD_DIR}/LICENSE.txt" DESTINATION "${CMAKE_INSTALL_PREFIX}/vdd" COMPONENT Runtime)

# The signed ViGEmBus installer for the virtual controller (`open-remote service
# gamepad-install`), downloaded once and checked. OPENREMOTE_VIGEMBUS_EXE names a
# local copy for builds without network access.
set(OPENREMOTE_VIGEMBUS_NAME "ViGEmBus_1.22.0_x64_x86_arm64.exe")
set(OPENREMOTE_VIGEMBUS_SHA256 "89220a7865076b342892f98865f3499fb7c4cfd673159e89d352c360fd014c6a")
set(OPENREMOTE_VIGEMBUS "${CMAKE_BINARY_DIR}/vigembus/${OPENREMOTE_VIGEMBUS_NAME}")
if(DEFINED ENV{OPENREMOTE_VIGEMBUS_EXE} AND NOT "$ENV{OPENREMOTE_VIGEMBUS_EXE}" STREQUAL "")
  file(TO_CMAKE_PATH "$ENV{OPENREMOTE_VIGEMBUS_EXE}" OPENREMOTE_VIGEMBUS_SOURCE)
  configure_file("${OPENREMOTE_VIGEMBUS_SOURCE}" "${OPENREMOTE_VIGEMBUS}" COPYONLY)
  file(SHA256 "${OPENREMOTE_VIGEMBUS}" OPENREMOTE_VIGEMBUS_ACTUAL)
  if(NOT OPENREMOTE_VIGEMBUS_ACTUAL STREQUAL OPENREMOTE_VIGEMBUS_SHA256)
    message(FATAL_ERROR "OPENREMOTE_VIGEMBUS_EXE is not ViGEmBus 1.22.0")
  endif()
else()
  # Skips the download when the file is already there with this hash.
  file(DOWNLOAD "https://github.com/nefarius/ViGEmBus/releases/download/v1.22.0/${OPENREMOTE_VIGEMBUS_NAME}"
    "${OPENREMOTE_VIGEMBUS}" EXPECTED_HASH SHA256=${OPENREMOTE_VIGEMBUS_SHA256} TLS_VERIFY ON)
endif()
install(FILES "${OPENREMOTE_VIGEMBUS}"
  "${CMAKE_CURRENT_SOURCE_DIR}/../../../packages/openremote_native/windows/vigem/LICENSE-ViGEmBus.txt"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/vigembus" COMPONENT Runtime)

# Copy the native assets provided by the hook/build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
