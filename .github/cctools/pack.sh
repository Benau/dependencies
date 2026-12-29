#!/bin/bash
# Assembles the cctools AppImage and the tar that is published, from
#   ./cctools/sdk         the SDKs from Xcode (versioned directories plus the
#   ./cctools/swift       unversioned symlinks), the Swift stdlib of each
#   ./cctools/darwin      platform and the clang darwin runtime libraries
#   $PREFIX               the compiled cctools (default: $HOME/toolchain)
#   $SWIFT                the Swift toolchain (default: $HOME/swift)
#   $APPIMAGETOOL         appimagetool (default: downloaded)
#
# Output: dist/cctools-$VERSION.tar.xz, which unpacks to a cctools/ directory
# with the AppImage and the compiler/tool symlinks that build systems expect
# in CCTOOLS_PREFIX (bin/<target>-clang, bin/<arch>-apple-darwin11-ld, ...)
# as well as sdk/ and darwin/.  The image carries the Swift toolchain, the
# SDKs, the cctools and the glibc they were built against, and runs on any
# x86_64 Linux; see AppRun.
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
image=cctools-$version-x86_64.AppImage
targets='arm64-iphoneos arm64-iphonesimulator x86_64-iphonesimulator
         arm64-appletvos arm64-appletvsimulator x86_64-appletvsimulator
         arm64-macosx x86_64-macosx'

for f in "$PWD/cctools/sdk" "$PWD/cctools/swift" "$PWD/cctools/darwin" \
         "$prefix/bin/ld" "$prefix/bin/x86_64-apple-darwin11-lipo" \
         "$swift/usr/bin/swiftc"; do
    [ -e "$f" ] || { echo "pack.sh: missing $f" >&2; exit 1; }
done

# ------------------------------------------------------------- the AppDir
app=$work/AppDir
payload=$app/payload
rm -rf "$app"
mkdir -p "$payload/swift/usr/bin" "$payload/swift/usr/lib/swift" \
         "$payload/swift/usr/lib/clang" "$payload/cctools" \
         "$payload/glibc" "$payload/tools"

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

# --------------------------------------------------------- glibc, patchelf
ldso=/lib64/ld-linux-x86-64.so.2
[ -e "$ldso" ] || ldso=/lib/ld-linux-x86-64.so.2
cp -L "$ldso" "$payload/glibc/"
# patchelf, with its libraries already in glibc/, rewrites the interpreter
# and rpath of the payload when the image is extracted for the first time.
cp "$(command -v patchelf)" "$payload/tools/patchelf"
ldd "$payload/tools/patchelf" 2>/dev/null | grep -o '/[^ ]*' | while read -r lib; do
    case $lib in "$payload"/*) continue;; esac
    [ -e "$payload/glibc/${lib##*/}" ] || cp -L "$lib" "$payload/glibc/"
done
# Everything else the payload links against (transitively; ldd of a library
# lists its own libraries too) goes into cctools/lib and not into glibc/,
# because the extraction leaves the loader and glibc's own libraries alone:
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

cp "$here/AppRun" "$app/AppRun"
sed -i -e "s/@VERSION@/$version/" -e "s/@IOS_MIN@/$ios_min/" \
       -e "s/@TVOS_MIN@/$tvos_min/" -e "s/@MACOS_MIN@/$macos_min/" \
       -e "s/@LINKER_VERSION@/$linker_version/" "$app/AppRun"
chmod 755 "$app/AppRun"
cp "$here/cctools.desktop" "$here/cctools.png" "$app/"
ln -s cctools.png "$app/.DirIcon"

# ------------------------------------------------------------- the AppImage
mkdir -p "$work"
tool=${APPIMAGETOOL:-$work/appimagetool}
if [ ! -x "$tool" ]; then
    curl -fL --retry 5 -o "$tool" \
        https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage
    chmod 755 "$tool"
fi
rm -rf "$work/appimagetool.d"
mkdir -p "$work/appimagetool.d"
( cd "$work/appimagetool.d" && "$tool" --appimage-extract >/dev/null )
# zstd, because the payload is mostly SDK text and dwarf data
ARCH=x86_64 "$work/appimagetool.d/squashfs-root/AppRun" --no-appstream \
    --comp zstd --mksquashfs-opt -Xcompression-level \
    --mksquashfs-opt 10 "$app" "$work/$image"

# --------------------------------------------------------------- the tar
rm -rf "$work/dist"
mkdir -p "$work/dist/cctools/bin"
cp "$work/$image" "$work/dist/cctools/"
( cd "$work/dist/cctools/bin"
  for t in $targets; do
      for c in clang clang++ swiftc swift; do
          ln -s "../$image" "$t-$c"
      done
  done
  for f in "$prefix"/bin/*-apple-darwin11-*; do
      ln -s "../$image" "${f##*/}"
  done
  ln -s "../$image" ld )
( cd "$work/dist/cctools"
  ln -s .cctools-cache/sdk sdk
  ln -s .cctools-cache/darwin darwin )
# the image is already compressed, xz -0 just makes one file of the tree
mkdir -p "$out"
rm -f "$out/cctools-$version.tar.xz"
tar -C "$work/dist" -I 'xz -T0 -0' -cf "$out/cctools-$version.tar.xz" cctools

ls -l "$out/cctools-$version.tar.xz"
