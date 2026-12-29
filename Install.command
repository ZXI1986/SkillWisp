#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
dest="$HOME/Applications/SkillWisp.app"
if [[ -e "$dest" ]]; then
    echo '已有 SkillWisp，请先退出并移走旧版，安装程序不会覆盖。'
    exit 1
fi
bash build.sh
mkdir -p "$HOME/Applications"
ditto build/SkillWisp.app "$dest"
codesign --verify --strict --deep "$dest"
open "$dest"
