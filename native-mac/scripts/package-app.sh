#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h:h}"
exec python3 native-mac/scripts/release.py "$@"
