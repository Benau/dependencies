#!/bin/sh
# Cross toolchain for Apple platforms, running on x86_64 Linux.
#
# This directory contains: Apple's SDKs (taken from Xcode), the host Swift
# toolchain, the cctools (ld64 etc.) built by tpoechtrager's cctools-port,
# and the glibc they were built against. Nothing has to be unpacked; the
# first run only writes the path of the bundled ld.so into the executables.
#
# Targets: arm64-iphoneos, arm64-iphonesimulator, x86_64-iphonesimulator,
#          arm64-appletvos, arm64-appletvsimulator, x86_64-appletvsimulator,
#          arm64-macosx, x86_64-macosx
#
# Usage (the first form also works through a symlink named like the command,
# which is what bin/ in the cctools tar holds):
#   cctools.sh <target>-clang [flags]     C/C++ compiler
#   cctools.sh <target>-clang++ [flags]
#   cctools.sh <target>-swiftc [flags]    Swift compiler
#   cctools.sh <target>-swift [flags]
#   cctools.sh clang|clang++|swiftc|swift <target> [flags]
#   cctools.sh <tool> [args]              cctools tool (ld, ...)
#   cctools.sh tool <tool> [args]
#   cctools.sh links <dir>                make <dir> a prefix
#   cctools.sh targets | extract | env | help
#
# Environment:
#   CCTOOLS_CACHE  only needed if this directory is read-only: a writable
#                  directory to copy the toolchain to on the first run.  It
#                  has to stay the same between runs.
#
# The SDKs, the Swift standard library and the darwin runtime libraries are
# in sdk/, swift/ and darwin/ next to this file, which is where the CMake
# toolchain files and other build systems look for CCTOOLS_PREFIX/sdk/<Name>.sdk
# and CCTOOLS_PREFIX/darwin.
set -e

CCTOOLS_IMAGE_VERSION=@VERSION@
IOS_MIN=@IOS_MIN@
TVOS_MIN=@TVOS_MIN@
MACOS_MIN=@MACOS_MIN@
LINKER_VERSION=@LINKER_VERSION@
targets='arm64-iphoneos arm64-iphonesimulator x86_64-iphonesimulator
         arm64-appletvos arm64-appletvsimulator x86_64-appletvsimulator
         arm64-macosx x86_64-macosx'

die() {
    echo "cctools: $*" >&2
    exit 1
}

usage() {
    sed -n 's/^# \{0,1\}//p' "$0" | sed -n '/^Cross toolchain/,/^# Environment/p' | grep -v '^$'
    exit 2
}

[ "$(uname -m)" = "x86_64" ] || die "this toolchain only runs on x86_64 Linux"

# ---------------------------------------------------------------- locations
# $0 is the path this was called with (a symlink name is kept), self is the
# real script.  The toolchain runs where it was unpacked, unless
# CCTOOLS_CACHE asks for a copy somewhere else.
self=$(readlink -f "$0") || die "cannot resolve my own path"
dir=$(dirname "$self")
name=${0##*/}
cache=${CCTOOLS_CACHE:-$dir}
case $cache in
    /*) ;;
    *) cache=$PWD/$cache;;
esac
cache=${cache%/}
ldso=$cache/glibc/ld-linux-x86-64.so.2

# ---------------------------------------------------------------- relocation
# The kernel only accepts an absolute path as ELF interpreter, so it cannot
# be fixed at build time (the rpaths are relative to $ORIGIN and are).
# pack.sh reserved INTERP_SIZE bytes for it in every executable and recorded
# where they are in interp.list, so writing the path there is all there is
# to do.  Without it the binaries would need the host's glibc at /lib64 (so
# they would not run on musl systems), and running them through the loader
# as a wrapper is no option because compilers re-execute themselves through
# /proc/self/exe (which would then point at ld.so instead of the compiler).
#
# The stamp changes when the directory is moved or another build is unpacked
# over it, and then the path is written again.
INTERP_SIZE=@INTERP_SIZE@
stamp=$(stat -c '%s:%Y' "$dir/interp.list" 2>/dev/null) ||
    die "$dir/interp.list is missing"
stamp=$stamp:$CCTOOLS_IMAGE_VERSION:$cache

ready() {
    [ -f "$cache/.stamp" ] && [ "$(cat "$cache/.stamp")" = "$stamp" ]
}

# $1 = directory holding the files, which will be used from $cache
relocate() {
    [ "$(printf %s "$ldso" | wc -c)" -lt "$INTERP_SIZE" ] ||
        die "path too long: $ldso"
    while read -r offset file; do
        { printf %s "$ldso"; head -c "$INTERP_SIZE" /dev/zero; } |
            head -c "$INTERP_SIZE" |
            dd of="$1/$file" bs="$INTERP_SIZE" seek="$offset" \
               oflag=seek_bytes iflag=fullblock conv=notrunc 2>/dev/null ||
            die "cannot write $1/$file (read-only? set CCTOOLS_CACHE)"
    done < "$dir/interp.list"
}

setup() {
    if [ "$cache" = "$dir" ]; then
        rm -f "$cache/.stamp"
        relocate "$dir"
    else
        echo "cctools: copying to $cache (only the first time)" >&2
        new=$cache.new.$$
        rm -rf "$new"
        cp -a "$dir" "$new" && chmod -R u+w "$new" || { rm -rf "$new"; die "cannot copy to $cache"; }
        relocate "$new"
        rm -rf "$cache"
        mv "$new" "$cache"
    fi
    printf '%s\n' "$stamp" > "$cache/.stamp"
}

# ------------------------------------------------------------ prefix layout
# "links": make another directory usable as CCTOOLS_PREFIX.
make_prefix() {
    p=$1
    mkdir -p "$p/bin"
    for t in $targets; do
        for c in clang clang++ swiftc swift; do
            [ -e "$p/bin/$t-$c" ] || ln -s "$self" "$p/bin/$t-$c" 2>/dev/null || true
        done
    done
    for l in sdk darwin; do
        [ "$p/$l" -ef "$cache/$l" ] && continue
        if [ -L "$p/$l" ] || [ ! -e "$p/$l" ]; then
            rm -f "$p/$l"
            ln -s "$cache/$l" "$p/$l"
        fi
    done
}

if ! ready; then
    mkdir -p "${cache%/*}" 2>/dev/null || true
    [ -w "${cache%/*}" ] || [ -w "$cache" ] ||
        die "$cache is not writable, set CCTOOLS_CACHE"
    lock=$cache.lock
    [ -w "${cache%/*}" ] || lock=$cache/.lock
    n=0
    while ! mkdir "$lock" 2>/dev/null; do
        n=$((n+1))
        [ $n -gt 600 ] && die "timeout waiting for $lock (remove it if stale)"
        sleep 1
    done
    trap 'rmdir "$lock" 2>/dev/null' EXIT
    trap 'exit 1' INT TERM HUP
    if ! ready; then
        setup
    fi
    rmdir "$lock" 2>/dev/null || true
    trap - EXIT INT TERM HUP
fi
[ -x "$ldso" ] || die "the toolchain in $cache is incomplete"

# ------------------------------------------------------------- dispatch
run_clang() {
    t=$1 bin=$2
    shift 2
    case $t in
        arm64-iphoneos)
            arch=arm64 triple=arm-apple-darwin11 sdk=iPhoneOS min=-miphoneos-version-min=$IOS_MIN;;
        arm64-iphonesimulator)
            arch=arm64 triple=arm-apple-darwin11 sdk=iPhoneSimulator min=-miphonesimulator-version-min=$IOS_MIN;;
        x86_64-iphonesimulator)
            arch=x86_64 triple=x86_64-apple-darwin11 sdk=iPhoneSimulator min=-miphonesimulator-version-min=$IOS_MIN;;
        arm64-appletvos)
            arch=arm64 triple=arm-apple-darwin11 sdk=AppleTVOS min=-mtvos-version-min=$TVOS_MIN;;
        arm64-appletvsimulator)
            arch=arm64 triple=arm-apple-darwin11 sdk=AppleTVSimulator min=-mtvos-simulator-version-min=$TVOS_MIN;;
        x86_64-appletvsimulator)
            arch=x86_64 triple=x86_64-apple-darwin11 sdk=AppleTVSimulator min=-mtvos-simulator-version-min=$TVOS_MIN;;
        arm64-macosx)
            arch=arm64 triple=arm-apple-darwin11 sdk=MacOSX min=-mmacosx-version-min=$MACOS_MIN;;
        x86_64-macosx)
            arch=x86_64 triple=x86_64-apple-darwin11 sdk=MacOSX min=-mmacosx-version-min=$MACOS_MIN;;
        *) die "unknown target $t (try: $(echo $targets))";;
    esac
    # clang 21 normalises the target triple and then looks for a linker named
    # after it, which does not match <arch>-apple-darwin11-ld; through
    # COMPILER_PATH it finds the plain ld symlink in the cctools bin.
    COMPILER_PATH=$cache/cctools/bin
    export COMPILER_PATH
    # The versioned SDK directory (Xxx27.3.sdk), not the unversioned symlink:
    # without -mlinker-version the driver does not pass a SDK version, and
    # ld64 then infers it from the last number in the -syslibroot path, which
    # would pick up a number of the cache path instead (and refuse to link).
    sdk=$(readlink -f "$cache/sdk/$sdk.sdk")
    # ld64 auto-links the Swift libraries from the Swift object files in a C++
    # link (a static Swift library built with swiftc -emit-library -static), so
    # the link needs the search paths swiftc would pass: the .tbd stubs of the
    # SDK (libswiftCore, libswiftFoundation, ...) and the Swift standard
    # library of the platform in this image, which holds the static
    # compatibility libraries (libswiftCompatibility56.a, ...).  Both exist in
    # every cctools image (the SDKs and the Swift stdlib are packed into it).
    case $sdk in
        *MacOSX*)           swift_plat=macosx;;
        *iPhoneOS*)         swift_plat=iphoneos;;
        *iPhoneSimulator*)  swift_plat=iphonesimulator;;
        *AppleTVOS*)        swift_plat=appletvos;;
        *AppleTVSimulator*) swift_plat=appletvsimulator;;
    esac
    exec "$cache/swift/usr/bin/$bin" -target "$triple" \
         -isysroot "$sdk" -arch "$arch" "$min" \
         -L"$sdk/usr/lib/swift" -L"$cache/swift/usr/lib/swift/$swift_plat" \
         -mlinker-version=$LINKER_VERSION \
         -Wno-unused-command-line-argument "$@"
}

run_swift() {
    t=$1 bin=$2
    shift 2
    case $t in
        arm64-iphoneos)             target=arm64-apple-ios$IOS_MIN            sdk=iPhoneOS;;
        arm64-iphonesimulator)      target=arm64-apple-ios$IOS_MIN-simulator sdk=iPhoneSimulator;;
        x86_64-iphonesimulator)     target=x86_64-apple-ios$IOS_MIN-simulator sdk=iPhoneSimulator;;
        arm64-appletvos)            target=arm64-apple-tvos$TVOS_MIN           sdk=AppleTVOS;;
        arm64-appletvsimulator)     target=arm64-apple-tvos$TVOS_MIN-simulator sdk=AppleTVSimulator;;
        x86_64-appletvsimulator)    target=x86_64-apple-tvos$TVOS_MIN-simulator sdk=AppleTVSimulator;;
        arm64-macosx)               target=arm64-apple-macosx$MACOS_MIN        sdk=MacOSX;;
        x86_64-macosx)              target=x86_64-apple-macosx$MACOS_MIN       sdk=MacOSX;;
        *) die "unknown target $t (try: $(echo $targets))";;
    esac
    COMPILER_PATH=$cache/cctools/bin
    export COMPILER_PATH
    # The versioned SDK directory (Xxx27.3.sdk), not the unversioned symlink:
    # swift-driver links through clang without -mlinker-version, so clang does
    # not pass a SDK version and ld64 takes it from the last number in the
    # -syslibroot path; in the cache path that can be a number that is not a
    # version and then ld64 refuses to link.
    sdk=$(readlink -f "$cache/sdk/$sdk.sdk")
    exec "$cache/swift/usr/bin/$bin" -target "$target" \
         -sdk "$sdk" -resource-dir "$cache/swift/usr/lib/swift" "$@"
}

run_target() {
    t=$1 bin=$2
    shift 2
    case $bin in
        swift|swiftc) run_swift "$t" "$bin" "$@";;
        *) run_clang "$t" "$bin" "$@";;
    esac
}

# Invoked through a symlink (bin/<target>-clang in an extracted cctools tar,
# or a name we made with "links"): the link name says what to run.
case $name in
    *-clang)   run_clang "${name%-clang}" clang "$@";;
    *-clang++) run_clang "${name%-clang++}" clang++ "$@";;
    *-swiftc)  run_swift "${name%-swiftc}" swiftc "$@";;
    *-swift)   run_swift "${name%-swift}" swift "$@";;
    *-apple-darwin11-*) exec "$cache/cctools/bin/$name" "$@";;
    ld|libtool) exec "$cache/cctools/bin/$name" "$@";;
esac

# Called as cctools.sh itself: the first argument selects what to do.
[ $# -gt 0 ] || usage
cmd=$1
shift
case $cmd in
    clang|clang++|swift|swiftc)
        [ $# -ge 1 ] || usage
        t=$1
        shift
        run_target "$t" "$cmd" "$@";;
    tool|ld|libtool)
        [ $# -ge 1 ] || usage
        case $cmd in
            ld|libtool) t=$cmd;;
            *) t=$1; shift;;
        esac
        exec "$cache/cctools/bin/$t" "$@";;
    targets)
        echo $targets;;
    extract)
        echo "$cache";;
    env)
        echo "CCTOOLS_CACHE=$cache"
        echo "CCTOOLS_CACHE_LD=$ldso"
        echo "CCTOOLS_SDK=$cache/sdk"
        echo "CCTOOLS_DARWIN=$cache/darwin";;
    links)
        [ $# -ge 1 ] || usage
        mkdir -p "$1/bin"
        make_prefix "$1"
        echo "$1";;
    -h|--help|help)
        usage;;
    *-apple-darwin11-*)
        exec "$cache/cctools/bin/$cmd" "$@";;
    *)
        die "unknown command $cmd (see --help)";;
esac
