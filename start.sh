#!/usr/bin/env sh
set -eu
cd "$(dirname "$0")"
if ! sh setup.sh --check; then
    echo "Run sh setup.sh --repair to fix missing dependencies." >&2
    exit 1
fi
export LD_LIBRARY_PATH="$PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$PREFIX/bin/python" webui.py "$@"
