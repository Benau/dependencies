#!/bin/bash
# Builds the parts of the cctools toolchain that need compiling: apple-libdispatch,
# apple-libtapi and cctools-port (ld64 and the other cctools) for the x86_64
# and the arm target.  Everything is installed into PREFIX (default
# $HOME/toolchain).
#
# Needs an x86_64 Linux with git, make, cmake, ninja, curl, patchelf, clang,
# llvm-dev (ld64 links LTO through libLTO when llvm-config is found) and the
# usual zlib/openssl headers.  4 cores and 20 GB of disk are enough.
set -eu

prefix=${PREFIX:-$HOME/toolchain}
work=${WORK:-$PWD/build}
jobs=${JOBS:-$(nproc)}
llvm_config=$(command -v llvm-config-22 || command -v llvm-config-21 ||
              command -v llvm-config-20 || command -v llvm-config || echo no)
echo "build.sh: prefix $prefix, work $work, -j$jobs, llvm-config $llvm_config"

mkdir -p "$work"
cd "$work"

# apple-libdispatch: libdispatch.so and libBlocksRuntime.so, which ld64's
# atom handling and the runtime part of cctools-port link against.
if [ ! -f "$prefix/lib/libdispatch.so" ]; then
    [ -d apple-libdispatch ] ||
        git clone --depth 1 https://github.com/tpoechtrager/apple-libdispatch
    # the project also builds some files as C++, and its warning flags are
    # clang's, so both compilers have to be clang
    cc=$(command -v clang-22 || command -v clang || echo cc)
    cxx=$(command -v clang++-22 || command -v clang++ || echo "$cc")
    cmake -S apple-libdispatch -B libdispatch -G Ninja \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" \
        -DENABLE_SWIFT=OFF -DBUILD_TESTING=OFF \
        -DCMAKE_C_COMPILER="$cc" -DCMAKE_CXX_COMPILER="$cxx"
    ninja -C libdispatch install
fi

# apple-libtapi: libtapi, which ld64 uses to link against the .tbd stubs the
# SDK ships instead of the real libraries.
if [ ! -f "$prefix/lib/libtapi.so" ]; then
    [ -d apple-libtapi ] ||
        git clone --depth 1 https://github.com/tpoechtrager/apple-libtapi
    (
        cd apple-libtapi
        INSTALLPREFIX="$prefix" ./build.sh
        INSTALLPREFIX="$prefix" ./install.sh
    )
fi

# cctools-port: ld64 (the linker clang and swiftc call), lipo, ar, ranlib,
# install_name_tool, nm, otool, strip, ... for both target architectures.
# The source tree is shared, the two configurations get their own build
# directory.
if [ ! -x "$prefix/bin/x86_64-apple-darwin11-ld" ] ||
   [ ! -x "$prefix/bin/arm-apple-darwin11-ld" ]; then
    [ -d cctools-port ] ||
        git clone --depth 1 https://github.com/tpoechtrager/cctools-port
    for t in x86_64 arm; do
        mkdir -p "cctools-$t"
        cd "cctools-$t"
        ../cctools-port/cctools/configure --prefix="$prefix" \
            --with-libtapi="$prefix" --with-libdispatch="$prefix" \
            --with-libblocksruntime="$prefix" \
            --with-llvm-config="$llvm_config" --target=$t-apple-darwin11
        make -j"$jobs"
        make install
        cd ..
    done
fi

# clang 21 normalises the target triple (including the simulator version) and
# then asks the driver for a linker named after it, which never matches
# <arch>-apple-darwin11-ld, so without a plain "ld" it falls back to the
# host's /usr/bin/ld (GNU ld, which cannot write Mach-O).  clang and swiftc
# look through COMPILER_PATH, which cctools.sh points at this bin directory.
ln -sf x86_64-apple-darwin11-ld "$prefix/bin/ld"
# swiftc builds static libraries with Apple's libtool (-emit-library -static,
# which CMake uses for Swift libraries).  On Linux the driver looks for a
# plain "libtool" next to swift-frontend and then in PATH, where it finds the
# host's GNU libtool, which does not understand -static; cctools.sh and pack.sh rely on a
# symlink to this one next to the Swift tools.
ln -sf x86_64-apple-darwin11-libtool "$prefix/bin/libtool"

echo "build.sh: cctools installed in $prefix"
"$prefix/bin/ld" -v 2>&1 | head -2 || true
