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
clang -Wall -Werror -O2 -fobjc-arc -framework Cocoa -framework ApplicationServices -framework NaturalLanguage Sources/{Insertion,Match}.m Tests/InsertionTests.m -o build/insertion-tests
build/insertion-tests
python3 -B Center/scripts/test_sync.py
clang -Wall -Werror -O2 -fobjc-arc -framework Cocoa -framework CoreServices Sources/Catalog.m Tests/CatalogTests.m -o build/catalog-tests
# The live FSEvents check needs a desktop session with filesystem event access.
if [[ "${SKIIIL_TEST_EVENTS:-0}" == 1 ]]; then build/catalog-tests; fi

clang -Wall -Werror -O2 -fobjc-arc -framework Cocoa -framework ApplicationServices -framework NaturalLanguage Sources/Match.m Tests/SendSafety.m -o build/send-safety
build/send-safety
