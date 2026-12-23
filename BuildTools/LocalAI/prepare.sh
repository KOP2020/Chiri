#!/bin/bash
# Build the pinned native workers once, before opening the Xcode project.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
cache="$HOME/Library/Caches/Easydict/LocalDependencies"
out="$root/build/localAI"
commit=69e62fc77c911da169cc8726b490028d53bb90fe
version=1.32.0
src="$cache/llama.cpp-$commit"
ort="$cache/onnxruntime-osx-arm64-$version"
build="$cache/metal-$commit"
mkdir -p "$cache" "$out"/{MacOS,Frameworks,Licenses}

fetch_archive() {
    local target="$cache/$1" hash="$2" url="$3"
    if [[ ! -f "$target" ]] || [[ "$(shasum -a 256 "$target" | cut -d' ' -f1)" != "$hash" ]]; then
        curl --proto '=https' --proto-redir '=https' --fail --location --retry 3 "$url" -o "$target.part"
        echo "$hash  $target.part" | shasum -a 256 -c -
        mv "$target.part" "$target"
    fi
    tar -xzf "$target" -C "$cache"
}

if [[ "$(uname -m)" != arm64 ]]; then
    echo "Chiri requires an Apple silicon Mac." >&2
    exit 1
fi
if ! command -v cmake >/dev/null || ! command -v ninja >/dev/null; then
    if ! command -v uv >/dev/null; then
        echo "Install CMake and Ninja or uv, then run this script again." >&2
        exit 1
    fi
    if [[ ! -x "$cache/tools/bin/cmake" || ! -x "$cache/tools/bin/ninja" ]]; then
        uv venv "$cache/tools"
        uv pip install --python "$cache/tools/bin/python" cmake ninja
    fi
    export PATH="$cache/tools/bin:$PATH"
fi

fetch_archive "llama-$commit.tar.gz" fb1eb00f0779dd1bf468f4bacc182cd91646bded826bbf0b025f673aeb77dd50 \
    "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/$commit"
fetch_archive "onnx-$version.tgz" 8ddca23f532b9d4fbb279ba9b08dab6c0ac94fdc9aec2eb44a1db7049216c043 \
    "https://github.com/microsoft/onnxruntime/releases/download/v$version/onnxruntime-osx-arm64-$version.tgz"

cmake -G Ninja -S "$src" -B "$build" -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON \
    -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF \
    -DLLAMA_BUILD_SERVER=ON -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF \
    -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_APP=OFF -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DLLAMA_BUILD_COMMIT="$commit"
cmake --build "$build" --target llama-server -j 5
install -m 755 "$build/bin/llama-server" "$out/MacOS/llama-server"
install -m 755 "$ort/lib/libonnxruntime.$version.dylib" "$out/Frameworks/libonnxruntime.1.dylib"
xcrun clang++ -std=c++17 -Wall -Wextra -Werror -O3 -arch arm64 -mmacosx-version-min=14.0 \
    -isystem "$ort/include" BuildTools/LocalAI/layout.cpp -L "$ort/lib" -lonnxruntime \
    -Wl,-rpath,@executable_path/../Frameworks -o "$out/MacOS/paper-layout"
cp "$ort/LICENSE" "$out/Licenses/ONNX-Runtime.txt"
cp "$ort/ThirdPartyNotices.txt" "$out/Licenses/ONNX-ThirdPartyNotices.txt"
cp "$src/LICENSE" "$out/Licenses/llama.cpp.txt"
cp "$src/licenses/"* "$out/Licenses/"
cp LICENSE "$out/Licenses/Easydict.txt"
printf 'llama.cpp %s\nONNX Runtime %s\n' "$commit" "$version" > "$out/Licenses/versions.txt"
echo "Prepared native workers in $out."
