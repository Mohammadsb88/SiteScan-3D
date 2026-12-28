import Foundation

struct PoseDTO: Codable {
    var x: Double
    var y: Double
    var z: Double
    var yaw: Double
    var tracking: String
    var fps: Int
}

struct WallDTO: Codable {
    var id: String
    var x1: Double
    var z1: Double
    var x2: Double
    var z2: Double
    var h: Double
    var t: Double
    var zone: String
    var conf: Double
}

struct MeshChunkDTO: Codable {
    var id: String
    var vertices: [Float]
    var indices: [Int]
    var color: String
}

struct ScanIngestPayload: Codable {
    var pose: PoseDTO?
    var walls: [WallDTO]?
    var meshChunks: [MeshChunkDTO]?
}

struct PinPayload: Codable {
    var id: String
    var kind: String
    var label: String
    var x: Double
    var y: Double
    var z: Double
    var yaw: Double
    var photoBase64: String?
    var notes: String
    var zone: String
}

struct AnchorPayload: Codable {
    var src: [Double]?
    var dst: [Double]?
    var reset: Bool
}

enum EquipmentKind: String, CaseIterable, Identifiable {
    case panel = "panel"
    case cctv = "cctv"
    case tray = "tray"
    case fire = "fire"
    var id: String { rawValue }

    var persianTitle: String {
        switch self {
        case .panel: return "تابلو برق"
        case .cctv: return "دوربین FOV"
        case .tray: return "سینی کابل"
        case .fire: return "حریق"
        }
    }
}
