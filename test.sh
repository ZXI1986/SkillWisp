#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
clang -fobjc-arc -framework Foundation -framework NaturalLanguage Sources/Match.m Tests/MatchTests.m -o build/match-tests
build/match-tests
clang -O2 -fobjc-arc -framework Foundation -framework NaturalLanguage Sources/Match.m Tests/WorkflowTests.m -o build/workflow-tests
build/workflow-tests
python3 -B Center/scripts/test_assistant.py
python3 -B Center/scripts/test_deep.py
if command -v node >/dev/null; then node --check Center/assets/main.js; fi
plutil -lint Info.plist
