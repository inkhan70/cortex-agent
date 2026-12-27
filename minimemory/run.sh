#!/usr/bin/env bash
set -euo pipefail

# Offline-friendly production smoke test / install helper.
python -m pytest -q
python -m pip install --no-build-isolation .
python -m minimemory.cli --help >/dev/null
printf '%s\n' "minimemory $(python -c 'import minimemory; print(minimemory.__version__)') smoke test passed."
