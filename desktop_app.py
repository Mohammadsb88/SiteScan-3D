#!/usr/bin/env python3
"""SiteScan-3D Native Linux Desktop App (GTK4 + WebKitGTK 6.0)."""

import os
import socket
import subprocess
import sys
import time
from pathlib import Path

import gi
gi.require_version("Gtk", "4.0")
gi.require_version("WebKit", "6.0")
from gi.repository import Gio, GLib, Gtk, WebKit

ROOT = Path(__file__).resolve().parent
PORT = int(os.environ.get("SITESCAN_PORT", "9096"))
URL = f"http://127.0.0.1:{PORT}"


def is_server_running() -> bool:
    try:
        with socket.create_connection(("127.0.0.1", PORT), timeout=0.6):
            return True
    except Exception:
        return False


class SiteScanDesktopApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="dev.sitescan.studio", flags=Gio.ApplicationFlags.FLAGS_NONE)
        self.server_proc = None

    def do_activate(self):
        if not is_server_running():
            self.server_proc = subprocess.Popen(
                [sys.executable, str(ROOT / "server.py")],
                cwd=str(ROOT),
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            for _ in range(30):
                if is_server_running():
                    break
                time.sleep(0.1)

        win = self.props.active_window
        if not win:
            win = Gtk.ApplicationWindow(application=self)
            win.set_title("SiteScan-3D V2 — iPhone 18 Pro LiDAR True-Color Studio")
            win.set_default_size(1440, 900)

            settings = WebKit.Settings()
            settings.set_enable_webgl(True)
            settings.set_enable_developer_extras(True)
            settings.set_hardware_acceleration_policy(WebKit.HardwareAccelerationPolicy.ALWAYS)

            webview = WebKit.WebView(settings=settings)
            webview.load_uri(URL)

            # Allow DXF/GLB downloads natively to ~/Downloads
            ctx = webview.get_network_session()
            ctx.connect("download-started", self._on_download)

            win.set_child(webview)
        win.present()

    def _on_download(self, _session, download):
        def decide_dest(_dl, suggested):
            dl_dir = Path.home() / "Downloads"
            dl_dir.mkdir(parents=True, exist_ok=True)
            dest = dl_dir / (suggested or "sitescan_export.bin")
            download.set_destination(str(dest))
            return True
        download.connect("decide-destination", decide_dest)

    def do_shutdown(self):
        if self.server_proc and self.server_proc.poll() is None:
            self.server_proc.terminate()
        Gtk.Application.do_shutdown(self)


if __name__ == "__main__":
    app = SiteScanDesktopApp()
    raise SystemExit(app.run(sys.argv))
