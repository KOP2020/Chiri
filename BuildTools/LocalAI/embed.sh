#!/bin/bash
# Xcode build phase. Model weights are managed in Application Support.
set -euo pipefail
src="$SRCROOT/build/localAI"
contents="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH"
if [[ ! -x "$src/MacOS/llama-server" || ! -x "$src/MacOS/paper-layout" ||
      "$SRCROOT/BuildTools/LocalAI/layout.cpp" -nt "$src/MacOS/paper-layout" ]]; then
    echo "error: Run BuildTools/LocalAI/prepare.sh to build the native workers." >&2
    exit 1
fi
mkdir -p "$contents"/{MacOS,Frameworks,Resources/LocalLicenses}
for binary in MacOS/llama-server MacOS/paper-layout Frameworks/libonnxruntime.1.dylib; do
    install -m 755 "$src/$binary" "$contents/$binary"
    if [[ "$CODE_SIGNING_ALLOWED" == YES && -n "$EXPANDED_CODE_SIGN_IDENTITY" ]]; then
        codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --options runtime "$contents/$binary"
    fi
done
cp "$src/Licenses/"* "$contents/Resources/LocalLicenses/"
