#!/bin/sh
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$(cd "$HERE/../../tweak/Sources" && pwd)
mkdir -p "$HERE/build"
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun clang -target arm64-apple-ios26.0-simulator -fobjc-arc -isysroot "$SDK" \
    -I"$SRC" -framework Foundation -framework UIKit \
    "$HERE/main.m" "$SRC/Shared/AdBlock/Feeds.m" "$SRC/Shared/AdBlock/Protobuf.m" -o "$HERE/build/feed-filter"
xcrun simctl spawn booted "$HERE/build/feed-filter"
