#!/bin/bash
# Assembles the tar that is published, from
#   ./cctools/sdk         the SDKs from Xcode (versioned directories plus the
#   ./cctools/swift       unversioned symlinks), the Swift stdlib of each
#   ./cctools/darwin      platform and the clang darwin runtime libraries
#   $PREFIX               the compiled cctools (default: $HOME/toolchain)
#   $SWIFT                the Swift toolchain (default: $HOME/swift)
#
# Output: dist/cctools-$VERSION.tar.xz, which unpacks to a cctools/ directory
# with the toolchain, the compiler/tool symlinks that build systems expect
# in CCTOOLS_PREFIX (bin/<target>-clang, bin/<arch>-apple-darwin11-ld, ...)
# as well as sdk/ and darwin/.  It carries the Swift toolchain, the SDKs, the
# cctools and the glibc they were built against, and runs on any x86_64
# Linux; see cctools.sh.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
prefix=${PREFIX:-$HOME/toolchain}
swift=${SWIFT:-$HOME/swift}
version=${VERSION:-27.3}
ios_min=${IOS_MIN:-15.0}
tvos_min=${TVOS_MIN:-15.0}
macos_min=${MACOS_MIN:-11.0}
linker_version=${LINKER_VERSION:-957.1}
work=${WORK:-$PWD/build}
out=${OUT:-$PWD/dist}
interp_size=1024
targets='arm64-iphoneos arm64-iphonesimulator x86_64-iphonesimulator
         arm64-appletvos arm64-appletvsimulator x86_64-appletvsimulator
         arm64-macosx x86_64-macosx'

for f in "$PWD/cctools/sdk" "$PWD/cctools/swift" "$PWD/cctools/darwin" \
         "$prefix/bin/ld" "$prefix/bin/x86_64-apple-darwin11-lipo" \
         "$swift/usr/bin/swiftc"; do
    [ -e "$f" ] || { echo "pack.sh: missing $f" >&2; exit 1; }
done

# ------------------------------------------------------------- the directory
payload=$work/dist/cctools
rm -rf "$work/dist"
mkdir -p "$payload/swift/usr/bin" "$payload/swift/usr/lib/swift" \
         "$payload/swift/usr/lib/clang" "$payload/cctools" \
         "$payload/glibc" "$payload/bin"

# The compiler binaries: the drivers, the frontends and the versioned clang
# the clang symlink points at; then the names everything is called by.
for f in "$swift"/usr/bin/clang-[0-9]*; do
    [ -e "$f" ] || continue
    cp -a "$f" "$payload/swift/usr/bin/"
done
for f in swift-driver swift-frontend swift-plugin-server \
         swift-demangle swift-help plutil; do
    [ -e "$swift/usr/bin/$f" ] || continue
    cp -a "$swift/usr/bin/$f" "$payload/swift/usr/bin/"
done
for f in clang clang++ clang-cpp clang-cache swift swiftc \
         swift-autolink-extract swift-cache-tool swift-api-digester \
         swift-symbolgraph-extract swift-synthesize-interface \
         swift-legacy-driver swiftc-legacy-driver; do
    [ -e "$swift/usr/bin/$f" ] || continue
    cp -a "$swift/usr/bin/$f" "$payload/swift/usr/bin/"
done
# swift-driver links static libraries (-emit-library -static) with the
# Apple libtool from the cctools, not with the host's GNU libtool; it looks
# for it in its own bin directory first, then in PATH.
ln -s ../../../cctools/bin/libtool "$payload/swift/usr/bin/libtool"

# The Swift standard library for Linux (what the compilers run on), the host
# libraries (macros, compiler plugins) and clang's resource directory, which
# holds the headers and the builtins.
cp -a "$swift/usr/lib/swift/linux" "$swift/usr/lib/swift/host" \
      "$payload/swift/usr/lib/swift/"
if [ -e "$swift/usr/lib/swift/clang" ]; then
    cp -a "$swift/usr/lib/swift/clang" "$payload/swift/usr/lib/swift/"
fi
for d in "$swift"/usr/lib/clang/*; do
    cp -a "$d" "$payload/swift/usr/lib/clang/"
done

# The SDKs, the per-platform Swift stdlib from Xcode, and the darwin clang
# runtime libraries (libclang_rt.*.a), which the xcode toolchain links in.
cp -a "$PWD/cctools/sdk" "$payload/"
for p in appletvos appletvsimulator iphoneos iphonesimulator macosx; do
    cp -a "$PWD/cctools/swift/$p" "$payload/swift/usr/lib/swift/"
done
clang_dir=$(echo "$payload"/swift/usr/lib/clang/*)
mkdir -p "$clang_dir/lib/darwin"
cp -a "$PWD/cctools/darwin/." "$clang_dir/lib/darwin/"
ln -s "swift/usr/lib/clang/${clang_dir##*/}/lib/darwin" "$payload/darwin"

# cctools itself (bin/, lib/, include/); bin/ld is the symlink build.sh made.
cp -a "$prefix/bin" "$prefix/lib" "$prefix/include" "$payload/cctools/"

# --------------------------------------------------------------------- glibc
ldso=/lib64/ld-linux-x86-64.so.2
[ -e "$ldso" ] || ldso=/lib/ld-linux-x86-64.so.2
cp -L "$ldso" "$payload/glibc/"
# glibc itself and the C++ runtime, as ld64 (a C++ program) uses them
ldd "$prefix/bin/ld" | grep -o '/[^ ]*' | while read -r lib; do
    case ${lib##*/} in
        libc.so.*|libm.so.*|libstdc++.so.*|libgcc_s.so.*)
            cp -L "$lib" "$payload/glibc/";;
    esac
done
[ -e "$payload/glibc/libc.so.6" ] || { echo "pack.sh: no libc" >&2; exit 1; }
# Everything else the payload links against (transitively; ldd of a library
# lists its own libraries too) goes into cctools/lib and not into glibc/,
# because the patching below leaves the loader and glibc's own libraries alone:
# a library next to them would keep the rpath of the build host, and then it
# can only find its own libraries in the host's /lib, which musl systems do
# not have (libtapi needs libtinfo, libz and libzstd that way).
find "$payload" -type f | while read -r f; do
    [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] || continue
    ldd "$f" 2>/dev/null | grep -o '/[^ ]*' | while read -r lib; do
        case $lib in "$payload"/*) continue;; esac
        if [ -e "$payload/glibc/${lib##*/}" ] ||
           [ -e "$payload/cctools/lib/${lib##*/}" ]; then
            continue
        fi
        cp -L "$lib" "$payload/cctools/lib/"
    done
done

# ------------------------------------------------------------------ patching
# Rpaths relative to $ORIGIN work wherever the tar is unpacked.  The
# interpreter has to be absolute, so reserve room for it and record where it
# is; cctools.sh writes the real path there.
# $ORIGIN is the directory of the path a library was loaded by, which for one
# behind a symlink (host/lib_InternalSwiftScan.so) is not where the file is.
links=$(find "$payload/swift" "$payload/cctools" -type l -name '*.so*')
find "$payload/swift" "$payload/cctools" -type f \
     \( -perm -u+x -o -name '*.so*' \) | while read -r f; do
    [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] || continue
    origins=
    for l in $links; do
        if [ "$l" -ef "$f" ] && [ "${l%/*}" != "${f%/*}" ]; then
            origins="$origins ${l%/*}"
        fi
    done
    rpath=
    # symlink directories first: that is how the driver loads them
    for o in $origins "${f%/*}"; do
        for d in glibc swift/usr/lib/swift/linux swift/usr/lib/swift/host \
                 swift/usr/lib/swift/host/compiler cctools/lib; do
            rel=$(realpath -m --relative-to="$o" "$payload/$d")
            rpath=$rpath${rpath:+:}\$ORIGIN/$rel
        done
    done
    if patchelf --print-interpreter "$f" >/dev/null 2>&1; then
        placeholder=/$(head -c $((interp_size - 2)) /dev/zero | tr '\0' x)
        patchelf --set-rpath "$rpath" "$f"
        patchelf --set-interpreter "$placeholder" "$f"
    else
        case ${f##*/} in
            *.so|*.so.*) patchelf --set-rpath "$rpath" "$f";;
        esac
    fi
done
# offsets are read once every file has its final layout
find "$payload/swift" "$payload/cctools" -type f -perm -u+x | sort |
while read -r f; do
    [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] || continue
    set -- $(readelf -lW "$f" 2>/dev/null | awk '$1 == "INTERP" {print $2, $5}')
    [ $# -eq 2 ] || continue
    [ $(($2)) -eq $interp_size ] ||
        { echo "pack.sh: unexpected interpreter size in $f" >&2; exit 1; }
    echo "$(($1)) ${f#"$payload"/}"
done > "$payload/interp.list"
[ -s "$payload/interp.list" ] || { echo "pack.sh: no executables" >&2; exit 1; }

cp "$here/cctools.sh" "$payload/"
sed -i -e "s/@VERSION@/$version/" -e "s/@IOS_MIN@/$ios_min/" \
       -e "s/@TVOS_MIN@/$tvos_min/" -e "s/@MACOS_MIN@/$macos_min/" \
       -e "s/@LINKER_VERSION@/$linker_version/" \
       -e "s/@INTERP_SIZE@/$interp_size/" "$payload/cctools.sh"
chmod 755 "$payload/cctools.sh"

# --------------------------------------------------------------- the tar
( cd "$payload/bin"
  for t in $targets; do
      for c in clang clang++ swiftc swift; do
          ln -s ../cctools.sh "$t-$c"
      done
  done
  for f in "$prefix"/bin/*-apple-darwin11-*; do
      ln -s ../cctools.sh "${f##*/}"
  done
  ln -s ../cctools.sh ld
  ln -s ../cctools.sh libtool )
mkdir -p "$out"
rm -f "$out/cctools-$version.tar.xz"
tar -C "$work/dist" -I 'xz -T0' -cf "$out/cctools-$version.tar.xz" cctools

ls -l "$out/cctools-$version.tar.xz"
