#!/usr/bin/env python3
"""SiteScan-3D V2 Live Studio Server
- Multi-site manager + DWG underlay
- Real-time RGB vertex-colored LiDAR Mesh + Wall + Pin + 48MP Photo ingestion
- Scannable SVG QR pairing endpoint (/api/qr)
- Color GLTF 2.0 (.glb) & AutoCAD (.dxf) exporter
- Non-blocking USB iPhone monitor via pymobiledevice3
"""

import base64
import json
import math
import mimetypes
import os
import queue
import socket
import struct
import subprocess
import threading
import time
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from qr_gen import qr_svg

try:
    import ezdxf
except ImportError:
    ezdxf = None

ROOT = Path(__file__).resolve().parent
WEB_DIR = ROOT / "web"
SCANS_DIR = ROOT / "scans"
EXPORTS_DIR = ROOT / "exports"
TEMPLATE_DWG_JSON = Path("/home/msb/projects/electrical-plan-g-3d/building_data.json")

SCANS_DIR.mkdir(parents=True, exist_ok=True)
EXPORTS_DIR.mkdir(parents=True, exist_ok=True)

PORT = int(os.environ.get("SITESCAN_PORT", "9096"))
BUILD_TOKEN = uuid.uuid4().hex[:8].upper()

subscribers_lock = threading.Lock()
subscribers: list[queue.Queue] = []

state_lock = threading.Lock()
usb_state = {
    "connected": False,
    "deviceName": None,
    "udid": None,
    "usbmuxForwarded": False,
    "lastChecked": 0.0,
}


def broadcast_event(event_name: str, payload: dict):
    msg = f"event: {event_name}\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n".encode("utf-8")
    with subscribers_lock:
        dead = []
        for q in subscribers:
            try:
                q.put_nowait(msg)
            except Exception:
                dead.append(q)
        for q in dead:
            if q in subscribers:
                subscribers.remove(q)


def get_lan_ips():
    ips = []
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ips.append(s.getsockname()[0])
        s.close()
    except Exception:
        pass
    try:
        out = subprocess.check_output(["hostname", "-I"], text=True, timeout=2).strip().split()
        for ip in out:
            if ":" not in ip and not ip.startswith("127.") and ip not in ips:
                ips.append(ip)
    except Exception:
        pass
    return ips or ["127.0.0.1"]


def empty_site(site_id: str, name: str, with_dwg_template: bool = False):
    dwg = None
    if with_dwg_template and TEMPLATE_DWG_JSON.exists():
        try:
            dwg = json.loads(TEMPLATE_DWG_JSON.read_text("utf-8"))
        except Exception:
            dwg = None
    return {
        "id": site_id,
        "name": name,
        "createdAt": time.strftime("%Y-%m-%d %H:%M:%S"),
        "updatedAt": time.strftime("%Y-%m-%d %H:%M:%S"),
        "hasDwgUnderlay": dwg is not None,
        "dwgUnderlay": dwg,
        "anchors": [],
        "transform": {"dx": 0.0, "dz": 0.0, "cos": 1.0, "sin": 0.0, "scale": 1.0},
        "pose": {"x": 0.0, "y": 1.65, "z": 0.0, "yaw": 0.0, "tracking": "READY", "fps": 60},
        "zones": [{"id": "Z1", "name": "زون ۱ — اصلی", "color": "#22d3ee"}],
        "walls": [],
        "openings": [],
        "pins": [],
        "meshChunks": [],
        "coverageCells": {},
        "stats": {"areaSqm": 0.0, "wallMeters": 0.0, "chunks": 0, "photos": 0, "triangles": 0, "hdColored": False},
    }


def site_path(site_id: str) -> Path:
    safe = "".join(c for c in site_id if c.isalnum() or c in "-_")
    return SCANS_DIR / f"{safe}.json"


def site_photos_dir(site_id: str) -> Path:
    safe = "".join(c for c in site_id if c.isalnum() or c in "-_")
    d = SCANS_DIR / f"{safe}_photos"
    d.mkdir(parents=True, exist_ok=True)
    return d


def recompute_site_stats(site: dict):
    wlen = 0.0
    for w in site.get("walls", []):
        wlen += math.hypot(w["x2"] - w["x1"], w["z2"] - w["z1"])
    cells = len(site.get("coverageCells", {}))
    tris = 0
    has_color = False
    for ch in site.get("meshChunks", []):
        idxs = ch.get("indices", [])
        verts = ch.get("vertices", [])
        tris += (len(idxs) // 3) if idxs else (len(verts) // 9)
        if ch.get("colors"):
            has_color = True
    site["stats"] = {
        "areaSqm": round(cells * 0.64, 1),
        "wallMeters": round(wlen, 1),
        "chunks": len(site.get("meshChunks", [])),
        "triangles": tris,
        "hdColored": has_color,
        "photos": sum(1 for p in site.get("pins", []) if p.get("photo")),
        "wallsCount": len(site.get("walls", [])),
        "pinsCount": len(site.get("pins", [])),
    }
    site["updatedAt"] = time.strftime("%Y-%m-%d %H:%M:%S")


def apply_transform(site: dict, x: float, z: float):
    tr = site.get("transform", {})
    s = tr.get("scale", 1.0)
    c = tr.get("cos", 1.0)
    sn = tr.get("sin", 0.0)
    dx = tr.get("dx", 0.0)
    dz = tr.get("dz", 0.0)
    return (x * s * c - z * s * sn + dx, x * s * sn + z * s * c + dz)


def compute_two_point_transform(anchors: list):
    if len(anchors) < 2:
        if len(anchors) == 1:
            a = anchors[0]
            return {"dx": a["dst"][0] - a["src"][0], "dz": a["dst"][1] - a["src"][1], "cos": 1.0, "sin": 0.0, "scale": 1.0}
        return {"dx": 0.0, "dz": 0.0, "cos": 1.0, "sin": 0.0, "scale": 1.0}
    a1, a2 = anchors[0], anchors[1]
    sx1, sz1 = a1["src"]
    sx2, sz2 = a2["src"]
    dx1, dz1 = a1["dst"]
    dx2, dz2 = a2["dst"]
    v1x, v1z = sx2 - sx1, sz2 - sz1
    v2x, v2z = dx2 - dx1, dz2 - dz1
    l1, l2 = math.hypot(v1x, v1z), math.hypot(v2x, v2z)
    if l1 < 0.05 or l2 < 0.05:
        return {"dx": dx1 - sx1, "dz": dz1 - sz1, "cos": 1.0, "sin": 0.0, "scale": 1.0}
    ang = math.atan2(v2z, v2x) - math.atan2(v1z, v1x)
    c, sn = math.cos(ang), math.sin(ang)
    scale = max(0.95, min(1.05, l2 / l1))
    rx, rz = sx1 * scale * c - sz1 * scale * sn, sx1 * scale * sn + sz1 * scale * c
    return {"dx": dx1 - rx, "dz": dz1 - rz, "cos": c, "sin": sn, "scale": scale}


def load_or_create_default_site():
    existing = sorted(SCANS_DIR.glob("*.json"), key=lambda x: x.stat().st_mtime, reverse=True)
    if existing:
        try:
            data = json.loads(existing[0].read_text("utf-8"))
            recompute_site_stats(data)
            return data
        except Exception:
            pass
    site = empty_site("site-demo-g", "پروژه همکف G-1405 (آماده اسکن)", with_dwg_template=True)
    recompute_site_stats(site)
    site_path(site["id"]).write_text(json.dumps(site, ensure_ascii=False), "utf-8")
    return site


active_site = load_or_create_default_site()


def save_active_site():
    recompute_site_stats(active_site)
    site_path(active_site["id"]).write_text(json.dumps(active_site, ensure_ascii=False), "utf-8")


def list_all_sites():
    items = []
    for p in sorted(SCANS_DIR.glob("*.json"), key=lambda x: x.stat().st_mtime, reverse=True):
        try:
            d = json.loads(p.read_text("utf-8"))
            recompute_site_stats(d)
            items.append({
                "id": d["id"],
                "name": d["name"],
                "updatedAt": d.get("updatedAt", ""),
                "hasDwgUnderlay": d.get("hasDwgUnderlay", False),
                "stats": d.get("stats", {}),
            })
        except Exception:
            pass
    return items


def export_site_dxf(site: dict) -> Path:
    out_path = EXPORTS_DIR / f"{site['id']}_AsBuilt.dxf"
    if ezdxf is None:
        raise RuntimeError("ezdxf is not installed")
    doc = ezdxf.new("R2010")
    msp = doc.modelspace()
    for lname, col in [("ASBUILT_WALLS", 7), ("ASBUILT_DOORS", 3), ("ASBUILT_WINDOWS", 4), ("MEP_PANELS", 2), ("MEP_CCTV", 5), ("MEP_OTHER", 1)]:
        if lname not in doc.layers:
            doc.layers.add(lname, color=col)

    for w in site.get("walls", []):
        msp.add_line((w["x1"], -w["z1"]), (w["x2"], -w["z2"]), dxfattribs={"layer": "ASBUILT_WALLS"})
    for op in site.get("openings", []):
        lyr = "ASBUILT_DOORS" if op.get("kind") == "door" else "ASBUILT_WINDOWS"
        msp.add_line((op["x1"], -op["z1"]), (op["x2"], -op["z2"]), dxfattribs={"layer": lyr})
    for pin in site.get("pins", []):
        k = pin.get("kind", "note")
        lyr = "MEP_PANELS" if k == "panel" else ("MEP_CCTV" if k == "cctv" else "MEP_OTHER")
        x, y = pin["x"], -pin["z"]
        msp.add_circle((x, y), 0.35, dxfattribs={"layer": lyr})
        if k == "cctv":
            yaw = pin.get("yaw", 0.0)
            msp.add_line((x, y), (x + math.sin(yaw) * 2.5, y - math.cos(yaw) * 2.5), dxfattribs={"layer": lyr})
        msp.add_text(pin.get("label", k.upper()), height=0.28, dxfattribs={"layer": lyr}).set_placement((x + 0.45, y))
    doc.saveas(out_path)
    return out_path


def export_site_glb(site: dict) -> Path:
    """Exports scanned walls + full RGB vertex-colored LiDAR mesh chunks into GLB."""
    out_path = EXPORTS_DIR / f"{site['id']}_AsBuilt_Color.glb"
    positions = []
    colors = []
    indices = []
    v_offset = 0

    for ch in site.get("meshChunks", []):
        verts = ch.get("vertices", [])
        cols = ch.get("colors", [])
        idxs = ch.get("indices", [])
        n_v = len(verts) // 3
        if n_v >= 3 and len(idxs) >= 3:
            positions.extend(verts)
            if len(cols) == len(verts):
                colors.extend(cols)
            else:
                colors.extend([0.55, 0.72, 0.85] * n_v)
            indices.extend([i + v_offset for i in idxs])
            v_offset += n_v

    # If no dense mesh chunks exist, serialize detected walls
    if not positions:
        for w in site.get("walls", []):
            dx, dz = w["x2"] - w["x1"], w["z2"] - w["z1"]
            ln = math.hypot(dx, dz)
            if ln < 0.05:
                continue
            h, t = w.get("h", 2.9), w.get("t", 0.18)
            c, s = math.cos(-math.atan2(dz, dx)), math.sin(-math.atan2(dz, dx))
            cx, cy, cz = (w["x1"] + w["x2"]) / 2, h / 2, (w["z1"] + w["z2"]) / 2
            hx, hy, hz = ln / 2, h / 2, t / 2
            for vx, vy, vz in [(-hx,-hy,-hz),(hx,-hy,-hz),(hx,hy,-hz),(-hx,hy,-hz),(-hx,-hy,hz),(hx,-hy,hz),(hx,hy,hz),(-hx,hy,hz)]:
                positions.extend([vx * c - vz * s + cx, vy + cy, vx * s + vz * c + cz])
                colors.extend([0.85, 0.88, 0.92])
            for f in [0,2,1,0,3,2,4,5,6,4,6,7,0,4,7,0,7,3,1,2,6,1,6,5,3,7,6,3,6,2,0,1,5,0,5,4]:
                indices.append(f + v_offset)
            v_offset += 8

    if not positions:
        positions = [0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0]
        colors = [0.8, 0.8, 0.8] * 3
        indices = [0, 1, 2]

    pos_bytes = struct.pack(f"<{len(positions)}f", *positions)
    col_bytes = struct.pack(f"<{len(colors)}f", *colors)
    idx_bytes = struct.pack(f"<{len(indices)}I", *indices)
    bin_data = pos_bytes + col_bytes + idx_bytes
    while len(bin_data) % 4 != 0:
        bin_data += b"\x00"

    xs, ys, zs = positions[0::3], positions[1::3], positions[2::3]
    gltf = {
        "asset": {"version": "2.0", "generator": "SiteScan-3D V2 Color Studio"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0, "name": site["name"]}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0, "COLOR_0": 1}, "indices": 2, "material": 0}]}],
        "materials": [{"pbrMetallicRoughness": {"baseColorFactor": [1.0, 1.0, 1.0, 1.0], "metallicFactor": 0.05, "roughnessFactor": 0.72}, "doubleSided": True}],
        "buffers": [{"byteLength": len(bin_data)}],
        "bufferViews": [
            {"buffer": 0, "byteOffset": 0, "byteLength": len(pos_bytes), "target": 34962},
            {"buffer": 0, "byteOffset": len(pos_bytes), "byteLength": len(col_bytes), "target": 34962},
            {"buffer": 0, "byteOffset": len(pos_bytes) + len(col_bytes), "byteLength": len(idx_bytes), "target": 34963},
        ],
        "accessors": [
            {"bufferView": 0, "componentType": 5126, "count": len(positions) // 3, "type": "VEC3",
             "min": [min(xs), min(ys), min(zs)], "max": [max(xs), max(ys), max(zs)]},
            {"bufferView": 1, "componentType": 5126, "count": len(colors) // 3, "type": "VEC3"},
            {"bufferView": 2, "componentType": 5125, "count": len(indices), "type": "SCALAR"},
        ],
    }
    json_bytes = json.dumps(gltf, separators=(",", ":")).encode("utf-8")
    while len(json_bytes) % 4 != 0:
        json_bytes += b" "

    total_len = 12 + 8 + len(json_bytes) + 8 + len(bin_data)
    header = struct.pack("<III", 0x46546C67, 2, total_len)
    c0 = struct.pack("<II", len(json_bytes), 0x4E4F534A) + json_bytes
    c1 = struct.pack("<II", len(bin_data), 0x004E4942) + bin_data
    out_path.write_bytes(header + c0 + c1)
    return out_path


def usb_monitor_loop():
    while True:
        found, name, udid = False, None, None
        try:
            res = subprocess.run(["python3", "-m", "pymobiledevice3", "usbmux", "list"], capture_output=True, text=True, timeout=3)
            if res.returncode == 0 and res.stdout.strip().startswith("["):
                devs = json.loads(res.stdout)
                usb_devs = [d for d in devs if d.get("ConnectionType") == "USB"]
                if usb_devs:
                    found = True
                    udid = usb_devs[0].get("Identifier")
                    name = usb_devs[0].get("DeviceName") or "iPhone USB"
        except Exception:
            pass
        changed = (found != usb_state["connected"] or udid != usb_state["udid"])
        usb_state["connected"] = found
        usb_state["deviceName"] = name
        usb_state["udid"] = udid
        usb_state["lastChecked"] = time.time()
        if changed:
            broadcast_event("usb_status", usb_state)
        time.sleep(3.5)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format, *args):
        pass

    def send_json(self, obj: dict, status: int = 200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def read_json_body(self):
        ln = int(self.headers.get("Content-Length", "0"))
        if ln <= 0:
            return {}
        return json.loads(self.rfile.read(ln).decode("utf-8"))

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.end_headers()

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        p = parsed.path

        if p == "/api/qr":
            qs = urllib.parse.parse_qs(parsed.query)
            text = (qs.get("text") or [f"http://{get_lan_ips()[0]}:{PORT}"])[0]
            svg = qr_svg(text, box=7).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "image/svg+xml; charset=utf-8")
            self.send_header("Content-Length", str(len(svg)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(svg)
            return

        if p == "/api/events":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "keep-alive")
            self.send_header("Access-Control-Allow-Origin", "*")
            self.end_headers()
            q: queue.Queue = queue.Queue(maxsize=128)
            with subscribers_lock:
                subscribers.append(q)
            try:
                self.wfile.write(f"event: hello\ndata: {json.dumps({'siteId': active_site['id'], 'usb': usb_state})}\n\n".encode("utf-8"))
                self.wfile.flush()
                while True:
                    try:
                        self.wfile.write(q.get(timeout=12))
                        self.wfile.flush()
                    except queue.Empty:
                        self.wfile.write(b": ping\n\n")
                        self.wfile.flush()
            except Exception:
                pass
            finally:
                with subscribers_lock:
                    if q in subscribers:
                        subscribers.remove(q)
            return

        if p == "/api/info":
            ips = get_lan_ips()
            return self.send_json({
                "app": "SiteScan-3D V2 Color Studio",
                "port": PORT,
                "token": BUILD_TOKEN,
                "lanUrls": [f"http://{ip}:{PORT}" for ip in ips],
                "usb": usb_state,
                "activeSiteId": active_site["id"],
                "sites": list_all_sites(),
            })

        if p == "/api/site":
            with state_lock:
                return self.send_json(active_site)

        if p == "/api/sites":
            return self.send_json({"sites": list_all_sites(), "activeId": active_site["id"]})

        if p.startswith("/api/export/dxf"):
            try:
                with state_lock:
                    out = export_site_dxf(active_site)
                data = out.read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", "application/dxf")
                self.send_header("Content-Disposition", f'attachment; filename="{out.name}"')
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            except Exception as e:
                self.send_json({"error": str(e)}, 500)
            return

        if p.startswith("/api/export/glb"):
            try:
                with state_lock:
                    out = export_site_glb(active_site)
                data = out.read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", "model/gltf-binary")
                self.send_header("Content-Disposition", f'attachment; filename="{out.name}"')
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            except Exception as e:
                self.send_json({"error": str(e)}, 500)
            return

        if p.startswith("/photos/"):
            rel = p[len("/photos/"):].strip("/")
            parts = rel.split("/", 1)
            if len(parts) == 2:
                f = site_photos_dir(parts[0]) / Path(parts[1]).name
                if f.exists() and f.is_file():
                    data = f.read_bytes()
                    self.send_response(200)
                    self.send_header("Content-Type", mimetypes.guess_type(f.name)[0] or "image/jpeg")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    return

        rel_path = "index.html" if p == "/" else p.lstrip("/")
        target = (ROOT / rel_path).resolve() if rel_path.startswith("node_modules/") else (WEB_DIR / rel_path).resolve()
        if not str(target).startswith(str(ROOT.resolve())) or not target.exists() or not target.is_file():
            self.send_response(404)
            self.send_header("Content-Length", "9")
            self.end_headers()
            self.wfile.write(b"Not Found")
            return

        mime, _ = mimetypes.guess_type(target.name)
        if target.suffix == ".js":
            mime = "application/javascript; charset=utf-8"
        data = target.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", mime or "application/octet-stream")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        global active_site
        p = urllib.parse.urlparse(self.path).path
        try:
            body = self.read_json_body()
        except Exception as e:
            return self.send_json({"error": f"Invalid JSON: {e}"}, 400)

        if p == "/api/sites/create":
            name = (body.get("name") or "سایت جدید").strip()
            with_dwg = bool(body.get("withDwgUnderlay", False))
            sid = f"site-{int(time.time())}"
            with state_lock:
                active_site = empty_site(sid, name, with_dwg_template=with_dwg)
                save_active_site()
            broadcast_event("site_switched", active_site)
            return self.send_json({"ok": True, "siteId": sid})

        if p == "/api/sites/select":
            sid = body.get("id", "")
            sp = site_path(sid)
            if not sp.exists():
                return self.send_json({"error": "Site not found"}, 404)
            with state_lock:
                active_site = json.loads(sp.read_text("utf-8"))
                recompute_site_stats(active_site)
            broadcast_event("site_switched", active_site)
            return self.send_json({"ok": True, "siteId": sid})

        if p == "/api/scan/anchor":
            src, dst, reset = body.get("src"), body.get("dst"), bool(body.get("reset", False))
            with state_lock:
                if reset:
                    active_site["anchors"] = []
                if src and dst:
                    active_site["anchors"].append({"src": src, "dst": dst})
                    if len(active_site["anchors"]) > 2:
                        active_site["anchors"] = active_site["anchors"][-2:]
                active_site["transform"] = compute_two_point_transform(active_site["anchors"])
                save_active_site()
                payload = {"anchors": active_site["anchors"], "transform": active_site["transform"]}
            broadcast_event("anchor_updated", payload)
            return self.send_json({"ok": True, **payload})

        if p == "/api/scan/ingest":
            with state_lock:
                tr_pose = None
                if "pose" in body and body["pose"]:
                    po = body["pose"]
                    wx, wz = apply_transform(active_site, po.get("x", 0.0), po.get("z", 0.0))
                    yaw = po.get("yaw", 0.0) + math.atan2(active_site["transform"]["sin"], active_site["transform"]["cos"])
                    tr_pose = {
                        "x": wx, "y": po.get("y", 1.65), "z": wz, "yaw": yaw,
                        "tracking": po.get("tracking", "NORMAL"), "fps": po.get("fps", 60),
                    }
                    active_site["pose"] = tr_pose
                    gx, gz = int(round(wx / 0.8)), int(round(wz / 0.8))
                    for dx in (-1, 0, 1):
                        for dz in (-1, 0, 1):
                            k = f"{gx + dx},{gz + dz}"
                            active_site["coverageCells"][k] = active_site["coverageCells"].get(k, 0) + 1

                added_walls = []
                for w in body.get("walls") or []:
                    x1, z1 = apply_transform(active_site, w["x1"], w["z1"])
                    x2, z2 = apply_transform(active_site, w["x2"], w["z2"])
                    item = {
                        "id": w.get("id") or uuid.uuid4().hex[:8],
                        "x1": x1, "z1": z1, "x2": x2, "z2": z2,
                        "h": w.get("h", 2.9), "t": w.get("t", 0.18),
                        "zone": w.get("zone", "Z1"), "conf": w.get("conf", 0.95),
                    }
                    active_site["walls"] = [old for old in active_site["walls"] if old["id"] != item["id"]]
                    active_site["walls"].append(item)
                    added_walls.append(item)
                    steps = max(2, int(math.hypot(x2 - x1, z2 - z1) / 0.6))
                    for st in range(steps + 1):
                        t = st / steps
                        cx, cz = int(round((x1 + (x2 - x1) * t) / 0.8)), int(round((z1 + (z2 - z1) * t) / 0.8))
                        ck = f"{cx},{cz}"
                        active_site["coverageCells"][ck] = active_site["coverageCells"].get(ck, 0) + 1

                added_chunks = []
                for ch in body.get("meshChunks") or []:
                    raw_v = ch.get("vertices") or []
                    tr_v = []
                    for i in range(0, len(raw_v), 3):
                        vx, vz = apply_transform(active_site, raw_v[i], raw_v[i + 2])
                        tr_v.extend([vx, raw_v[i + 1], vz])
                        gx, gz = int(round(vx / 0.8)), int(round(vz / 0.8))
                        ck = f"{gx},{gz}"
                        active_site["coverageCells"][ck] = active_site["coverageCells"].get(ck, 0) + 1
                    item = {
                        "id": ch.get("id") or uuid.uuid4().hex[:8],
                        "vertices": tr_v,
                        "colors": ch.get("colors") or [],
                        "indices": ch.get("indices") or [],
                        "hd": bool(ch.get("hd", False)),
                        "color": ch.get("color", "#38bdf8"),
                    }
                    active_site["meshChunks"] = [old for old in active_site["meshChunks"] if old["id"] != item["id"]]
                    active_site["meshChunks"].append(item)
                    added_chunks.append(item)

                save_active_site()
                delta = {
                    "pose": tr_pose,
                    "walls": added_walls,
                    "meshChunks": added_chunks,
                    "coverageCount": len(active_site["coverageCells"]),
                    "stats": active_site["stats"],
                }
            broadcast_event("scan_delta", delta)
            return self.send_json({"ok": True, "stats": delta["stats"]})

        if p == "/api/scan/pin":
            with state_lock:
                wx, wz = apply_transform(active_site, body.get("x", 0.0), body.get("z", 0.0))
                yaw = body.get("yaw", 0.0) + math.atan2(active_site["transform"]["sin"], active_site["transform"]["cos"])
                photo_url = None
                b64 = body.get("photoBase64")
                if b64:
                    if "," in b64:
                        b64 = b64.split(",", 1)[1]
                    fname = f"pin_{int(time.time() * 1000)}_{uuid.uuid4().hex[:5]}.jpg"
                    fpath = site_photos_dir(active_site["id"]) / fname
                    fpath.write_bytes(base64.b64decode(b64))
                    photo_url = f"/photos/{active_site['id']}/{fname}"
                pin = {
                    "id": body.get("id") or uuid.uuid4().hex[:8],
                    "kind": body.get("kind", "panel"),
                    "label": body.get("label", "MP"),
                    "x": wx, "y": body.get("y", 1.5), "z": wz, "yaw": yaw,
                    "photo": photo_url,
                    "notes": body.get("notes", ""),
                    "zone": body.get("zone", "Z1"),
                    "ts": time.strftime("%H:%M:%S"),
                }
                active_site["pins"].append(pin)
                save_active_site()
                stats = active_site["stats"]
            broadcast_event("pin_added", {"pin": pin, "stats": stats})
            return self.send_json({"ok": True, "pin": pin})

        if p == "/api/scan/simulate":
            threading.Thread(target=run_live_simulation_demo, daemon=True).start()
            return self.send_json({"ok": True, "started": True})

        if p == "/api/scan/clear":
            with state_lock:
                active_site["walls"] = []
                active_site["openings"] = []
                active_site["pins"] = []
                active_site["meshChunks"] = []
                active_site["coverageCells"] = {}
                save_active_site()
                snapshot = dict(active_site)
            broadcast_event("site_switched", snapshot)
            return self.send_json({"ok": True})

        return self.send_json({"error": f"Unknown endpoint {p}"}, 404)


def run_live_simulation_demo():
    """Simulates a true-color furnished room + walls LiDAR HD walk-through."""
    # Generate a colorful furnished room floor, rug, sofa, wooden table, and electrical cabinet
    def colored_box_chunk(cid, cx, cy, cz, sx, sy, sz, rgb):
        hx, hy, hz = sx / 2, sy / 2, sz / 2
        pts = [(-hx,-hy,-hz),(hx,-hy,-hz),(hx,hy,-hz),(-hx,hy,-hz),(-hx,-hy,hz),(hx,-hy,hz),(hx,hy,hz),(-hx,hy,hz)]
        verts, cols = [], []
        for vx, vy, vz in pts:
            verts.extend([round(cx + vx, 3), round(cy + vy, 3), round(cz + vz, 3)])
            cols.extend(rgb)
        idxs = [0,2,1,0,3,2,4,5,6,4,6,7,0,4,7,0,7,3,1,2,6,1,6,5,3,7,6,3,6,2,0,1,5,0,5,4]
        return {"id": cid, "vertices": verts, "colors": cols, "indices": idxs, "hd": True}

    steps = [
        {
            "pose": {"x": -2.5, "y": 1.65, "z": 2.5, "yaw": 0.4, "tracking": "LiDAR RGB HD", "fps": 60},
            "walls": [{"id": "hd-w1", "x1": -4.0, "z1": -3.0, "x2": 4.0, "z2": -3.0, "h": 2.85},
                      {"id": "hd-w2", "x1": -4.0, "z1": -3.0, "x2": -4.0, "z2": 3.5, "h": 2.85}],
            "meshChunks": [
                colored_box_chunk("hd-floor", 0, 0.02, 0.25, 8.0, 0.04, 6.5, [0.82, 0.78, 0.72]),
                colored_box_chunk("hd-rug", -0.8, 0.05, 0.3, 3.6, 0.03, 2.5, [0.65, 0.22, 0.22]),
            ],
        },
        {
            "pose": {"x": 0.5, "y": 1.65, "z": 1.8, "yaw": -0.2, "tracking": "LiDAR RGB HD", "fps": 60},
            "walls": [{"id": "hd-w3", "x1": 4.0, "z1": -3.0, "x2": 4.0, "z2": 3.5, "h": 2.85}],
            "meshChunks": [
                colored_box_chunk("hd-sofa", -1.4, 0.42, -1.6, 2.6, 0.80, 0.95, [0.18, 0.34, 0.58]),
                colored_box_chunk("hd-table", -0.8, 0.38, 0.2, 1.3, 0.46, 0.75, [0.55, 0.34, 0.16]),
            ],
        },
        {
            "pose": {"x": 2.2, "y": 1.65, "z": -0.4, "yaw": -1.4, "tracking": "LiDAR RGB HD", "fps": 60},
            "walls": [{"id": "hd-w4", "x1": 4.0, "z1": 3.5, "x2": -4.0, "z2": 3.5, "h": 2.85}],
            "meshChunks": [
                colored_box_chunk("hd-cabinet", 2.9, 1.05, -1.2, 0.7, 2.0, 1.6, [0.24, 0.29, 0.36]),
                colored_box_chunk("hd-tv", -1.2, 1.45, 3.35, 1.7, 0.95, 0.08, [0.06, 0.08, 0.12]),
            ],
        },
    ]

    for st in steps:
        with state_lock:
            px, pz = st["pose"]["x"], st["pose"]["z"]
            active_site["pose"] = st["pose"]
            for dx in (-1, 0, 1):
                for dz in (-1, 0, 1):
                    ck = f"{int(round(px / 0.8)) + dx},{int(round(pz / 0.8)) + dz}"
                    active_site["coverageCells"][ck] = active_site["coverageCells"].get(ck, 0) + 1
            for w in st["walls"]:
                active_site["walls"] = [old for old in active_site["walls"] if old["id"] != w["id"]]
                active_site["walls"].append({**w, "t": 0.18, "zone": "Z1", "conf": 0.98})
            for ch in st["meshChunks"]:
                active_site["meshChunks"] = [old for old in active_site["meshChunks"] if old["id"] != ch["id"]]
                active_site["meshChunks"].append(ch)
            save_active_site()
            delta = {
                "pose": st["pose"], "walls": [{**w, "t": 0.18, "zone": "Z1", "conf": 0.98} for w in st["walls"]],
                "meshChunks": st["meshChunks"], "coverageCount": len(active_site["coverageCells"]), "stats": active_site["stats"],
            }
        broadcast_event("scan_delta", delta)
        time.sleep(0.55)


if __name__ == "__main__":
    threading.Thread(target=usb_monitor_loop, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    print(f"SiteScan-3D V2 Color Studio running at http://0.0.0.0:{PORT} (LAN: {', '.join(get_lan_ips())})", flush=True)
    srv.serve_forever()
