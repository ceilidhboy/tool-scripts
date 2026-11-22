#!/bin/bash
# install.sh — link board-sweep into ~/.local/bin
set -euo pipefail

TOOL_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="$HOME/.local/bin"

mkdir -p "$BIN_DIR"
chmod +x "$TOOL_DIR/board-sweep"
ln -sf "$TOOL_DIR/board-sweep" "$BIN_DIR/board-sweep"

echo "linked $BIN_DIR/board-sweep -> $TOOL_DIR/board-sweep"
if ! echo "$PATH" | tr ':' '\n' | grep -qx "$BIN_DIR"; then
    echo "note: $BIN_DIR is not on PATH"
fi
