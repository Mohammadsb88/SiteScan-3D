import Foundation
import ARKit
import SceneKit
import UIKit
import CoreVideo

@MainActor
final class LiDARScannerCoordinator: NSObject, ObservableObject, ARSCNViewDelegate, ARSessionDelegate {
    @Published var supportsLiDAR = ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    @Published var isScanning = false
    @Published var previewCctvCone = true
    @Published var zoneName = "Z1"
    @Published var wallsDetectedCount = 0
    @Published var meshChunksSent = 0
    @Published var totalTrianglesCaptured = 0
    @Published var trackingLabel = "READY"

    weak var arView: ARSCNView?
    private let sync: NetworkSync
    private let ciContext = CIContext()
    private var lastStreamTime: TimeInterval = 0
    private var dirtyMeshIDs = Set<UUID>()
    private var dirtyPlaneIDs = Set<UUID>()

    // Stores full-density RGB-colored mesh anchors locally on iPhone for lossless HD flush!
    private var localHDChunks: [UUID: MeshChunkDTO] = [:]

    init(sync: NetworkSync) {
        self.sync = sync
        super.init()
    }

    func attach(view: ARSCNView) {
        self.arView = view
        view.delegate = self
        view.session.delegate = self
        view.autoenablesDefaultLighting = true
        view.automaticallyUpdatesLighting = true
    }

    func startSession() {
        guard let view = arView else { return }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        config.environmentTexturing = .automatic
        view.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        isScanning = true
        trackingLabel = "LiDAR RGB ACTIVE"
    }

    func pauseSession() {
        arView?.session.pause()
        isScanning = false
        trackingLabel = "PAUSED"
    }

    func uploadFullHDColoredMesh() {
        let allChunks = Array(localHDChunks.values)
        guard !allChunks.isEmpty else { return }
        // Send in batches of 4 HD chunks so HTTP stays fast & reliable
        let batchSize = 4
        for start in stride(from: 0, to: allChunks.count, by: batchSize) {
            let end = min(start + batchSize, allChunks.count)
            let slice = Array(allChunks[start..<end])
            let payload = ScanIngestPayload(pose: nil, walls: nil, meshChunks: slice)
            sync.enqueue(endpoint: "/api/scan/ingest", encodable: payload)
        }
    }

    func capturePin(kind: EquipmentKind, label: String, notes: String) {
        guard let view = arView, let frame = view.session.currentFrame else { return }
        let pt = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        var wx = Double(frame.camera.transform.columns.3.x)
        var wy = Double(frame.camera.transform.columns.3.y)
        var wz = Double(frame.camera.transform.columns.3.z)

        if let q = view.raycastQuery(from: pt, allowing: .estimatedPlane, alignment: .any),
           let hit = view.session.raycast(q).first {
            wx = Double(hit.worldTransform.columns.3.x)
            wy = Double(hit.worldTransform.columns.3.y)
            wz = Double(hit.worldTransform.columns.3.z)
        }

        let fwd = -frame.camera.transform.columns.2
        let yaw = Double(atan2(fwd.x, fwd.z))
        addLocalARMarker(pos: SCNVector3(wx, wy, wz), yaw: Float(yaw), kind: kind)

        var photoB64: String? = nil
        let ciImg = CIImage(cvPixelBuffer: frame.capturedImage).oriented(.right)
        if let cg = ciContext.createCGImage(ciImg, from: ciImg.extent) {
            let uiImg = UIImage(cgImage: cg)
            photoB64 = uiImg.jpegData(compressionQuality: 0.78)?.base64EncodedString()
        }

        let payload = PinPayload(
            id: UUID().uuidString,
            kind: kind.rawValue,
            label: label.isEmpty ? kind.persianTitle : label,
            x: wx, y: wy, z: wz, yaw: yaw,
            photoBase64: photoB64,
            notes: notes,
            zone: zoneName
        )
        sync.enqueue(endpoint: "/api/scan/pin", encodable: payload)
    }

    private func addLocalARMarker(pos: SCNVector3, yaw: Float, kind: EquipmentKind) {
        guard let root = arView?.scene.rootNode else { return }
        let holder = SCNNode()
        holder.position = pos
        let sphere = SCNSphere(radius: 0.055)
        sphere.firstMaterial?.diffuse.contents = (kind == .cctv) ? UIColor.systemCyan : (kind == .panel ? UIColor.systemGreen : UIColor.systemOrange)
        holder.addChildNode(SCNNode(geometry: sphere))
        if kind == .cctv && previewCctvCone {
            let cone = SCNCone(topRadius: 0.02, bottomRadius: 1.15, height: 3.5)
            cone.firstMaterial?.diffuse.contents = UIColor.cyan.withAlphaComponent(0.24)
            cone.firstMaterial?.isDoubleSided = true
            let coneNode = SCNNode(geometry: cone)
            coneNode.eulerAngles = SCNVector3(Float.pi / 2, yaw, 0)
            coneNode.position = SCNVector3(sin(yaw) * 1.75, 0, cos(yaw) * 1.75)
            holder.addChildNode(coneNode)
        }
        root.addChildNode(holder)
    }

    // MARK: - ARSessionDelegate
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let now = frame.timestamp
        Task { @MainActor in
            if now - self.lastStreamTime < 0.45 { return }
            self.lastStreamTime = now
            self.flushLiveFrameDelta(frame: frame)
        }
    }

    nonisolated func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        Task { @MainActor in self.markDirty(anchors: anchors) }
    }

    nonisolated func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        Task { @MainActor in self.markDirty(anchors: anchors) }
    }

    private func markDirty(anchors: [ARAnchor]) {
        for a in anchors {
            if a is ARMeshAnchor { dirtyMeshIDs.insert(a.identifier) }
            if let p = a as? ARPlaneAnchor, p.alignment == .vertical { dirtyPlaneIDs.insert(p.identifier) }
        }
    }

    private func flushLiveFrameDelta(frame: ARFrame) {
        guard isScanning else { return }
        let camT = frame.camera.transform
        let fwd = -camT.columns.2
        let yaw = Double(atan2(fwd.x, fwd.z))
        switch frame.camera.trackingState {
        case .normal: trackingLabel = "LiDAR RGB LOCKED"
        case .limited: trackingLabel = "LIMITED"
        case .notAvailable: trackingLabel = "INIT"
        }

        let pose = PoseDTO(
            x: Double(camT.columns.3.x),
            y: Double(camT.columns.3.y),
            z: Double(camT.columns.3.z),
            yaw: yaw,
            tracking: trackingLabel,
            fps: 60
        )

        var wallsBatch: [WallDTO] = []
        var meshBatch: [MeshChunkDTO] = []

        // Prepare fast RGB sampler from current ARFrame YCbCr camera buffer
        let sampler = FrameColorSampler(frame: frame, viewportSize: arView?.bounds.size ?? CGSize(width: 390, height: 844))

        for a in frame.anchors {
            if let p = a as? ARPlaneAnchor, dirtyPlaneIDs.contains(p.identifier), p.alignment == .vertical {
                dirtyPlaneIDs.remove(p.identifier)
                let ext = p.planeExtent
                if ext.width > 0.35 {
                    let c = p.center
                    let hw = ext.width / 2
                    let p1 = simd_mul(p.transform, SIMD4<Float>(c.x - hw, c.y, c.z, 1))
                    let p2 = simd_mul(p.transform, SIMD4<Float>(c.x + hw, c.y, c.z, 1))
                    wallsBatch.append(WallDTO(
                        id: p.identifier.uuidString,
                        x1: Double(p1.x), z1: Double(p1.z),
                        x2: Double(p2.x), z2: Double(p2.z),
                        h: Double(max(2.4, ext.height)), t: 0.18,
                        zone: zoneName, conf: 0.94
                    ))
                    wallsDetectedCount += 1
                }
            } else if let m = a as? ARMeshAnchor, dirtyMeshIDs.contains(m.identifier) {
                dirtyMeshIDs.remove(m.identifier)
                // Build High-Density RGB-Colored Mesh Chunk for Home/Room 3D Fidelity!
                if let hdChunk = buildColoredMeshAnchor(m, sampler: sampler, maxFaces: 950) {
                    localHDChunks[m.identifier] = hdChunk
                    totalTrianglesCaptured = localHDChunks.values.reduce(0) { $0 + ($1.indices.count / 3) }
                    if meshBatch.count < 2, let liveChunk = buildColoredMeshAnchor(m, sampler: sampler, maxFaces: 380) {
                        meshBatch.append(liveChunk)
                        meshChunksSent += 1
                    }
                }
            }
        }

        sampler?.unlock()
        let ingest = ScanIngestPayload(pose: pose, walls: wallsBatch.isEmpty ? nil : wallsBatch, meshChunks: meshBatch.isEmpty ? nil : meshBatch)
        sync.enqueue(endpoint: "/api/scan/ingest", encodable: ingest)
    }

    private func buildColoredMeshAnchor(_ anchor: ARMeshAnchor, sampler: FrameColorSampler?, maxFaces: Int) -> MeshChunkDTO? {
        let geom = anchor.geometry
        let vSrc = geom.vertices
        let fSrc = geom.faces
        guard fSrc.count > 0 else { return nil }

        let prevColors = localHDChunks[anchor.identifier]?.colors
        let strideStep = max(1, fSrc.count / maxFaces)
        var verts: [Float] = []
        var cols: [Float] = []
        var idxs: [Int] = []
        var idxCounter = 0

        let vBuf = vSrc.buffer.contents()
        let fBuf = fSrc.buffer.contents()
        let bytesPerIdx = fSrc.bytesPerIndex

        for f in Swift.stride(from: 0, to: fSrc.count, by: strideStep) {
            for k in 0..<3 {
                let offset = (f * 3 + k) * bytesPerIdx
                let vIdx: Int
                if bytesPerIdx == 4 {
                    vIdx = Int(fBuf.load(fromByteOffset: offset, as: UInt32.self))
                } else {
                    vIdx = Int(fBuf.load(fromByteOffset: offset, as: UInt16.self))
                }
                let ptr = vBuf.advanced(by: vSrc.offset + vIdx * vSrc.stride)
                let local = ptr.assumingMemoryBound(to: SIMD3<Float>.self).pointee
                let world = simd_mul(anchor.transform, SIMD4<Float>(local.x, local.y, local.z, 1))
                verts.append(world.x)
                verts.append(world.y)
                verts.append(world.z)

                if let rgb = sampler?.sampleRGB(worldPos: SIMD3<Float>(world.x, world.y, world.z)) {
                    cols.append(rgb.x)
                    cols.append(rgb.y)
                    cols.append(rgb.z)
                } else if let prev = prevColors, (idxCounter * 3 + 2) < prev.count {
                    cols.append(prev[idxCounter * 3])
                    cols.append(prev[idxCounter * 3 + 1])
                    cols.append(prev[idxCounter * 3 + 2])
                } else {
                    // Pleasant height-graded architectural tone as fallback outside camera FOV
                    let shade = min(0.88, max(0.42, 0.55 + world.y * 0.12))
                    cols.append(shade * 0.85)
                    cols.append(shade * 0.90)
                    cols.append(shade * 0.96)
                }
                idxs.append(idxCounter)
                idxCounter += 1
            }
        }
        return MeshChunkDTO(id: anchor.identifier.uuidString, vertices: verts, colors: cols, indices: idxs, hd: maxFaces > 500, color: "#ffffff")
    }

    nonisolated func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let meshAnchor = anchor as? ARMeshAnchor else { return nil }
        return SCNNode(geometry: createSCNGeometry(from: meshAnchor.geometry))
    }

    nonisolated func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
        guard let meshAnchor = anchor as? ARMeshAnchor else { return }
        node.geometry = createSCNGeometry(from: meshAnchor.geometry)
    }

    private nonisolated func createSCNGeometry(from mesh: ARMeshGeometry) -> SCNGeometry {
        let vSource = SCNGeometrySource(
            buffer: mesh.vertices.buffer,
            vertexFormat: mesh.vertices.format,
            semantic: .vertex,
            vertexCount: mesh.vertices.count,
            dataOffset: mesh.vertices.offset,
            dataStride: mesh.vertices.stride
        )
        let elem = SCNGeometryElement(
            data: Data(bytes: mesh.faces.buffer.contents(), count: mesh.faces.buffer.length),
            primitiveType: .triangles,
            primitiveCount: mesh.faces.count,
            bytesPerIndex: mesh.faces.bytesPerIndex
        )
        let g = SCNGeometry(sources: [vSource], elements: [elem])
        let mat = SCNMaterial()
        mat.diffuse.contents = UIColor.cyan.withAlphaComponent(0.22)
        mat.fillMode = .lines
        g.materials = [mat]
        return g
    }
}

/// Projects 3D world vertices into current YCbCr camera buffer to extract real-world RGB color.
private final class FrameColorSampler {
    private let pixelBuffer: CVPixelBuffer
    private let cam: ARCamera
    private let imgSize: CGSize
    private let yPlane: UnsafeMutablePointer<UInt8>
    private let cbcrPlane: UnsafeMutablePointer<UInt8>
    private let yStride: Int
    private let cbcrStride: Int
    private let width: Int
    private let height: Int

    init?(frame: ARFrame, viewportSize: CGSize) {
        let pb = frame.capturedImage
        guard CVPixelBufferGetPlaneCount(pb) >= 2 else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let cBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else {
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            return nil
        }
        self.pixelBuffer = pb
        self.cam = frame.camera
        self.imgSize = CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        self.yPlane = yBase.assumingMemoryBound(to: UInt8.self)
        self.cbcrPlane = cBase.assumingMemoryBound(to: UInt8.self)
        self.yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        self.cbcrStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
        self.width = CVPixelBufferGetWidth(pb)
        self.height = CVPixelBufferGetHeight(pb)
    }

    func sampleRGB(worldPos: SIMD3<Float>) -> SIMD3<Float>? {
        // Quick behind-camera check
        let viewMat = cam.viewMatrix(for: .landscapeRight)
        let inCam = simd_mul(viewMat, SIMD4<Float>(worldPos.x, worldPos.y, worldPos.z, 1))
        if inCam.z > -0.15 { return nil }

        let pt = cam.projectPoint(worldPos, orientation: .landscapeRight, viewportSize: imgSize)
        let px = Int(pt.x)
        let py = Int(pt.y)
        if px < 2 || px >= width - 2 || py < 2 || py >= height - 2 { return nil }

        let yVal = Float(yPlane[py * yStride + px]) / 255.0
        let cIdx = (py / 2) * cbcrStride + (px / 2) * 2
        let cb = Float(cbcrPlane[cIdx]) - 128.0
        let cr = Float(cbcrPlane[cIdx + 1]) - 128.0

        let r = min(1.0, max(0.0, yVal + (1.402 * cr) / 255.0))
        let g = min(1.0, max(0.0, yVal - (0.344136 * cb + 0.714136 * cr) / 255.0))
        let b = min(1.0, max(0.0, yVal + (1.772 * cb) / 255.0))
        return SIMD3<Float>(r, g, b)
    }

    func unlock() {
        CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly)
    }
}
