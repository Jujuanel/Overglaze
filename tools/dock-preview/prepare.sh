#!/bin/zsh
# Builds tools/dock-preview/local/: app icons rendered from /Applications and
# the system SF Pro Rounded font. Both stay local and are not committed.
set -euo pipefail
cd "${0:A:h}"
swift extract-icons.swift local
cp /System/Library/Fonts/SFNSRounded.ttf local/
