#!/usr/bin/env bash
# Compila y firma el APK v2.9 sin Gradle: aapt2 + javac + d8 + zipalign + apksigner.
# © 2026 Héctor Valencia. La llave vive fuera del repo; nunca se imprime la contraseña.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS="${TOOLS:-$HOME/workspace/tools}"
JAVA_HOME="${JAVA_HOME:-$TOOLS/jdk-17.0.21.1+2}"
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"
ANDROID_JAR="${ANDROID_JAR:-$TOOLS/android-35/android.jar}"
BUILD_TOOLS="${BUILD_TOOLS:-$TOOLS/android-15}"
KEYSTORE="${KEYSTORE:?Define KEYSTORE con la ruta privada de la llave fija}"
KEY_PASS_FILE="${KEY_PASS_FILE:?Define KEY_PASS_FILE con la ruta privada de la contraseña}"
OUT="${OUT:-$ROOT/mi-artista-virtual.apk}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/assets/icons" "$WORK/classes" "$WORK/dex" "$WORK/compiled"
for item in index.html descarga.html privacidad.html terminos.html eliminacion-datos.html \
            manifest.webmanifest sw.js LICENSE AUTORIA.md README.md kit-para-compartir.md; do
  cp -r "$ROOT/$item" "$WORK/assets/"
done
cp "$ROOT"/icons/*.png "$WORK/assets/icons/"
"$BUILD_TOOLS/aapt2" compile --dir "$ROOT/android/app/src/main/res" -o "$WORK/compiled/res.zip"
"$BUILD_TOOLS/aapt2" link -I "$ANDROID_JAR" \
  --manifest "$ROOT/android/app/src/main/AndroidManifest.xml" \
  -A "$WORK/assets" -o "$WORK/unsigned.apk" "$WORK/compiled/res.zip"
javac -encoding UTF-8 -source 17 -target 17 -cp "$ANDROID_JAR" -d "$WORK/classes" \
  "$ROOT/android/app/src/main/java/com/hectorvalencia/miartistavirtual/MainActivity.java"
"$BUILD_TOOLS/d8" --lib "$ANDROID_JAR" --min-api 24 --output "$WORK/dex" \
  $(find "$WORK/classes" -name '*.class')
cp "$WORK/unsigned.apk" "$WORK/with-dex.apk"
(cd "$WORK/dex" && zip -q "$WORK/with-dex.apk" classes.dex)
"$BUILD_TOOLS/zipalign" -p -f 4 "$WORK/with-dex.apk" "$WORK/aligned.apk"
head -n 1 "$KEY_PASS_FILE" > "$WORK/pass.txt"
head -n 1 "$KEY_PASS_FILE" >> "$WORK/pass.txt"
chmod 600 "$WORK/pass.txt"
"$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-key-alias miartistavirtual \
  --ks-pass "file:$WORK/pass.txt" --key-pass "file:$WORK/pass.txt" \
  --out "$OUT" "$WORK/aligned.apk"
"$BUILD_TOOLS/apksigner" verify --verbose --print-certs "$OUT" | head -8
"$BUILD_TOOLS/zipalign" -c -p 4 "$OUT"
"$BUILD_TOOLS/aapt" dump badging "$OUT" | head -4
sha256sum "$OUT"; ls -lh "$OUT"
