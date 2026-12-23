#!/bin/bash
# Local, ad-hoc signed Apple silicon build. No signing identity or network service is needed at runtime.
set -euo pipefail
cd "$(dirname "$0")/../.."
output="$PWD/build/distribution"
derived="$PWD/build/release"
if [[ $# -gt 0 ]]; then derived="$1"; fi
if [[ $# -gt 1 ]]; then output="$2"; fi
mkdir -p "$derived" "$output"
derived="$(cd "$derived" && pwd)"
output="$(cd "$output" && pwd)"
name="Chiri"
disk="$output/啾译 Chiri - Apple Silicon.dmg"
if [[ -e "$disk" ]]; then
    echo "An image already exists at $disk. Choose another output folder." >&2
    exit 1
fi
if [[ ! -x build/localAI/MacOS/llama-server || ! -x build/localAI/MacOS/paper-layout ||
      BuildTools/LocalAI/layout.cpp -nt build/localAI/MacOS/paper-layout ||
      BuildTools/LocalAI/prepare.sh -nt build/localAI/MacOS/llama-server ]]; then
    BuildTools/LocalAI/prepare.sh
fi

xcodebuild build -project Easydict.xcodeproj -scheme Easydict -configuration Release \
    -derivedDataPath "$derived" -packageAuthorizationProvider netrc -onlyUsePackageVersionsFromResolvedFile \
    -destination 'platform=macOS,arch=arm64' -jobs 6 ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
    COMPILER_INDEX_STORE_ENABLE=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO

stage="$(mktemp -d "$output/.package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/image"
app="$stage/image/$name.app"
ditto "$derived/Build/Products/Release/Easydict.app" "$app"
contents="$app/Contents"
[[ "$(plutil -extract CFBundleIdentifier raw "$contents/Info.plist")" == com.kop2020.EasydictLocal ]]
[[ -e "$contents/Resources/LocalLicenses/versions.txt" && -e "$contents/Resources/Chiri.icns" ]]
[[ "$(plutil -extract CFBundleDisplayName raw "$contents/Info.plist")" == "$name" ]]
for executable in "$contents"/MacOS/{Easydict,llama-server,paper-layout}; do
    xcrun strip -S -x "$executable"
done
for item in "$contents"/Frameworks/*.dylib "$contents"/MacOS/{llama-server,paper-layout}; do
    lipo -verify_arch arm64 "$item"
    codesign --force --sign - --timestamp=none "$item"
done
lipo -verify_arch arm64 "$contents/MacOS/Easydict"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ln -s /Applications "$stage/image/Applications"
cp docs/user-docs/zh/LOCAL.md "$stage/image/使用说明.md"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "$name" -srcfolder "$stage/image" "$stage/disk.dmg"
hdiutil verify -quiet "$stage/disk.dmg"
mv "$stage/disk.dmg" "$disk"
echo "Created $disk"
