import Foundation
import ARKit
import SceneKit
import UIKit

@MainActor
final class LiDARScannerCoordinator: NSObject, ObservableObject, ARSCNViewDelegate, ARSessionDelegate {
    @Published var supportsLiDAR = ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    @Published var isScanning = false
    @Published var showMeshOverlay = true
    @Published var previewCctvCone = true
    @Published var zoneName = "Z1"
    @Published var wallsDetectedCount = 0
    @Published var meshChunksSent = 0
    @Published var trackingLabel = "READY"

    weak var arView: ARSCNView?
    private let sync: NetworkSync
    private let ciContext = CIContext()
    private var lastStreamTime: TimeInterval = 0
    private var dirtyMeshIDs = Set<UUID>()
    private var dirtyPlaneIDs = Set<UUID>()
    private var previewNodes: [SCNNode] = []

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
        trackingLabel = "LiDAR ACTIVE"
    }

    func pauseSession() {
        arView?.session.pause()
        isScanning = false
        trackingLabel = "PAUSED"
    }

    func toggleAnchorPoint(atPoint point: CGPoint, dwgX: Double, dwgZ: Double) -> Bool {
        guard let view = arView,
              let query = view.raycastQuery(from: point, allowing: .estimatedPlane, alignment: .any),
              let hit = view.session.raycast(query).first else {
            return false
        }
        let p = hit.worldTransform.columns.3
        sync.enqueue(endpoint: "/api/scan/anchor", encodable: AnchorPayload(src: [Double(p.x), Double(p.z)], dst: [dwgX, dwgZ], reset: false))
        return true
    }

    func capturePin(atScreenCenter: Bool = true, tapPoint: CGPoint? = nil, kind: EquipmentKind, label: String, notes: String) {
        guard let view = arView, let frame = view.session.currentFrame else { return }
        let pt = tapPoint ?? CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        var wx = Double(frame.camera.transform.columns.3.x)
        var wy = Double(frame.camera.transform.columns.3.y)
        var wz = Double(frame.camera.transform.columns.3.z)

        if let q = view.raycastQuery(from: pt, allowing: .estimatedPlane, alignment: .any),
           let hit = view.session.raycast(q).first {
            wx = Double(hit.worldTransform.columns.3.x)
            wy = Double(hit.worldTransform.columns.3.y)
            wz = Double(hit.worldTransform.columns.3.z)
        }

        // Camera forward yaw in XZ plane
        let fwd = -frame.camera.transform.columns.2
        let yaw = Double(atan2(fwd.x, fwd.z))

        // Render AR Preview Node on Phone Screen (Live AR CCTV Cone or Pin!)
        addLocalARMarker(pos: SCNVector3(wx, wy, wz), yaw: Float(yaw), kind: kind)

        // Capture high-res compressed JPEG snapshot from current frame
        var photoB64: String? = nil
        let ciImg = CIImage(cvPixelBuffer: frame.capturedImage).oriented(.right)
        if let cg = ciContext.createCGImage(ciImg, from: ciImg.extent) {
            let uiImg = UIImage(cgImage: cg)
            photoB64 = uiImg.jpegData(compressionQuality: 0.72)?.base64EncodedString()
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

        let sphere = SCNSphere(radius: 0.06)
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
        previewNodes.append(holder)
    }

    // MARK: - ARSessionDelegate
    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let now = frame.timestamp
        Task { @MainActor in
            if now - self.lastStreamTime < 0.35 { return }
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
            if let p = a as? ARPlaneAnchor, p.alignment == .vertical { dirtyPlaneIDs.insert(a.identifier) }
        }
    }

    private func flushLiveFrameDelta(frame: ARFrame) {
        guard isScanning else { return }
        let camT = frame.camera.transform
        let fwd = -camT.columns.2
        let yaw = Double(atan2(fwd.x, fwd.z))
        let trackingStr: String
        switch frame.camera.trackingState {
        case .normal: trackingStr = "LiDAR LOCKED"
        case .limited: trackingStr = "LIMITED"
        case .notAvailable: trackingStr = "INIT"
        }
        trackingLabel = trackingStr

        let pose = PoseDTO(
            x: Double(camT.columns.3.x),
            y: Double(camT.columns.3.y),
            z: Double(camT.columns.3.z),
            yaw: yaw,
            tracking: trackingStr,
            fps: 60
        )

        var wallsBatch: [WallDTO] = []
        var meshBatch: [MeshChunkDTO] = []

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
                if meshBatch.count < 3, let dto = decimateMeshAnchor(m) {
                    meshBatch.append(dto)
                    meshChunksSent += 1
                }
            }
        }

        let ingest = ScanIngestPayload(pose: pose, walls: wallsBatch.isEmpty ? nil : wallsBatch, meshChunks: meshBatch.isEmpty ? nil : meshBatch)
        sync.enqueue(endpoint: "/api/scan/ingest", encodable: ingest)
    }

    private func decimateMeshAnchor(_ anchor: ARMeshAnchor) -> MeshChunkDTO? {
        let geom = anchor.geometry
        let vSrc = geom.vertices
        let fSrc = geom.faces
        guard fSrc.count > 0 else { return nil }

        let strideStep = max(1, fSrc.count / 90)
        var verts: [Float] = []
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
                idxs.append(idxCounter)
                idxCounter += 1
            }
        }
        return MeshChunkDTO(id: anchor.identifier.uuidString, vertices: verts, indices: idxs, color: "#22d3ee")
    }

    // Visual Wireframe Mesh Overlay on iPhone Screen
    nonisolated func renderer(_ renderer: SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
        guard let meshAnchor = anchor as? ARMeshAnchor else { return nil }
        let geom = createSCNGeometry(from: meshAnchor.geometry)
        let node = SCNNode(geometry: geom)
        return node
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
        mat.diffuse.contents = UIColor.cyan.withAlphaComponent(0.28)
        mat.fillMode = .lines
        g.materials = [mat]
        return g
    }
}
