# SPDX-License-Identifier: GPL-3.0-only
# OpenRemote original portions only. Copyright (c) 2026 pepedd864.
# See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
# Third-party materials retain their own licenses. See THIRD_PARTY.md.

cmake_minimum_required(VERSION 3.16)
project(openremote_linux_worker LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(Threads REQUIRED)
find_package(ZLIB REQUIRED)
find_package(PkgConfig REQUIRED)

pkg_check_modules(X11 REQUIRED x11 xext xdamage xrandr xtst xfixes)

set(OPENREMOTE_FFMPEG_SDK "" CACHE PATH "Path to LGPL FFmpeg Linux SDK (with include/ and lib/)")
if(NOT OPENREMOTE_FFMPEG_SDK AND DEFINED OPENREMOTE_FFMPEG_DIR)
  set(OPENREMOTE_FFMPEG_SDK "${OPENREMOTE_FFMPEG_DIR}")
endif()

set(WORKER_SOURCES
  linux_ffmpeg.cpp
  linux_x11_capture.cpp
  linux_x11_input.cpp
  linux_x11_cursor.cpp
  linux_x11_clipboard.cpp
  linux_audio.cpp
  linux_gamepad.cpp
  linux_uinput_input.cpp
  linux_worker_main.cpp
)

add_executable(open-remote-linux-worker ${WORKER_SOURCES})
target_include_directories(open-remote-linux-worker PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}
  ${X11_INCLUDE_DIRS}
)
target_link_libraries(open-remote-linux-worker PRIVATE
  ${X11_LIBRARIES}
  ZLIB::ZLIB
  Threads::Threads
  ${CMAKE_DL_LIBS}
)
target_compile_options(open-remote-linux-worker PRIVATE
  -Wall -Wextra -Wno-unused-parameter
  ${X11_CFLAGS_OTHER}
)

if(OPENREMOTE_FFMPEG_SDK AND EXISTS "${OPENREMOTE_FFMPEG_SDK}/include/libavcodec/avcodec.h")
  message(STATUS "Using OpenRemote LGPL FFmpeg SDK: ${OPENREMOTE_FFMPEG_SDK}")
  target_compile_definitions(open-remote-linux-worker PRIVATE OPENREMOTE_FFMPEG_SDK=1)
  target_include_directories(open-remote-linux-worker PRIVATE "${OPENREMOTE_FFMPEG_SDK}/include")
else()
  message(WARNING "OPENREMOTE_FFMPEG_SDK not set or missing headers; FFmpeg video encoding disabled at build time")
endif()

enable_testing()
add_executable(linux_worker_test
  linux_worker_test.cpp
  linux_x11_capture.cpp
  linux_x11_cursor.cpp
  linux_x11_input.cpp
  linux_ffmpeg.cpp
  linux_gamepad.cpp
  linux_uinput_input.cpp
)
target_include_directories(linux_worker_test PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}
  ${X11_INCLUDE_DIRS}
)
target_link_libraries(linux_worker_test PRIVATE
  ${X11_LIBRARIES}
  ZLIB::ZLIB
  Threads::Threads
  ${CMAKE_DL_LIBS}
)
target_compile_options(linux_worker_test PRIVATE
  -Wall -Wextra -Wno-unused-parameter
  ${X11_CFLAGS_OTHER}
)
if(OPENREMOTE_FFMPEG_SDK AND EXISTS "${OPENREMOTE_FFMPEG_SDK}/include/libavcodec/avcodec.h")
  target_compile_definitions(linux_worker_test PRIVATE OPENREMOTE_FFMPEG_SDK=1)
  target_include_directories(linux_worker_test PRIVATE "${OPENREMOTE_FFMPEG_SDK}/include")
endif()
add_test(NAME linux_worker_test COMMAND linux_worker_test)

add_library(linux_desktop STATIC linux_desktop.cpp)
target_compile_options(linux_desktop PRIVATE -Wall -Wextra)
option(OPENREMOTE_PORTAL "Enable xdg-desktop-portal RemoteDesktop capture/input (KDE Plasma Wayland)" ON)
if(OPENREMOTE_PORTAL)
  pkg_check_modules(PORTAL IMPORTED_TARGET libportal)
  pkg_check_modules(PIPEWIRE IMPORTED_TARGET libpipewire-0.3)
  pkg_check_modules(GTK3 IMPORTED_TARGET gtk+-3.0)
  if(PORTAL_FOUND AND PIPEWIRE_FOUND AND GTK3_FOUND)
    target_sources(linux_desktop PRIVATE linux_portal.cpp)
    target_compile_definitions(linux_desktop PRIVATE OPENREMOTE_PORTAL=1)
    target_link_libraries(linux_desktop PRIVATE PkgConfig::PORTAL PkgConfig::PIPEWIRE PkgConfig::GTK3)
    message(STATUS "xdg-desktop-portal RemoteDesktop backend enabled (KDE Plasma Wayland)")
  else()
    message(WARNING "Portal backend disabled: install libportal, libpipewire-0.3 and gtk3")
  endif()
endif()
target_link_libraries(open-remote-linux-worker PRIVATE linux_desktop)
target_link_libraries(linux_worker_test PRIVATE linux_desktop)
