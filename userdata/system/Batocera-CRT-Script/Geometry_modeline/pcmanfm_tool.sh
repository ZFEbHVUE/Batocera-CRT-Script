#!/bin/bash
export DISPLAY="${DISPLAY:-:0.0}"
DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
export PYGAME_HIDE_SUPPORT_PROMPT=1
if [ "${1:-}" = --launch ]; then
  # Preflight before any child starts. Never retry after --launch begins.
  if ! command -v python3 >/dev/null 2>&1 || ! python3 -B -c \
    'import sys; sys.path.insert(0, sys.argv[1]); import pcmanfm_tool' "$DIR" 2>/dev/null; then
    exec pcmanfm /userdata
  fi
fi
mkdir -p /userdata/system/logs
exec python3 -B "$DIR/pcmanfm_tool.py" "$@" >>/userdata/system/logs/pcmanfm_tool.log 2>&1
