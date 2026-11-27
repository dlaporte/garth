#!/bin/bash
# Builds libgarthchat.a: the garth_chat bridge plus the parts of llama.cpp's `common` library it needs
# (chat templates, Jinja, tool-call parsers). Links against the prebuilt vendor/build-apple/llama.xcframework,
# no cmake and no framework rebuild.
#
#   Runtime/build.sh         build vendor/garthchat/{macos,iphoneos,iphonesimulator}/libgarthchat.a
#   Runtime/build.sh test    also build Runtime/test_chat (macOS) -> vendor/garthchat/test_chat
set -euo pipefail
export PATH=/opt/homebrew/bin:$PATH        # Homebrew git: the system git could not reach GitHub from this Mac

TAG=prism-b12178-03ec600                       # must match the tag llama.xcframework was built from
REPO=https://github.com/PrismML-Eng/llama.cpp

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=$ROOT/vendor/llama-src
OUT=$ROOT/vendor/garthchat
XCF=$ROOT/vendor/build-apple/llama.xcframework

if [ ! -d "$SRC/common" ]; then
    git clone --depth 1 --branch "$TAG" "$REPO" "$SRC"
fi
# The chat code must be built from the same source as the framework it links against.
HAVE=$(git -C "$SRC" describe --tags --exact-match 2>/dev/null || true)
if [ "$HAVE" != "$TAG" ]; then
    echo "vendor/llama-src is at '${HAVE:-unknown}', not $TAG. Remove it (or check out $TAG) and run this again." >&2
    exit 1
fi

# The smallest set of common sources that links. Left out on purpose: arg, download, hf-cache, http, console,
# preset, fit, speculative, ngram-*, llguidance, subproc (see garth_stubs.cpp for the three stand-ins).
SOURCES=(
    common/chat.cpp
    common/chat-auto-parser-generator.cpp
    common/chat-auto-parser-helpers.cpp
    common/chat-diff-analyzer.cpp
    common/chat-peg-parser.cpp
    common/peg-parser.cpp
    common/json.cpp
    common/json-schema.cpp
    common/json-schema-to-grammar.cpp
    common/unicode.cpp
    common/trie.cpp
    common/log.cpp
    common/common.cpp
    common/sampling.cpp
    common/reasoning-budget.cpp
)
for f in "$SRC"/common/jinja/*.cpp "$SRC"/common/parsers/*.cpp; do
    SOURCES+=("${f#"$SRC"/}")
done

mkdir -p "$OUT"
cp "$ROOT/Runtime/garth_chat.h" "$OUT/garth_chat.h"

# build-info.cpp, which cmake would generate from the template
NUMBER=${TAG#prism-b}; NUMBER=${NUMBER%%-*}
sed -e "s/@LLAMA_BUILD_NUMBER@/$NUMBER/" -e "s/@LLAMA_BUILD_COMMIT@/${TAG##*-}/" \
    -e "s/@BUILD_COMPILER@/clang/" -e "s/@BUILD_TARGET@/apple/" \
    "$SRC/common/build-info.cpp.in" > "$OUT/build-info.cpp"

FLAGS=(-std=c++17 -O2 -DNDEBUG -fvisibility=hidden -fvisibility-inlines-hidden -w
       -I"$SRC/include" -I"$SRC/ggml/include" -I"$SRC/common" -I"$SRC/vendor" -I"$ROOT/Runtime")
JOBS=$(sysctl -n hw.ncpu)

compile_one() {
    xcrun clang++ "${FLAGS[@]}" -target "$TARGET" -isysroot "$SYSROOT" -c "$1" -o "$2"
}

build() {   # platform, sdk, target triple
    local platform=$1 obj=$OUT/obj/$1 pids=() running=0
    SYSROOT=$(xcrun --sdk "$2" --show-sdk-path); TARGET=$3
    rm -rf "$obj"; mkdir -p "$obj" "$OUT/$platform"
    local all=("${SOURCES[@]/#/$SRC/}" "$OUT/build-info.cpp" "$ROOT/Runtime/garth_chat.cpp" "$ROOT/Runtime/garth_stubs.cpp")
    for f in "${all[@]}"; do
        local name=${f#"$SRC"/}; name=${name#"$ROOT"/}; name=${name%.cpp}
        compile_one "$f" "$obj/${name//\//_}.o" &
        pids+=($!)
        if [ $((++running % JOBS)) -eq 0 ]; then
            for p in "${pids[@]}"; do wait "$p"; done
            pids=()
        fi
    done
    for p in ${pids[@]+"${pids[@]}"}; do wait "$p"; done
    rm -f "$OUT/$platform/libgarthchat.a"
    xcrun libtool -static -no_warning_for_no_symbols -o "$OUT/$platform/libgarthchat.a" "$obj"/*.o
    echo "built $OUT/$platform/libgarthchat.a ($(du -h "$OUT/$platform/libgarthchat.a" | cut -f1 | tr -d ' '))"
}

# minimum OS versions match the framework's slices
build macos           macosx          arm64-apple-macos13.3
build iphoneos        iphoneos        arm64-apple-ios16.4
build iphonesimulator iphonesimulator arm64-apple-ios16.4-simulator

if [ "${1:-}" = test ]; then
    FW=$XCF/macos-arm64_x86_64
    xcrun clang++ -std=c++17 -O2 -target arm64-apple-macos13.3 -isysroot "$(xcrun --sdk macosx --show-sdk-path)" \
        -I"$FW/llama.framework/Headers" -I"$ROOT/Runtime" "$ROOT/Runtime/test_chat.cpp" \
        "$OUT/macos/libgarthchat.a" -F"$FW" -framework llama -Wl,-rpath,"$FW" -o "$OUT/test_chat"
    echo "built $OUT/test_chat"
fi
