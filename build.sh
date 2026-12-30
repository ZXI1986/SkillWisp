#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.cargo/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET=13.0
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$HOME=/home/builder"
cargo build --locked --release -p skiiil-ffi
mkdir -p build
stage=$(mktemp -d "$PWD/build/stage.XXXXXX")
app="$stage/skiiil.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Center/"{assets,scripts}
cp Resources/SkillWisp.icns "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
cp Center/assets/*.{js,css,html,json} "$app/Contents/Resources/Center/assets/"
cp Center/scripts/{assistant,deep}.py "$app/Contents/Resources/Center/scripts/"
clang -Wall -Werror -O2 -fobjc-arc -mmacosx-version-min=13.0 \
  -I core/skiiil-ffi/include \
  -framework Cocoa -framework CoreServices -framework ServiceManagement \
  -framework UserNotifications -framework NaturalLanguage -framework Carbon \
  -framework QuartzCore -framework ApplicationServices \
  -framework Security -framework SystemConfiguration \
  Sources/*.m target/release/libskiiil_ffi.a \
  -o "$app/Contents/MacOS/skiiil"
strip -S -x "$app/Contents/MacOS/skiiil"
codesign --sign "${SKILLWISP_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --deep "$app"
if [[ -e build/skiiil.app ]]; then mv build/skiiil.app "$stage/previous.app"; fi
mv "$app" build/
echo "Built build/skiiil.app"
