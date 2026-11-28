#!/bin/zsh
set -euo pipefail

PROJECT="${0:A:h}"
cd "$PROJECT"

CLEAN=0
if [[ "${1:-}" == "--clean" ]]; then
    CLEAN=1
fi

if [[ -n "${CMAKE:-}" && -x "${CMAKE}" ]]; then
    CMAKE_TOOL="$CMAKE"
elif command -v cmake >/dev/null 2>&1; then
    CMAKE_TOOL="$(command -v cmake)"
elif [[ -x "$PROJECT/../work/tools/cmake-wheel/cmake/data/bin/cmake" ]]; then
    CMAKE_TOOL="$PROJECT/../work/tools/cmake-wheel/cmake/data/bin/cmake"
else
    print -u2 'Hata: cmake bulunamadı. PATH içine ekleyin veya CMAKE=... ile yolunu verin.'
    exit 1
fi

MODEL="$PROJECT/Model/ggml-small-q5_1.bin"
EXPECTED="ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
ACTUAL="$(shasum -a 256 "$MODEL" | cut -d ' ' -f 1)"
[[ "$ACTUAL" == "$EXPECTED" ]] || { print -u2 'Model doğrulaması başarısız.'; exit 1; }

if [[ "$CLEAN" -eq 1 ]]; then
    rm -rf Build/whisper Build/swift-cache
fi

if [[ ! -x Build/whisper/bin/whisper-cli ]]; then
    "$CMAKE_TOOL" -S vendor/whisper.cpp -B Build/whisper \
        -DCMAKE_BUILD_TYPE=Release \
        -DBUILD_SHARED_LIBS=OFF \
        -DGGML_METAL=ON \
        -DGGML_METAL_EMBED_LIBRARY=ON \
        -DWHISPER_BUILD_TESTS=OFF \
        -DWHISPER_BUILD_SERVER=OFF \
        -DWHISPER_CURL=OFF \
        -DWHISPER_BUILD_IS_DEV=OFF
    "$CMAKE_TOOL" --build Build/whisper --target whisper-cli -j 4
fi

mkdir -p Build/swift-cache
STAGE="$PROJECT/Build/.Mic Man.app.staging"
OUTPUT="$PROJECT/Mic Man.app"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"

swiftc -swift-version 5 -target arm64-apple-macos13.0 -O \
    -module-cache-path Build/swift-cache \
    -framework Cocoa -framework AVFoundation -framework ScreenCaptureKit -framework CoreMedia -framework CoreAudio \
    Sources/*.swift \
    -o "$STAGE/Contents/MacOS/MicMan"

cp Info.plist "$STAGE/Contents/Info.plist"
cp Build/whisper/bin/whisper-cli "$STAGE/Contents/Resources/"
cp "$MODEL" "$STAGE/Contents/Resources/"
cp Resources/AppIcon.icns "$STAGE/Contents/Resources/"
cp LICENSE "$STAGE/Contents/Resources/APP-LICENSE.txt"
cp MODEL-LICENSE.txt "$STAGE/Contents/Resources/MODEL-LICENSE.txt"
cp vendor/whisper.cpp/LICENSE "$STAGE/Contents/Resources/WHISPER-LICENSE.txt"

codesign --force --sign - "$STAGE/Contents/Resources/whisper-cli"
codesign --force --sign - "$STAGE"

rm -rf "$OUTPUT"
mv "$STAGE" "$OUTPUT"
codesign --verify --deep --strict "$OUTPUT"

print "Hazır: $OUTPUT"
