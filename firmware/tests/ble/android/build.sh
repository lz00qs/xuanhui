#!/usr/bin/env bash
# Build the local test APK without Gradle. Only --install uses USB ADB.
set -euo pipefail
umask 077

if [[ $# -lt 1 || $# -gt 2 || ! -d "$1" || ( $# == 2 && "$2" != --install ) ]]; then
    printf 'Usage: bash %s <existing scratch directory outside the checkout> [--install]\n' "$0" >&2
    exit 2
fi
here=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(CDPATH= cd -- "$here/../../../.." && pwd -P)
scratch=$(CDPATH= cd -- "$1" && pwd -P)
case "$scratch/" in
    "$repo/"*) printf 'Choose a scratch directory outside the checkout.\n' >&2; exit 2 ;;
esac

sdk=${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Library/Android/sdk}}
tools=$sdk/build-tools/35.0.0
platform=$sdk/platforms/android-35/android.jar
if [[ -z ${JAVA_HOME:-} ]]; then
    JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home
fi
export JAVA_HOME
for tool in "$JAVA_HOME/bin/"{javac,jar,keytool} "$tools/"{aapt2,d8,zipalign,apksigner}; do
    if [[ ! -x "$tool" ]]; then printf 'Missing build tool: %s\n' "$tool" >&2; exit 2; fi
done
if [[ ! -f "$platform" ]]; then
    printf 'Missing Android 35 SDK platform: %s\n' "$platform" >&2
    exit 2
fi

key=$scratch/bleprobe-test.p12
apk=$scratch/bleprobe.apk
if [[ -L "$key" || -L "$apk" ]]; then
    printf 'Do not use symbolic links for the signing key or APK.\n' >&2
    exit 2
fi
work=$(mktemp -d "$scratch/.bleprobe-build.XXXXXX")
mkdir "$work/classes" "$work/dex"
"$JAVA_HOME/bin/javac" --release 11 -Xlint:all -classpath "$platform" \
    -d "$work/classes" "$here/"*.java
"$JAVA_HOME/bin/jar" --create --file "$work/classes.jar" -C "$work/classes" .
"$tools/d8" --min-api 34 --lib "$platform" --output "$work/dex" "$work/classes.jar"
"$tools/aapt2" link -I "$platform" --manifest "$here/AndroidManifest.xml" \
    --min-sdk-version 34 --target-sdk-version 35 --version-code 1 --version-name 1.0 \
    -o "$work/unsigned.apk"
zip -q -j "$work/unsigned.apk" "$work/dex/classes.dex"
"$tools/zipalign" -f 4 "$work/unsigned.apk" "$work/aligned.apk"

# Public password on a per-scratch debug key. Never use this key in a release.
if [[ ! -f "$key" ]]; then
    "$JAVA_HOME/bin/keytool" -genkeypair -keystore "$key" -storetype PKCS12 \
        -alias bleprobe-test -storepass android -keypass android -keyalg RSA -keysize 2048 \
        -validity 10000 -dname 'CN=XuanHui Local BLE Test' >&2
fi
"$tools/apksigner" sign --ks "$key" --ks-key-alias bleprobe-test \
    --ks-pass pass:android --key-pass pass:android --out "$work/bleprobe.apk" "$work/aligned.apk"
"$tools/apksigner" verify --verbose "$work/bleprobe.apk" >&2
"$tools/zipalign" -c 4 "$work/bleprobe.apk"
install -m 600 "$work/bleprobe.apk" "$apk"
printf '%s\n' "$apk"
if [[ ${2:-} == --install ]]; then
    adb -d install -r -g "$apk"
    adb -d shell am start -W -n org.xuanhui.bleprobe/.MainActivity
fi
