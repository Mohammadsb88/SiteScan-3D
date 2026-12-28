#!/usr/bin/env bash
set -euo pipefail
echo "Checking connected iPhone via USB (usbmuxd)..."
python3 -m pymobiledevice3 usbmux list || true
echo "Starting USB port forward 127.0.0.1:9096 -> iPhone 9096..."
exec python3 -m pymobiledevice3 usbmux forward 9096 9096
