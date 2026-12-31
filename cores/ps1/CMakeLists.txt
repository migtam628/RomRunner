# RomRunner PS1 core: CMake build for platforms where the Makefile doesn't
# fit (Windows/MSVC, Android NDK, iOS, universal macOS).
#
#   cmake -S cores/ps1 -B build-ps1 -DCMAKE_BUILD_TYPE=Release
#   cmake --build build-ps1 --config Release
#
# Output: romrunner_ps1_libretro.{dll,dylib,so}; set RRPS1_OUTPUT_NAME to
# rename (Android wants libromrunner_ps1_libretro_android.so, iOS
# romrunner_ps1_libretro_ios.dylib).
cmake_minimum_required(VERSION 3.16)
project(romrunner_ps1 C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE Release)
endif()

add_library(romrunner_ps1 SHARED
  src/cpu.c src/bus.c src/dma.c src/timers.c src/gpu.c src/raster.c src/gte.c src/sio.c src/disc.c src/cdrom.c
  src/spu.c src/mdec.c src/hle.c src/ps1.c src/libretro.c)
target_include_directories(romrunner_ps1 PRIVATE src ${CMAKE_CURRENT_SOURCE_DIR}/../../packages/romrunner_core/src/third_party)

set(RRPS1_OUTPUT_NAME "romrunner_ps1_libretro" CACHE STRING "Library file name without prefix/suffix")
set_target_properties(romrunner_ps1 PROPERTIES PREFIX "" OUTPUT_NAME "${RRPS1_OUTPUT_NAME}")

if(MSVC)
  target_compile_options(romrunner_ps1 PRIVATE /O2 /W3 /wd4244 /wd4267 /wd4146)
  target_compile_definitions(romrunner_ps1 PRIVATE _CRT_SECURE_NO_WARNINGS)
else()
  target_compile_options(romrunner_ps1 PRIVATE -O3 -Wall -Wextra -Wno-unused-parameter)
  if(NOT APPLE)
    target_link_libraries(romrunner_ps1 PRIVATE m)
  endif()
endif()
