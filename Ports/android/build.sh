#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
source ./env.sh
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
tools="$sdk/build-tools/${BUILD_TOOLS:-36.0.0}"
android="$sdk/platforms/android-36/android.jar"
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 17)}"
export PATH="$JAVA_HOME/bin:$PATH"
export ANDROID_USER_HOME="$PWD/.build/android-home"
export ANDROID_PREFS_ROOT="$ANDROID_USER_HOME"
out="$PWD/.build/ports"
mkdir -p "$out" "$ANDROID_USER_HOME"
umask 077
keystore="$ANDROID_USER_HOME/test.p12"
pass=pass:android
if [[ "$#" -gt 0 && "$1" == release ]]; then
  keystore="$PWD/.build/signing/android-release.p12"
  password="$PWD/.build/signing/android-release.pass"
  if [[ ! -s "$keystore" || ! -s "$password" ]]; then
    echo "Missing release identity in .build/signing. Refusing to sign a release with a test key." >&2
    exit 1
  fi
  pass="file:$password"
elif [[ ! -f "$keystore" ]]; then
  keytool -genkeypair -keystore "$keystore" -storepass android -alias local -keyalg RSA -keysize 2048 -validity 3650 -dname 'CN=OpenSkyDive Local Test' -noprompt
fi
assemble() {
  local dir="$1" name="$2" stage
  stage="$(mktemp -d "$TMPDIR/android.XXXXXXXX")"
  "$tools/aapt2" compile --dir "$dir/res" -o "$stage/res.zip"
  local assets=Ports/shared
  if [[ "$name" == OpenSkyDiveChecks && -s .build/talk-test/talk.zip ]]; then
    assets="$stage/testassets"
    mkdir "$assets"
    cp .build/talk-test/{talk.zip,p.pcm,r.pcm,s.pcm,other.pcm,working.pcm} "$assets/"
  fi
  "$tools/aapt2" link -I "$android" --manifest "$dir/AndroidManifest.xml" --min-sdk-version 31 --target-sdk-version 36 \
    --java "$stage/generated" -A "$assets" -o "$stage/app.apk" "$stage/res.zip"
  mkdir "$stage/compiled"
  javac -encoding UTF-8 --release 8 -classpath "$android:$out/agent-test-api.jar" -d "$stage/compiled" "$dir"/java/*.java "$stage"/generated/app/openskydive/*/R.java
  jar cf "$stage/all.jar" -C "$stage/compiled" .
  if [[ "$name" == OpenSkyDive && "$tests" == yes ]]; then cp "$stage/all.jar" "$out/agent-test-api.jar"; fi
  "$tools/d8" --min-api 31 --lib "$android" --output "$stage" "$stage/all.jar"
  (cd "$stage";zip -q app.apk classes.dex)
  "$tools/zipalign" -P 16 -f 4 "$stage/app.apk" "$stage/aligned.apk"
  "$tools/apksigner" sign --ks "$keystore" --ks-pass "$pass" --out "$out/$name.apk" "$stage/aligned.apk"
  "$tools/apksigner" verify "$out/$name.apk"
  rm -rf "$stage"
  echo "Verified $out/$name.apk"
}
tests=no; if [[ "$#" -gt 0 && "$1" == test ]]; then tests=yes; fi
assemble Ports/android OpenSkyDive
if [[ "$tests" == yes ]]; then
  assemble Ports/android/tests OpenSkyDiveChecks
  rm -f "$out/agent-test-api.jar"
fi
