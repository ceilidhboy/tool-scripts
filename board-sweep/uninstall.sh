#!/bin/bash
# uninstall.sh — remove the board-sweep link
set -euo pipefail

BIN="$HOME/.local/bin/board-sweep"
if [ -L "$BIN" ] || [ -f "$BIN" ]; then
    rm -f "$BIN"
    echo "removed $BIN"
else
    echo "$BIN not present"
fi
