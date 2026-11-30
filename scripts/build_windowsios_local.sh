#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
mode="${1:-embedded-vpn}"
case "$mode" in
    embedded-vpn)
        spec="project-local-vpn.yml"
        name="WindowsiOSLocalVPN"
        ;;
    external-vpn)
        spec="project-local.yml"
        name="WindowsiOSLocal"
        ;;
    *)
        echo "Usage: $0 [embedded-vpn|external-vpn]" >&2
        exit 2
        ;;
esac

if [[ -z "${WINDOWSIOS_LOCAL_TEAM:-}" ]]; then
    echo "Set WINDOWSIOS_LOCAL_TEAM to your Apple Developer team ID before building." >&2
    exit 2
fi

cd "$repo_root"
if [[ ! -f build/ios/libwinvm.a || ! -f ios/deps/lib/libslirp.a ]]; then
    echo "Build the iOS emulator and dependencies first. See the repository README." >&2
    exit 1
fi

mkdir -p build ios/deps
staging="$(mktemp -d "$repo_root/build/local-ipa.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

if [[ ! -f ios/deps/StikJIT.xcframework/ios-arm64/StikJIT.framework/StikJIT ]]; then
    curl --fail --silent --show-error --location \
        https://github.com/StikDebug/StikJIT/releases/download/2.0.1/StikJIT.xcframework.zip \
        -o "$staging/StikJIT.xcframework.zip"
    printf '%s  %s\n' c376687326a785f5ed1da8caca08adc709b56919019dd751bca059b92b175d95 \
        "$staging/StikJIT.xcframework.zip" | shasum -a 256 -c
    ditto -x -k "$staging/StikJIT.xcframework.zip" "$repo_root/ios/deps"
fi

if [[ ! -f ios/deps/idevice/libidevice_ffi.a || ! -f ios/deps/idevice/module.modulemap ]]; then
    curl --fail --silent --show-error --location \
        https://codeload.github.com/StikDebug/StikJIT/tar.gz/refs/tags/2.0.1 \
        -o "$staging/stikjit-source.tar.gz"
    printf '%s  %s\n' 7fb76ab01cc9ba11ba4df900910781bb3bf1f26dc8255e767bd8b3fb203c6bf5 \
        "$staging/stikjit-source.tar.gz" | shasum -a 256 -c
    mkdir -p ios/deps/idevice
    tar -xzf "$staging/stikjit-source.tar.gz" -C ios/deps/idevice --strip-components 2 \
        StikJIT-2.0.1/idevice/idevice.h \
        StikJIT-2.0.1/idevice/libidevice_ffi.a \
        StikJIT-2.0.1/idevice/module.modulemap
fi

xcodegen generate --spec "ios/$spec"
xcodebuild -project "ios/$name.xcodeproj" -scheme WindowsiOSLocal -configuration Release \
    -destination "${WINDOWSIOS_LOCAL_DESTINATION:-generic/platform=iOS}" \
    -derivedDataPath "build/$name" -allowProvisioningUpdates \
    "DEVELOPMENT_TEAM=${WINDOWSIOS_LOCAL_TEAM}" \
    "WINDOWSIOS_LOCAL_BUNDLE_ID=${WINDOWSIOS_LOCAL_BUNDLE_ID:-com.kc.ibuhs.windowsios.local}" \
    "WINDOWSIOS_MACHINE_MANIFEST_URL=${WINDOWSIOS_MACHINE_MANIFEST_URL:-}" \
    COMPILER_INDEX_STORE_ENABLE=NO build

app="$repo_root/build/$name/Build/Products/Release-iphoneos/WindowsiOSLocal.app"
codesign --verify --deep --strict "$app"
mkdir "$staging/Payload"
ditto "$app" "$staging/Payload/WindowsiOSLocal.app"
ditto -c -k --keepParent "$staging/Payload" "$staging/$name.ipa"
mv "$staging/$name.ipa" "$repo_root/build/$name.ipa"
echo "IPA: $repo_root/build/$name.ipa"
