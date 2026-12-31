# Usage:
# cmake /path/to/src/folder -DCCTOOLS_PREFIX=/path/to/cctools -DCCTOOLS_ARCH=arch -DCCTOOLS_PLATFORM=platform -DCMAKE_TOOLCHAIN_FILE=/path/to/Toolchain-cctools-apple.cmake
#
# Same as Toolchain-cctools.cmake, but sets the real Apple platform name of
# CMAKE_SYSTEM_NAME (iOS or tvOS) instead of Darwin. CMake's iOS/tvOS platform
# modules, SDL2 and MoltenVK look at IOS, TVOS and CMAKE_SYSTEM_NAME to choose
# their UIKit or AppKit code. Libraries that only test Darwin keep using
# Toolchain-cctools.cmake.

# Forward the variables below to the try_compile() projects of the compiler
# checks; without this the iOS platform module sees an empty CMAKE_OSX_SYSROOT.
list(APPEND CMAKE_TRY_COMPILE_PLATFORM_VARIABLES CCTOOLS_PREFIX CCTOOLS_ARCH CCTOOLS_PLATFORM)

include(${CMAKE_CURRENT_LIST_DIR}/Toolchain-cctools.cmake)

set(CMAKE_OSX_SYSROOT ${CCTOOLS_PREFIX}/sdk/${CCTOOLS_PLATFORM}.sdk)
if(CCTOOLS_PLATFORM MATCHES "^iPhone")
  set(CMAKE_SYSTEM_NAME iOS)
elseif(CCTOOLS_PLATFORM MATCHES "^AppleTV")
  set(CMAKE_SYSTEM_NAME tvOS)
  # CMake does not define TVOS itself (it only defines IOS in
  # iOS-Initialize.cmake), SDL2 and MoltenVK test TVOS too.
  set(TVOS TRUE)
elseif(CCTOOLS_PLATFORM MATCHES "^MacOSX")
  set(CMAKE_SYSTEM_NAME Darwin)
endif()
