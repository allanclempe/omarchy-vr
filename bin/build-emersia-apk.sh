#!/usr/bin/env bash
# Build the Emersia Quest 3 APK on Linux (x86_64 natively, or ARM64 Linux via
# host clang+lld + OpenJDK + userpages 4k FEX for x86_64 aapt2/zipalign).
set -euo pipefail

VR_DIR="${OMARCHY_VR_DIR:-$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)}"
EMERSIA_SRC="${EMERSIA_SRC:-${XDG_DATA_HOME:-$HOME/.local/share}/omarchy-vr/emersia}"
here="$EMERSIA_SRC/client/android"
vr_bin="$VR_DIR/bin"
out="$here/build"

[[ -d $here ]] || {
  echo "Emersia source not found at $EMERSIA_SRC (set EMERSIA_SRC or run install.sh first)" >&2
  exit 1
}

sdk="${ANDROID_HOME:-$HOME/.local/share/android-sdk}"
android_jar="$sdk/platforms/android-34/android.jar"
bt="$sdk/build-tools/${ANDROID_BUILD_TOOLS_VERSION:-35.0.0}"
ndk_ver="${ANDROID_NDK_VERSION:-27.2.12479018}"
min_api=29

arch=$(uname -m)
run_bt() {
  if [[ $arch == "aarch64" ]]; then
    userpages 4k FEXBash -c 'exec "$@"' -- "$@"
  else
    "$@"
  fi
}

if [[ $arch == "aarch64" ]]; then
  export ANDROID_HOME="$sdk"
  export ANDROID_NDK_VERSION="$ndk_ver"
  export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$vr_bin/android29-clang"
  export CC_aarch64_linux_android="$vr_bin/android29-clang"
  export AR_aarch64_linux_android=/usr/bin/llvm-ar
else
  ndk_bin="$sdk/ndk/$ndk_ver/toolchains/llvm/prebuilt/linux-x86_64/bin"
  export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$ndk_bin/aarch64-linux-android29-clang"
  export CC_aarch64_linux_android="$ndk_bin/aarch64-linux-android29-clang"
  export AR_aarch64_linux_android="$ndk_bin/llvm-ar"
fi

# OpenXR loader (Khronos, Apache-2.0/MIT) for immersive cylinder layers, pinned by hash.
loader_version=1.1.65
loader_sha256=a298c326085b09181c85235fb04d37510939bd30938ed4322c093c09780e8643
loader_dir="$here/third_party/openxr-loader-$loader_version"
if [[ ! -f $loader_dir/libopenxr_loader.so ]]; then
  echo "==> fetching OpenXR loader $loader_version"
  mkdir -p "$loader_dir"
  aar="$loader_dir/loader.aar"
  curl -fsSL -o "$aar" \
    "https://repo1.maven.org/maven2/org/khronos/openxr/openxr_loader_for_android/$loader_version/openxr_loader_for_android-$loader_version.aar"
  echo "$loader_sha256  $aar" | sha256sum -c --quiet -
  python3 -c 'import sys, zipfile; open(sys.argv[2], "wb").write(zipfile.ZipFile(sys.argv[1]).read("jni/arm64-v8a/libopenxr_loader.so"))' \
    "$aar" "$loader_dir/libopenxr_loader.so"
  rm -f "$aar"
fi

echo "==> native core (Rust, aarch64-linux-android)"
cargo build --release --target aarch64-linux-android --manifest-path "$here/native/Cargo.toml"
so="$here/native/target/aarch64-linux-android/release/libemersia_client.so"

rm -rf "$out" && mkdir -p "$out/classes" "$out/apk/lib/arm64-v8a"

echo "==> java"
mapfile -t java_files < <(find "$here/java" -name '*.java' | sort)
javac --release 11 -Xlint:-options -classpath "$android_jar" -d "$out/classes" "${java_files[@]}"
mapfile -t class_files < <(find "$out/classes" -name '*.class' | sort)
"$bt/d8" --release --min-api "$min_api" --lib "$android_jar" \
  --output "$out/apk" "${class_files[@]}"

echo "==> package"
run_bt "$bt/aapt2" link -o "$out/base.apk" -I "$android_jar" \
  --manifest "$here/AndroidManifest.xml" --min-sdk-version "$min_api" --target-sdk-version 32
cp "$so" "$loader_dir/libopenxr_loader.so" "$out/apk/lib/arm64-v8a/"

python3 - "$out/base.apk" "$out/apk" <<'PY'
import os, sys, zipfile
apk, root = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(apk, "a", zipfile.ZIP_DEFLATED) as z:
    for dirpath, _, files in os.walk(root):
        for f in sorted(files):
            path = os.path.join(dirpath, f)
            z.write(path, os.path.relpath(path, root))
PY

run_bt "$bt/zipalign" -f -p 4 "$out/base.apk" "$out/aligned.apk"

keystore="${EMERSIA_KEYSTORE:-$here/debug.keystore}"
if [[ ! -f $keystore ]]; then
  keytool -genkeypair -keystore "$keystore" -storepass android -keypass android \
    -alias emersia-debug -keyalg RSA -keysize 3072 -validity 10000 \
    -dname "CN=Emersia Debug" >/dev/null 2>&1
fi
"$bt/apksigner" sign --ks "$keystore" --ks-pass pass:android \
  --key-pass pass:android --out "$out/emersia.apk" "$out/aligned.apk"
rm -f "$out/base.apk" "$out/aligned.apk" "$out"/*.idsig
echo "==> $out/emersia.apk ($(du -h "$out/emersia.apk" | cut -f1))"
