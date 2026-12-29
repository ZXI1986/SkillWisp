#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash build.sh
/usr/bin/python3 -I install.py
