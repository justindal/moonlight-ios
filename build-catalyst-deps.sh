#!/bin/bash
# Builds the Mac Catalyst slices of the prebuilt libraries into libs/, which the
# moonlight-mobile-deps release doesn't include yet. Run setup-deps.py first.
# Uses the same library commits and options as moonlight-mobile-deps.
set -e

ROOT=$(cd "$(dirname "$0")" && pwd)
LIBS="$ROOT/libs"
WORK="${WORK:-$ROOT/build/catalyst-deps}"
OS_MIN=18.0
ARCHS="arm64 x86_64"
SDK=$(xcrun --sdk macosx --show-sdk-path)
JOBS=$(sysctl -n hw.ncpu)

if [ ! -d "$LIBS/SDL3.xcframework" ]; then
    echo "Run setup-deps.py first" >&2
    exit 1
fi

mkdir -p "$WORK"
cd "$WORK"

fetch() {
    # $1 directory, $2 repository, $3 commit
    if [ ! -d "$1/.git" ]; then
        git init -q "$1"
        git -C "$1" remote add origin "$2"
    fi
    git -C "$1" fetch -q --depth 1 origin "$3"
    git -C "$1" checkout -q --force FETCH_HEAD
    git -C "$1" clean -q -fdx
}

fetch FFmpeg https://github.com/FFmpeg/FFmpeg.git 3f890fbfd9014843c51408c8f7ab3ba4aef7d354
fetch opus https://github.com/xiph/opus.git 22244de5a79bd1d6d623c32e72bf1954b56235be
fetch libexpat https://github.com/libexpat/libexpat.git bbdb35e85b68284cb20ad8876c56e9b80175babb
fetch SDL https://github.com/libsdl-org/SDL.git 147a8ee32dbf9ac02f3794964490687b6bbda1bc

for ARCH in $ARCHS; do
    TARGET="$ARCH-apple-ios$OS_MIN-macabi"
    FLAGS="-target $TARGET -isysroot $SDK -iframework $SDK/System/iOSSupport/System/Library/Frameworks"
    OUT="$WORK/out/$ARCH"
    rm -rf "$OUT"

    # FFmpeg: only the AV1 bitstream parser and the FLV muxer, as on iOS
    rm -rf "build-FFmpeg-$ARCH" && mkdir "build-FFmpeg-$ARCH"
    pushd "build-FFmpeg-$ARCH" > /dev/null
    ../FFmpeg/configure --prefix="$OUT/FFmpeg" \
        --cc="$(xcrun -f clang)" \
        --extra-cflags="$FLAGS" --extra-ldflags="$FLAGS" \
        --arch=$ARCH --target-os=darwin \
        --enable-cross-compile --disable-all --disable-autodetect --disable-x86asm \
        --enable-avcodec --enable-avformat --enable-muxer=flv --enable-decoder=av1 > /dev/null
    make -j$JOBS > /dev/null
    make install > /dev/null
    popd > /dev/null

    for LIB in opus libexpat; do
        SRC="$LIB"
        EXTRA="-DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF -DOPUS_INSTALL_CMAKE_CONFIG_MODULE=OFF -DOPUS_INSTALL_PKG_CONFIG_MODULE=OFF"
        if [ "$LIB" = libexpat ]; then
            SRC=libexpat/expat
            EXTRA="-DEXPAT_SHARED_LIBS=OFF -DEXPAT_BUILD_TOOLS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF -DEXPAT_BUILD_DOCS=OFF -DEXPAT_BUILD_PKGCONFIG=OFF"
        fi
        rm -rf "build-$LIB-$ARCH"
        cmake -S "$SRC" -B "build-$LIB-$ARCH" -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_OSX_ARCHITECTURES=$ARCH -DCMAKE_OSX_SYSROOT="$SDK" \
            -DCMAKE_C_FLAGS="$FLAGS" -DCMAKE_EXE_LINKER_FLAGS="$FLAGS" \
            -DCMAKE_INSTALL_PREFIX="$OUT/$LIB" -DCMAKE_INSTALL_LIBDIR=lib \
            -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DBUILD_SHARED_LIBS=OFF $EXTRA > /dev/null
        cmake --build "build-$LIB-$ARCH" -j$JOBS > /dev/null
        cmake --install "build-$LIB-$ARCH" > /dev/null
    done
done

# Static libraries, next to the iOS and tvOS ones
for LIB in FFmpeg/libavcodec FFmpeg/libavformat FFmpeg/libavutil opus/libopus libexpat/libexpat; do
    DIR="$LIBS/$(dirname $LIB)/lib/macOS-Catalyst"
    mkdir -p "$DIR"
    lipo -create $(for ARCH in $ARCHS; do echo "$WORK/out/$ARCH/$(dirname $LIB)/lib/$(basename $LIB).a"; done) -output "$DIR/$(basename $LIB).a"
done

# SDL3: add a Mac Catalyst slice to the xcframework
rm -rf SDL-catalyst.xcarchive
xcodebuild archive -quiet -project SDL/Xcode/SDL/SDL.xcodeproj -scheme SDL3 \
    -destination "generic/platform=macOS,variant=Mac Catalyst" -archivePath SDL-catalyst.xcarchive \
    SUPPORTS_MACCATALYST=YES SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
    IPHONEOS_DEPLOYMENT_TARGET=$OS_MIN CODE_SIGNING_ALLOWED=NO
CATALYST_FRAMEWORK=$(find SDL-catalyst.xcarchive/Products -name SDL3.framework -maxdepth 4 | head -1)

ARGS=()
for SLICE in "$LIBS"/SDL3.xcframework/*/SDL3.framework; do
    case "$SLICE" in *maccatalyst*) continue ;; esac
    ARGS+=(-framework "$SLICE")
done
rm -rf SDL3.xcframework
xcodebuild -create-xcframework "${ARGS[@]}" -framework "$CATALYST_FRAMEWORK" -output SDL3.xcframework > /dev/null
rm -rf "$LIBS/SDL3.xcframework"
mv SDL3.xcframework "$LIBS/SDL3.xcframework"

lipo -info "$LIBS"/*/lib/macOS-Catalyst/*.a
echo "Mac Catalyst libraries are in $LIBS"
