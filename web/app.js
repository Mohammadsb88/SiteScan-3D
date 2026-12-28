import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';

// ============================================================================
// 1. PROPEN-INSPIRED AMBIENT STAGE GLOW SHADER + LIQUID RIPPLE PHYSICS
// ============================================================================
const glowCanvas = document.getElementById('stage-glow');
const gCtx = glowCanvas.getContext('2d');
let mouseGlow = { x: 0.5, y: 0.35, tx: 0.5, ty: 0.35 };

function resizeGlow() {
  glowCanvas.width = Math.max(320, Math.floor(window.innerWidth * 0.5));
  glowCanvas.height = Math.max(240, Math.floor(window.innerHeight * 0.5));
}
resizeGlow();
window.addEventListener('pointermove', (e) => {
  mouseGlow.tx = e.clientX / window.innerWidth;
  mouseGlow.ty = e.clientY / window.innerHeight;
});

function renderStageGlow(t, scanning) {
  mouseGlow.x += (mouseGlow.tx - mouseGlow.x) * 0.06;
  mouseGlow.y += (mouseGlow.ty - mouseGlow.y) * 0.06;
  const w = glowCanvas.width, h = glowCanvas.height;
  gCtx.clearRect(0, 0, w, h);

  const c1x = w * (0.35 + 0.14 * Math.sin(t * 0.45));
  const c1y = h * (0.28 + 0.10 * Math.cos(t * 0.38));
  const g1 = gCtx.createRadialGradient(c1x, c1y, 10, c1x, c1y, w * 0.55);
  g1.addColorStop(0, scanning ? 'rgba(16, 185, 129, 0.24)' : 'rgba(56, 189, 248, 0.20)');
  g1.addColorStop(1, 'rgba(5, 8, 17, 0)');
  gCtx.fillStyle = g1; gCtx.fillRect(0, 0, w, h);

  const g2 = gCtx.createRadialGradient(w * mouseGlow.x, h * mouseGlow.y, 10, w * mouseGlow.x, h * mouseGlow.y, w * 0.42);
  g2.addColorStop(0, 'rgba(59, 130, 246, 0.16)');
  g2.addColorStop(1, 'rgba(5, 8, 17, 0)');
  gCtx.fillStyle = g2; gCtx.fillRect(0, 0, w, h);
}

// Liquid Ripple Effect on Buttons (Propen ink_sparkle feel)
document.addEventListener('pointerdown', (e) => {
  const host = e.target.closest('.ripple-host');
  if (!host) return;
  const r = host.getBoundingClientRect();
  const wave = document.createElement('span');
  wave.className = 'ripple-wave';
  const sz = Math.max(r.width, r.height);
  wave.style.width = wave.style.height = `${sz}px`;
  wave.style.left = `${e.clientX - r.left}px`;
  wave.style.top = `${e.clientY - r.top}px`;
  host.appendChild(wave);
  wave.addEventListener('animationend', () => wave.remove());
});

// Stretch Indicator for Bottom Dock
const dockIndicator = document.getElementById('dock-indicator');
function updateDockIndicator(btn) {
  if (!dockIndicator || !btn) return;
  dockIndicator.style.left = `${btn.offsetLeft}px`;
  dockIndicator.style.width = `${btn.offsetWidth}px`;
}

// ============================================================================
// 2. THREE.JS 3D LIVE SCAN VIEWPORT (DWG + LIVE WALLS + LIDAR MESH + COVERAGE)
// ============================================================================
const vp = document.getElementById('viewport-3d');
const scene = new THREE.Scene();
scene.background = new THREE.Color(0x050811);
scene.fog = new THREE.FogExp2(0x050811, 0.0028);

const camera = new THREE.PerspectiveCamera(46, window.innerWidth / window.innerHeight, 0.08, 320);
camera.position.set(22, 22, 32);

const renderer = new THREE.WebGLRenderer({ antialias: true, alpha: true, powerPreference: 'high-performance' });
renderer.setSize(window.innerWidth, window.innerHeight);
renderer.setPixelRatio(Math.min(window.devicePixelRatio, 2));
renderer.shadowMap.enabled = true;
renderer.shadowMap.type = THREE.PCFSoftShadowMap;
vp.appendChild(renderer.domElement);

const controls = new OrbitControls(camera, renderer.domElement);
controls.enableDamping = true;
controls.dampingFactor = 0.06;
controls.maxPolarAngle = Math.PI * 0.49;
controls.target.set(0, 1.0, 0);

const hemi = new THREE.HemisphereLight(0xf8fafc, 0x1e293b, 1.1);
scene.add(hemi);
const sun = new THREE.DirectionalLight(0xfff7ed, 2.2);
sun.position.set(26, 46, 28);
sun.castShadow = true;
sun.shadow.mapSize.set(2048, 2048);
scene.add(sun);

// Infinite subtle ground grid
const grid = new THREE.GridHelper(120, 60, 0x1e293b, 0x0f172a);
grid.position.y = 0.005;
scene.add(grid);

const groups = {
  dwg: new THREE.Group(),
  scanWalls: new THREE.Group(),
  mesh: new THREE.Group(),
  heat: new THREE.Group(),
  pins: new THREE.Group(),
  anchors: new THREE.Group(),
};
Object.values(groups).forEach((g) => scene.add(g));

// Animated Live iPhone Avatar + LiDAR Sweep Ring in 3D Scene
const scannerAvatar = new THREE.Group();
const phoneBody = new THREE.Mesh(
  new THREE.BoxGeometry(0.14, 0.24, 0.025),
  new THREE.MeshStandardMaterial({ color: 0x0f172a, emissive: 0x22d3ee, emissiveIntensity: 0.75 })
);
const coneMat = new THREE.MeshBasicMaterial({ color: 0x22d3ee, transparent: true, opacity: 0.16, side: THREE.DoubleSide, depthWrite: false });
const scanCone = new THREE.Mesh(new THREE.ConeGeometry(2.8, 4.6, 24, 1, true), coneMat);
scanCone.rotation.x = Math.PI / 2;
scanCone.position.z = 2.3;
const pulseRingMat = new THREE.MeshBasicMaterial({ color: 0x10b981, transparent: true, opacity: 0.7, side: THREE.DoubleSide });
const pulseRing = new THREE.Mesh(new THREE.RingGeometry(0.65, 0.85, 32), pulseRingMat);
pulseRing.rotation.x = -Math.PI / 2;
pulseRing.position.y = -1.5;
scannerAvatar.add(phoneBody, scanCone, pulseRing);
scannerAvatar.position.set(0, 1.65, 0);
scene.add(scannerAvatar);

// State
let activeSite = null;
let targetPose = new THREE.Vector3(0, 1.65, 0);
let targetYaw = 0;
let followPhone = false;
let diffMode = false;
let anchorMode = false;
let pendingDwgAnchor = null;
let dayTheme = false;
let camAnim = null;
let scanPulseTimer = 0;
const wallAnimations = []; // animate newly scanned walls rising up smoothly!

const mats = {
  dwgWall: new THREE.MeshStandardMaterial({ color: 0x475569, transparent: true, opacity: 0.42, roughness: 0.7 }),
  dwgPanel: new THREE.MeshStandardMaterial({ color: 0x3b82f6, emissive: 0x1d4ed8, emissiveIntensity: 0.35 }),
  scanWall: new THREE.MeshStandardMaterial({ color: 0xe2e8f0, roughness: 0.42, metalness: 0.12 }),
  diffWall: new THREE.MeshStandardMaterial({ color: 0xef4444, emissive: 0xdc2626, emissiveIntensity: 0.55 }),
  door: new THREE.MeshStandardMaterial({ color: 0xb45309, roughness: 0.5 }),
  lidarMesh: new THREE.MeshStandardMaterial({ color: 0x22d3ee, transparent: true, opacity: 0.36, wireframe: false, side: THREE.DoubleSide }),
  heatCell: new THREE.MeshBasicMaterial({ color: 0x10b981, transparent: true, opacity: 0.28, side: THREE.DoubleSide, depthWrite: false }),
};

function toast(msg) {
  const stack = document.getElementById('toast-stack');
  const el = document.createElement('div');
  el.className = 'toast-pill';
  el.textContent = msg;
  stack.appendChild(el);
  setTimeout(() => { el.style.opacity = '0'; setTimeout(() => el.remove(), 300); }, 3200);
}

function clearGroup(g) {
  while (g.children.length) g.remove(g.children[0]);
}

// ============================================================================
// 3. GEOMETRY BUILDERS (DWG UNDERLAY, ANIMATED SCAN WALLS, MESH, HEATMAP, PINS)
// ============================================================================
function renderDwgUnderlay(site) {
  clearGroup(groups.dwg);
  const dwg = site.dwgUnderlay;
  if (!dwg || !dwg.walls) return;
  const wallGeo = new THREE.BoxGeometry(1, 0.38, 0.12);
  const im = new THREE.InstancedMesh(wallGeo, mats.dwgWall, dwg.walls.length);
  const d = new THREE.Object3D();
  let idx = 0;
  for (const [x1, z1, x2, z2] of dwg.walls) {
    const ln = Math.hypot(x2 - x1, z2 - z1);
    if (ln < 0.05) continue;
    d.position.set((x1 + x2) / 2, 0.19, (z1 + z2) / 2);
    d.rotation.set(0, -Math.atan2(z2 - z1, x2 - x1), 0);
    d.scale.set(ln, 1, 1);
    d.updateMatrix();
    im.setMatrixAt(idx++, d.matrix);
  }
  im.count = idx;
  im.instanceMatrix.needsUpdate = true;
  groups.dwg.add(im);

  if (dwg.panels) {
    const pGeo = new THREE.BoxGeometry(0.65, 0.85, 0.25);
    const pIm = new THREE.InstancedMesh(pGeo, mats.dwgPanel, dwg.panels.length);
    dwg.panels.forEach((p, i) => {
      d.position.set(p.x, 0.45, p.z); d.rotation.set(0, 0, 0); d.scale.set(1, 1, 1); d.updateMatrix();
      pIm.setMatrixAt(i, d.matrix);
    });
    groups.dwg.add(pIm);
  }
}

function isNearDwgWall(w) {
  if (!activeSite?.dwgUnderlay?.walls?.length) return true;
  const mx = (w.x1 + w.x2) / 2, mz = (w.z1 + w.z2) / 2;
  for (const [ax, az, bx, bz] of activeSite.dwgUnderlay.walls) {
    const d = Math.hypot(mx - (ax + bx) / 2, mz - (az + bz) / 2);
    if (d < 1.35) return true;
  }
  return false;
}

function addOrUpdateWallMesh(w, animateRise = true) {
  const existing = groups.scanWalls.getObjectByName(`wall-${w.id}`);
  if (existing) groups.scanWalls.remove(existing);
  const dx = w.x2 - w.x1, dz = w.z2 - w.z1;
  const len = Math.hypot(dx, dz);
  if (len < 0.05) return;
  const h = w.h || 2.9;
  const t = w.t || 0.18;
  const mat = (diffMode && !isNearDwgWall(w)) ? mats.diffWall : mats.scanWall;
  const mesh = new THREE.Mesh(new THREE.BoxGeometry(len, h, t), mat);
  mesh.name = `wall-${w.id}`;
  mesh.position.set((w.x1 + w.x2) / 2, h / 2, (w.z1 + w.z2) / 2);
  mesh.rotation.y = -Math.atan2(dz, dx);
  mesh.castShadow = true;
  mesh.receiveShadow = true;

  const cap = new THREE.Mesh(
    new THREE.BoxGeometry(len + 0.02, 0.05, t + 0.02),
    new THREE.MeshBasicMaterial({ color: (diffMode && !isNearDwgWall(w)) ? 0xf87171 : 0x22d3ee })
  );
  cap.position.y = h / 2 + 0.025;
  mesh.add(cap);

  if (animateRise) {
    mesh.scale.y = 0.02;
    wallAnimations.push({ mesh, targetH: h, p: 0 });
  }
  groups.scanWalls.add(mesh);
}

function addMeshChunk(ch) {
  const existing = groups.mesh.getObjectByName(`chunk-${ch.id}`);
  if (existing) groups.mesh.remove(existing);
  if (!ch.vertices?.length) return;
  const geo = new THREE.BufferGeometry();
  geo.setAttribute('position', new THREE.Float32BufferAttribute(ch.vertices, 3));
  if (ch.indices?.length) geo.setIndex(ch.indices);
  geo.computeVertexNormals();
  const m = new THREE.Mesh(geo, mats.lidarMesh);
  m.name = `chunk-${ch.id}`;
  const wire = new THREE.LineSegments(new THREE.WireframeGeometry(geo), new THREE.LineBasicMaterial({ color: 0x38bdf8, transparent: true, opacity: 0.45 }));
  m.add(wire);
  groups.mesh.add(m);
}

function rebuildCoverageHeat(cells) {
  clearGroup(groups.heat);
  const keys = Object.keys(cells || {});
  if (!keys.length) return;
  const geo = new THREE.PlaneGeometry(0.76, 0.76);
  geo.rotateX(-Math.PI / 2);
  const im = new THREE.InstancedMesh(geo, mats.heatCell, keys.length);
  const d = new THREE.Object3D();
  keys.forEach((k, i) => {
    const [gx, gz] = k.split(',').map(Number);
    d.position.set(gx * 0.8, 0.025, gz * 0.8);
    d.updateMatrix();
    im.setMatrixAt(i, d.matrix);
  });
  im.instanceMatrix.needsUpdate = true;
  groups.heat.add(im);
}

function addPinObject(pin) {
  const existing = groups.pins.getObjectByName(`pin-${pin.id}`);
  if (existing) groups.pins.remove(existing);
  const g = new THREE.Group();
  g.name = `pin-${pin.id}`;
  g.position.set(pin.x, pin.y || 1.4, pin.z);

  const color = pin.kind === 'cctv' ? 0x06b6d4 : (pin.kind === 'panel' ? 0x10b981 : 0xf59e0b);
  const orb = new THREE.Mesh(
    new THREE.OctahedronGeometry(0.24, 1),
    new THREE.MeshStandardMaterial({ color, emissive: color, emissiveIntensity: 0.85 })
  );
  const stem = new THREE.Mesh(
    new THREE.CylinderGeometry(0.02, 0.02, Math.max(0.2, pin.y || 1.4), 8),
    new THREE.MeshBasicMaterial({ color })
  );
  stem.position.y = -(pin.y || 1.4) / 2;
  g.add(orb, stem);

  if (pin.kind === 'cctv') {
    const fov = new THREE.Mesh(
      new THREE.ConeGeometry(1.5, 4.2, 16, 1, true),
      new THREE.MeshBasicMaterial({ color: 0x06b6d4, transparent: true, opacity: 0.16, side: THREE.DoubleSide, depthWrite: false })
    );
    fov.rotation.x = Math.PI / 2;
    fov.rotation.order = 'YXZ';
    fov.rotation.y = pin.yaw || 0;
    fov.position.set(Math.sin(pin.yaw || 0) * 2.1, 0, Math.cos(pin.yaw || 0) * 2.1);
    g.add(fov);
  }
  groups.pins.add(g);
}

function getSiteBounds(site) {
  let minX = Infinity, maxX = -Infinity, minZ = Infinity, maxZ = -Infinity, minY = 0;
  const pushXZ = (x, z) => { minX = Math.min(minX, x); maxX = Math.max(maxX, x); minZ = Math.min(minZ, z); maxZ = Math.max(maxZ, z); };
  (site.walls || []).forEach((w) => { pushXZ(w.x1, w.z1); pushXZ(w.x2, w.z2); });
  (site.pins || []).forEach((p) => { pushXZ(p.x, p.z); if (typeof p.y === 'number') minY = Math.min(minY, p.y); });
  (site.meshChunks || []).forEach((c) => {
    const v = c.vertices || [];
    for (let i = 0; i < v.length; i += 3) { pushXZ(v[i], v[i + 2]); minY = Math.min(minY, v[i + 1]); }
  });
  if (!isFinite(minX) && site.dwgUnderlay?.walls?.length) {
    site.dwgUnderlay.walls.forEach(([x1, z1, x2, z2]) => { pushXZ(x1, z1); pushXZ(x2, z2); });
  }
  if (!isFinite(minX)) return { cx: 0, cz: 0, span: 14, floorLift: 0 };
  return {
    cx: (minX + maxX) / 2,
    cz: (minZ + maxZ) / 2,
    span: Math.max(8, maxX - minX, maxZ - minZ),
    floorLift: minY < -0.05 ? -minY : 0,
  };
}

function focusOnSite(site, topDown = false) {
  const b = getSiteBounds(site);
  const tgt = new THREE.Vector3(b.cx, 1.1, b.cz);
  const toPos = topDown
    ? new THREE.Vector3(b.cx, b.span * 1.45, b.cz + 0.01)
    : new THREE.Vector3(b.cx + b.span * 0.85, b.span * 0.72, b.cz + b.span * 0.95);
  camAnim = { fromPos: camera.position.clone(), toPos, fromTgt: controls.target.clone(), toTgt: tgt, t: 0 };
}

function rebuildAllSiteGeometry(site) {
  const b = getSiteBounds(site);
  groups.mesh.position.y = b.floorLift;
  groups.scanWalls.position.y = 0;
  groups.pins.position.y = b.floorLift;

  renderDwgUnderlay(site);
  clearGroup(groups.scanWalls);
  clearGroup(groups.mesh);
  clearGroup(groups.pins);
  (site.walls || []).forEach((w) => addOrUpdateWallMesh(w, false));
  (site.meshChunks || []).forEach(addMeshChunk);
  rebuildCoverageHeat(site.coverageCells);
  (site.pins || []).forEach(addPinObject);
  refreshUIStats(site);
  refreshPinsFeed(site);
}

// ============================================================================
// 4. UI UPDATES, RADAR, SEARCH/MODALS, QR MATRIX
// ============================================================================
function refreshUIStats(site) {
  const st = site.stats || {};
  document.getElementById('stat-area').textContent = `${(st.areaSqm || 0).toFixed(1)} m²`;
  document.getElementById('stat-walls').textContent = `${(st.wallMeters || 0).toFixed(1)} m`;
  document.getElementById('stat-pins').textContent = `${st.pinsCount || 0} (${st.photos || 0} عکس)`;
  document.getElementById('stat-chunks').textContent = `${st.chunks || 0}`;
  const po = site.pose || { x: 0, z: 0, tracking: 'READY' };
  document.getElementById('pose-readout').textContent = `${(po.x || 0).toFixed(1)}, ${(po.z || 0).toFixed(1)} m`;
  const chip = document.getElementById('tracking-chip');
  chip.textContent = po.tracking || 'READY';
  chip.classList.toggle('locked', (po.tracking || '').includes('LOCK') || (po.tracking || '').includes('NORMAL'));
}

function refreshPinsFeed(site) {
  const feed = document.getElementById('pins-feed');
  const pins = site.pins || [];
  if (!pins.length) {
    feed.innerHTML = `<div class="empty-hint">هنوز پین یا عکسی از آیفون دریافت نشده است.<br/>برای تست فوری انیمیشن و جریان داده، دکمه <b>⚡ شبیه‌سازی زنده</b> را بزنید یا آیفون ۱۸ پرو را وصل کنید.</div>`;
    return;
  }
  feed.innerHTML = [...pins].reverse().map((p) => `
    <div class="pin-item" data-pin="${p.id}">
      <div>
        <strong>${p.label}</strong>
        <small>${p.notes || `مختصات (${p.x.toFixed(1)}, ${p.z.toFixed(1)})`} • ${p.ts || ''}</small>
      </div>
      <span class="pin-tag">${p.photo ? '📷 48MP' : p.kind.toUpperCase()}</span>
    </div>
  `).join('');

  feed.querySelectorAll('.pin-item').forEach((row) => {
    row.addEventListener('click', () => {
      const p = pins.find((x) => x.id === row.dataset.pin);
      if (!p) return;
      const tgt = new THREE.Vector3(p.x, (p.y || 1.3) + groups.pins.position.y, p.z);
      camAnim = { fromPos: camera.position.clone(), toPos: tgt.clone().add(new THREE.Vector3(3.2, 2.4, 3.6)), fromTgt: controls.target.clone(), toTgt: tgt, t: 0 };
      const card = document.getElementById('photo-preview');
      if (p.photo) {
        document.getElementById('photo-img').src = p.photo;
        document.getElementById('photo-title').textContent = p.label;
        document.getElementById('photo-meta').textContent = p.ts || '';
        card.classList.remove('hidden');
      } else {
        card.classList.add('hidden');
      }
    });
  });
}

// Mini-Map Coverage Radar
const radarCanvas = document.getElementById('radar-canvas');
const rCtx = radarCanvas.getContext('2d');
function drawRadar() {
  if (!activeSite) return;
  const w = radarCanvas.width, h = radarCanvas.height;
  rCtx.fillStyle = '#04070e'; rCtx.fillRect(0, 0, w, h);
  const maxSpan = Math.max(18, getSiteBounds(activeSite).span * 1.45);
  const cx = getSiteBounds(activeSite).cx, cz = getSiteBounds(activeSite).cz;
  const map = (x, z) => [((x - cx) / maxSpan + 0.5) * w, ((z - cz) / maxSpan + 0.5) * h];

  if (activeSite.dwgUnderlay?.walls) {
    rCtx.strokeStyle = 'rgba(148, 163, 184, 0.35)'; rCtx.lineWidth = 1; rCtx.beginPath();
    for (const [x1, z1, x2, z2] of activeSite.dwgUnderlay.walls) {
      const [u1, v1] = map(x1, z1), [u2, v2] = map(x2, z2);
      rCtx.moveTo(u1, v1); rCtx.lineTo(u2, v2);
    }
    rCtx.stroke();
  }

  rCtx.fillStyle = 'rgba(16, 185, 129, 0.45)';
  for (const k of Object.keys(activeSite.coverageCells || {})) {
    const [gx, gz] = k.split(',').map(Number);
    const [u, v] = map(gx * 0.8, gz * 0.8);
    rCtx.fillRect(u - 2, v - 2, 4, 4);
  }

  rCtx.strokeStyle = '#22d3ee'; rCtx.lineWidth = 2; rCtx.beginPath();
  for (const wl of (activeSite.walls || [])) {
    const [u1, v1] = map(wl.x1, wl.z1), [u2, v2] = map(wl.x2, wl.z2);
    rCtx.moveTo(u1, v1); rCtx.lineTo(u2, v2);
  }
  rCtx.stroke();

  const [pu, pv] = map(scannerAvatar.position.x, scannerAvatar.position.z);
  rCtx.save(); rCtx.translate(pu, pv); rCtx.rotate(targetYaw);
  rCtx.fillStyle = '#f59e0b';
  rCtx.beginPath(); rCtx.moveTo(0, 7); rCtx.lineTo(-4, -5); rCtx.lineTo(4, -5); rCtx.closePath(); rCtx.fill();
  rCtx.restore();
}

// ============================================================================
// 5. LIVE SSE STREAM + API BOOTSTRAP + BUTTON ACTIONS
// ============================================================================
async function loadSiteAndSitesList() {
  const [infoRes, siteRes] = await Promise.all([fetch('/api/info'), fetch('/api/site')]);
  const info = await infoRes.json();
  activeSite = await siteRes.json();

  const sel = document.getElementById('site-select');
  sel.innerHTML = info.sites.map((s) => `<option value="${s.id}" ${s.id === activeSite.id ? 'selected' : ''}>${s.name}</option>`).join('');
  document.getElementById('lan-urls').innerHTML = info.lanUrls.join('<br/>');
  updateUsbBanner(info.usb);
  drawQrPattern(info.lanUrls[0] || 'http://127.0.0.1:9096');
  rebuildAllSiteGeometry(activeSite);
  focusOnSite(activeSite, false);
}

function updateUsbBanner(usb) {
  const badge = document.getElementById('usb-badge');
  const modalSt = document.getElementById('usb-modal-status');
  if (usb?.connected) {
    badge.textContent = `USB: ${usb.deviceName || 'iPhone'}`;
    modalSt.textContent = `وضعیت کابل USB: ✅ متصل (${usb.deviceName})`;
  } else {
    badge.textContent = 'USB: STANDBY';
    modalSt.textContent = 'وضعیت کابل USB: در انتظار اتصال آیفون با کابل...';
  }
}

function connectEventStream() {
  const es = new EventSource('/api/events');
  es.addEventListener('hello', (e) => {
    const d = JSON.parse(e.data);
    updateUsbBanner(d.usb);
  });
  es.addEventListener('usb_status', (e) => updateUsbBanner(JSON.parse(e.data)));
  es.addEventListener('site_switched', (e) => {
    activeSite = JSON.parse(e.data);
    rebuildAllSiteGeometry(activeSite);
    focusOnSite(activeSite, false);
    toast(`سایت فعال تغییر کرد: ${activeSite.name}`);
  });
  es.addEventListener('scan_delta', (e) => {
    const d = JSON.parse(e.data);
    if (!activeSite) return;
    scanPulseTimer = 1.8;
    document.getElementById('conn-capsule').classList.add('live');
    document.getElementById('conn-title').textContent = 'در حال دریافت اسکن زنده';
    document.getElementById('conn-sub').textContent = `LiDAR Stream • ${d.stats.areaSqm} m²`;
    document.getElementById('live-orb').classList.add('scanning');

    if (d.pose) {
      targetPose.set(d.pose.x, d.pose.y || 1.65, d.pose.z);
      targetYaw = d.pose.yaw || 0;
      activeSite.pose = d.pose;
    }
    (d.walls || []).forEach((w) => {
      activeSite.walls = activeSite.walls.filter((o) => o.id !== w.id);
      activeSite.walls.push(w);
      addOrUpdateWallMesh(w, true);
    });
    (d.meshChunks || []).forEach((c) => {
      activeSite.meshChunks = activeSite.meshChunks.filter((o) => o.id !== c.id);
      activeSite.meshChunks.push(c);
      addMeshChunk(c);
    });
    activeSite.stats = d.stats;
    // Update local coverage grid visual smoothly
    if (d.pose) {
      const gx = Math.round(d.pose.x / 0.8), gz = Math.round(d.pose.z / 0.8);
      for (let dx = -1; dx <= 1; dx++) for (let dz = -1; dz <= 1; dz++) activeSite.coverageCells[`${gx + dx},${gz + dz}`] = 1;
      rebuildCoverageHeat(activeSite.coverageCells);
    }
    refreshUIStats(activeSite);
  });
  es.addEventListener('pin_added', (e) => {
    const d = JSON.parse(e.data);
    activeSite.pins.push(d.pin);
    activeSite.stats = d.stats;
    addPinObject(d.pin);
    refreshPinsFeed(activeSite);
    refreshUIStats(activeSite);
    toast(`📍 پین جدید ثبت شد: ${d.pin.label}`);
  });
}

// Crisp deterministic visual QR-style finder box for pairing URL string clarity
function drawQrPattern(url) {
  const c = document.getElementById('qr-canvas');
  if (!c) return;
  const ctx = c.getContext('2d');
  ctx.fillStyle = '#fff'; ctx.fillRect(0, 0, c.width, c.height);
  ctx.fillStyle = '#0f172a';
  const n = 21, cell = Math.floor(c.width / n);
  const drawFinder = (ox, oy) => {
    ctx.fillRect(ox * cell, oy * cell, 7 * cell, 7 * cell);
    ctx.fillStyle = '#fff'; ctx.fillRect((ox + 1) * cell, (oy + 1) * cell, 5 * cell, 5 * cell);
    ctx.fillStyle = '#0f172a'; ctx.fillRect((ox + 2) * cell, (oy + 2) * cell, 3 * cell, 3 * cell);
  };
  drawFinder(0, 0); drawFinder(n - 7, 0); drawFinder(0, n - 7);
  let seed = 0; for (const ch of url) seed = (seed * 31 + ch.charCodeAt(0)) & 0x7fffffff;
  for (let y = 0; y < n; y++) {
    for (let x = 0; x < n; x++) {
      if ((x < 8 && y < 8) || (x > n - 9 && y < 8) || (x < 8 && y > n - 9)) continue;
      seed = (seed * 1664525 + 1013904223) >>> 0;
      if (seed & 0x40000000) ctx.fillRect(x * cell, y * cell, cell, cell);
    }
  }
}

// Button Bindings
document.getElementById('site-select').addEventListener('change', async (e) => {
  await fetch('/api/sites/select', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ id: e.target.value }) });
});
document.getElementById('btn-sim-scan').addEventListener('click', async () => {
  toast('🚀 شبیه‌ساز اسکن زنده LiDAR آیفون ۱۸ پرو فعال شد...');
  await fetch('/api/scan/simulate', { method: 'POST', body: '{}' });
});
document.getElementById('btn-follow-cam').addEventListener('click', (e) => {
  followPhone = !followPhone; e.currentTarget.classList.toggle('active', followPhone);
});
document.getElementById('btn-diff-mode').addEventListener('click', (e) => {
  diffMode = !diffMode; e.currentTarget.classList.toggle('active', diffMode);
  if (activeSite) rebuildAllSiteGeometry(activeSite);
  toast(diffMode ? 'حالت تشخیص مغایرت با DWG فعال شد (قرمز = خارج از نقشه)' : 'حالت عادی نمایش دیوارها');
});
document.getElementById('btn-anchor-mode').addEventListener('click', (e) => {
  anchorMode = !anchorMode; e.currentTarget.classList.toggle('active', anchorMode);
  pendingDwgAnchor = null;
  toast(anchorMode ? 'روی دو ستون یا کنج نقشه DWG کلیک کنید تا مختصات اسکن قفل شود.' : 'حالت قفل ۲ نقطه‌ای بسته شد.');
});

document.getElementById('btn-export-dxf').addEventListener('click', () => { window.location.href = '/api/export/dxf'; });
document.getElementById('btn-export-glb').addEventListener('click', () => { window.location.href = '/api/export/glb'; });
document.getElementById('btn-clear-scan').addEventListener('click', async () => {
  await fetch('/api/scan/clear', { method: 'POST', body: '{}' });
  toast('اسکن فعلی پاک‌سازی شد.');
});

// Modals
document.getElementById('btn-new-site').addEventListener('click', () => document.getElementById('new-site-modal').classList.remove('hidden'));
document.getElementById('close-new-site').addEventListener('click', () => document.getElementById('new-site-modal').classList.add('hidden'));
document.getElementById('confirm-new-site').addEventListener('click', async () => {
  const name = document.getElementById('new-site-name').value.trim() || 'سایت جدید';
  const withDwgUnderlay = document.getElementById('new-site-dwg').checked;
  await fetch('/api/sites/create', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ name, withDwgUnderlay }) });
  document.getElementById('new-site-modal').classList.add('hidden');
  loadSiteAndSitesList();
});

document.getElementById('btn-connect-modal').addEventListener('click', () => document.getElementById('connect-modal').classList.remove('hidden'));
document.getElementById('close-connect').addEventListener('click', () => document.getElementById('connect-modal').classList.add('hidden'));
document.getElementById('btn-copy-ios-hint').addEventListener('click', () => {
  toast('فولدر پروژه آیفون در ~/projects/sitescan-3d/ios-app آماده بیلد است!');
});

// Layers
const layerMap = { 'lyr-dwg': 'dwg', 'lyr-scan-walls': 'scanWalls', 'lyr-mesh': 'mesh', 'lyr-heat': 'heat', 'lyr-pins': 'pins' };
Object.entries(layerMap).forEach(([id, key]) => {
  document.getElementById(id).addEventListener('change', (e) => { groups[key].visible = e.target.checked; });
});

// Bottom Dock Presets + Stretch Indicator
const CAM_VIEWS = {
  iso: { pos: [22, 22, 32], tgt: [0, 1, 0] },
  top: { pos: [0, 48, 0.01], tgt: [0, 0, 0] },
  walk: { pos: [-8, 2.2, 6.2], tgt: [8, 1.5, 5.2] },
};
document.querySelectorAll('.dock-btn[data-cam]').forEach((btn) => {
  btn.addEventListener('click', () => {
    document.querySelectorAll('.dock-btn[data-cam]').forEach((b) => b.classList.remove('active'));
    btn.classList.add('active');
    updateDockIndicator(btn);
    followPhone = false; document.getElementById('btn-follow-cam').classList.remove('active');
    if (btn.dataset.cam === 'fit' && activeSite) { focusOnSite(activeSite, false); return; }
    if (btn.dataset.cam === 'top' && activeSite) { focusOnSite(activeSite, true); return; }
    const v = CAM_VIEWS[btn.dataset.cam];
    if (v) camAnim = { fromPos: camera.position.clone(), toPos: new THREE.Vector3(...v.pos), fromTgt: controls.target.clone(), toTgt: new THREE.Vector3(...v.tgt), t: 0 };
  });
});
document.getElementById('btn-theme').addEventListener('click', () => {
  dayTheme = !dayTheme;
  scene.background.setHex(dayTheme ? 0xdbeafe : 0x050811);
  scene.fog.color.setHex(dayTheme ? 0xdbeafe : 0x050811);
});

// Raycast 2-Point Anchor Lock on DWG / Floor Plane
const raycaster = new THREE.Raycaster();
const ptr = new THREE.Vector2();
let downXY = { x: 0, y: 0 };
renderer.domElement.addEventListener('pointerdown', (e) => { downXY = { x: e.clientX, y: e.clientY }; });
renderer.domElement.addEventListener('pointerup', async (e) => {
  if (!anchorMode || Math.hypot(e.clientX - downXY.x, e.clientY - downXY.y) > 6) return;
  ptr.x = (e.clientX / window.innerWidth) * 2 - 1;
  ptr.y = -(e.clientY / window.innerHeight) * 2 + 1;
  raycaster.setFromCamera(ptr, camera);

  const groundPlane = new THREE.Plane(new THREE.Vector3(0, 1, 0), 0);
  const hitPt = new THREE.Vector3();
  if (!raycaster.ray.intersectPlane(groundPlane, hitPt)) return;

  const pose = activeSite?.pose || { x: 0, z: 0 };
  const idx = (activeSite?.anchors?.length || 0) + 1;
  const marker = new THREE.Mesh(
    new THREE.RingGeometry(0.28, 0.42, 24),
    new THREE.MeshBasicMaterial({ color: 0xf59e0b, side: THREE.DoubleSide })
  );
  marker.rotation.x = -Math.PI / 2;
  marker.position.set(hitPt.x, 0.05, hitPt.z);
  groups.anchors.add(marker);

  const res = await fetch('/api/scan/anchor', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ src: [pose.x || 0, pose.z || 0], dst: [hitPt.x, hitPt.z], reset: idx > 2 }),
  });
  const data = await res.json();
  if (activeSite) activeSite.anchors = data.anchors;
  toast(`📍 نقطه لنگر ${Math.min(2, idx)} روی مختصات (${hitPt.x.toFixed(1)}, ${hitPt.z.toFixed(1)}) قفل شد`);
  if ((data.anchors?.length || 0) >= 2) {
    anchorMode = false;
    document.getElementById('btn-anchor-mode').classList.remove('active');
    toast('✅ کالیبراسیون ۲ نقطه‌ای نقشه با موفقیت کامل شد!');
  }
});

// ============================================================================
// 6. SMOOTH ANIMATION LOOP
// ============================================================================
const clock = new THREE.Clock();
let elapsed = 0;

function animate() {
  requestAnimationFrame(animate);
  const dt = Math.min(clock.getDelta(), 0.05);
  elapsed += dt;

  renderStageGlow(elapsed, scanPulseTimer > 0);
  if (scanPulseTimer > 0) {
    scanPulseTimer = Math.max(0, scanPulseTimer - dt);
    if (scanPulseTimer === 0) document.getElementById('live-orb').classList.remove('scanning');
  }

  // Smooth spring rise on newly scanned walls
  for (let i = wallAnimations.length - 1; i >= 0; i--) {
    const wa = wallAnimations[i];
    wa.p = Math.min(1, wa.p + dt * 2.8);
    const spring = 1 - Math.pow(1 - wa.p, 3);
    wa.mesh.scale.y = Math.max(0.02, spring);
    wa.mesh.position.y = (wa.targetH * wa.mesh.scale.y) / 2;
    if (wa.p >= 1) wallAnimations.splice(i, 1);
  }

  // Smooth phone avatar interpolation + LiDAR radar wave
  scannerAvatar.position.lerp(targetPose, Math.min(1, dt * 8));
  scannerAvatar.rotation.y += (targetYaw - scannerAvatar.rotation.y) * Math.min(1, dt * 8);
  const pulse = (elapsed * 1.1) % 1;
  pulseRing.scale.setScalar(0.6 + pulse * 3.0);
  pulseRingMat.opacity = (1 - pulse) * 0.65;

  if (followPhone) {
    const back = new THREE.Vector3(-Math.sin(scannerAvatar.rotation.y) * 6.5, 4.2, -Math.cos(scannerAvatar.rotation.y) * 6.5);
    camera.position.lerp(scannerAvatar.position.clone().add(back), Math.min(1, dt * 5));
    controls.target.lerp(scannerAvatar.position, Math.min(1, dt * 6));
  } else if (camAnim) {
    camAnim.t = Math.min(1, camAnim.t + dt * 2.2);
    const ease = 1 - Math.pow(1 - camAnim.t, 3);
    camera.position.lerpVectors(camAnim.fromPos, camAnim.toPos, ease);
    controls.target.lerpVectors(camAnim.fromTgt, camAnim.toTgt, ease);
    if (camAnim.t >= 1) camAnim = null;
  }

  controls.update();
  drawRadar();
  renderer.render(scene, camera);
}

window.addEventListener('resize', () => {
  resizeGlow();
  camera.aspect = window.innerWidth / window.innerHeight;
  camera.updateProjectionMatrix();
  renderer.setSize(window.innerWidth, window.innerHeight);
  const activeDock = document.querySelector('.dock-btn.active');
  if (activeDock) updateDockIndicator(activeDock);
});

loadSiteAndSitesList().then(() => {
  connectEventStream();
  const activeDock = document.querySelector('.dock-btn.active');
  if (activeDock) setTimeout(() => updateDockIndicator(activeDock), 80);
  animate();
});
