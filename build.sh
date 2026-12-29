#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
stage=$(mktemp -d "$PWD/build/stage.XXXXXX")
app="$stage/SkillWisp.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Center/"{assets,scripts}
cp Resources/SkillWisp.icns "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
cp Center/assets/*.{js,css,html,json} "$app/Contents/Resources/Center/assets/"
cp Center/scripts/{assistant,deep}.py "$app/Contents/Resources/Center/scripts/"
clang -Wall -Werror -O2 -fobjc-arc -mmacosx-version-min=13.0 -framework Cocoa -framework NaturalLanguage -framework Carbon -framework QuartzCore -framework ApplicationServices Sources/*.m -o "$app/Contents/MacOS/SkillWisp"
codesign --sign "${SKILLWISP_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --deep "$app"
if [[ -e build/SkillWisp.app ]]; then mv build/SkillWisp.app "$stage/previous.app"; fi
mv "$app" build/
echo "Built build/SkillWisp.app"
