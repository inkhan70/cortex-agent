#!/usr/bin/env sh
# Install the bundled minimemory and start the API the app connects to.
# Termux: pkg install python && sh scripts/start_memory.sh
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENV="${CORTEX_VENV:-$HOME/.cortex-memory-venv}"
[ -x "$VENV/bin/python" ] || python3 -m venv "$VENV" 2>/dev/null || python -m venv "$VENV"
"$VENV/bin/python" -m pip install --quiet "$ROOT/minimemory"
exec "$VENV/bin/python" "$ROOT/memory_api/server.py" --root "${MEMORY_ROOT:-$HOME/minimemory_data}"
