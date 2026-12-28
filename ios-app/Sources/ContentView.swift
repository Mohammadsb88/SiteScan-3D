import SwiftUI
import ARKit

@main
struct SiteScanApp: App {
    @StateObject private var sync = NetworkSync()
    var body: some Scene {
        WindowGroup {
            ContentView(sync: sync)
                .preferredColorScheme(.dark)
        }
    }
}

struct ARViewportRepresentable: UIViewRepresentable {
    @ObservedObject var coordinator: LiDARScannerCoordinator

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView(frame: .zero)
        coordinator.attach(view: view)
        return view
    }
    func updateUIView(_ uiView: ARSCNView, context: Context) {}
}

struct ContentView: View {
    @ObservedObject var sync: NetworkSync
    @StateObject private var scanner: LiDARScannerCoordinator
    @State private var selectedKind: EquipmentKind = .cctv
    @State private var customLabel = ""
    @State private var showSettings = false
    @State private var statusBanner = ""

    init(sync: NetworkSync) {
        self.sync = sync
        _scanner = StateObject(wrappedValue: LiDARScannerCoordinator(sync: sync))
    }

    var body: some View {
        ZStack {
            ARViewportRepresentable(coordinator: scanner)
                .ignoresSafeArea()

            // Center Target Reticle for LiDAR Raycast Pinning
            Circle()
                .strokeBorder(Color.cyan.opacity(0.85), lineWidth: 2)
                .frame(width: 28, height: 28)
                .overlay(Circle().fill(Color.green).frame(width: 5, height: 5))

            VStack {
                // Top Propen-Style Liquid Glass Status Capsule
                HStack(spacing: 10) {
                    Circle()
                        .fill(sync.isConnected ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SiteScan 3D • \(scanner.trackingLabel)")
                            .font(.caption.bold())
                        Text("\(sync.lastStatusText) • صف: \(sync.pendingQueueCount)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { showSettings.toggle() } label: {
                        Image(systemName: "link.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.cyan)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.horizontal)
                .padding(.top, 8)

                if !statusBanner.isEmpty {
                    Text(statusBanner)
                        .font(.caption.bold())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .foregroundStyle(.mint)
                }

                Spacer()

                // Bottom Liquid Glass Controls Deck
                VStack(spacing: 10) {
                    Picker("تجهیز", selection: $selectedKind) {
                        ForEach(EquipmentKind.allCases) { k in
                            Text(k.persianTitle).tag(k)
                        }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 8) {
                        TextField("نام پین (مثلاً MP یا CAM-01)", text: $customLabel)
                            .textFieldStyle(.roundedBorder)
                        Button {
                            scanner.capturePin(kind: selectedKind, label: customLabel, notes: "Live LiDAR 48MP Pin")
                            statusBanner = "📍 ثبت شد + ارسال عکس"
                            customLabel = ""
                        } label: {
                            Label("ثبت + عکس", systemImage: "camera.viewfinder")
                                .font(.caption.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Color.cyan.gradient, in: RoundedRectangle(cornerRadius: 12))
                                .foregroundStyle(.black)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            if scanner.isScanning { scanner.pauseSession() }
                            else { scanner.startSession() }
                        } label: {
                            Label(scanner.isScanning ? "توقف اسکن" : "شروع اسکن LiDAR", systemImage: scanner.isScanning ? "pause.fill" : "arkit")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background((scanner.isScanning ? Color.red : Color.green).gradient, in: RoundedRectangle(cornerRadius: 14))
                                .foregroundStyle(.white)
                                .font(.subheadline.bold())
                        }

                        Button {
                            Task { await sync.testConnection() }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .padding(12)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                }
                .padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                Form {
                    Section("آدرس لپ‌تاپ (Wi-Fi یا کابل USB)") {
                        TextField("http://192.168.1.100:9096", text: $sync.serverURLString)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                        Button("استفاده از تونل کابل USB (127.0.0.1:9096)") {
                            sync.serverURLString = "http://127.0.0.1:9096"
                        }
                        Button("تست اتصال و ارسال صف آفلاین") {
                            Task { await sync.testConnection() }
                        }
                    }
                    Section("اطلاعات سنسور") {
                        Text("پشتیبانی LiDAR Mesh: \(scanner.supportsLiDAR ? "فعال (Pro)" : "فقط AR")")
                        Text("دیوارهای ارسالی: \(scanner.wallsDetectedCount)")
                        Text("قطعات مش ارسالی: \(scanner.meshChunksSent)")
                    }
                }
                .navigationTitle("تنظیمات SiteScan 3D")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("بستن") { showSettings = false } }
                }
            }
        }
    }
}
