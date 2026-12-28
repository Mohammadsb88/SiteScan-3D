#!/usr/bin/env bash
set -euo pipefail
cd /home/msb/projects/sitescan-3d
exec python3 /home/msb/projects/sitescan-3d/desktop_app.py "$@"
