#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
clang -fobjc-arc -framework Foundation Sources/Match.m Tests/MatchTests.m -o build/match-tests
build/match-tests
python3 -B Center/scripts/test_assistant.py
if command -v node >/dev/null; then node --check Center/assets/main.js; fi
plutil -lint Info.plist
