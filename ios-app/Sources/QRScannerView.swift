import SwiftUI
import AVFoundation

struct QRScannerSheet: UIViewControllerRepresentable {
    var onCodeScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        let session = AVCaptureSession()
        if let dev = AVCaptureDevice.default(for: .video),
           let input = try? AVCaptureDeviceInput(device: dev),
           session.canAddInput(input) {
            session.addInput(input)
        }
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(context.coordinator, queue: .main)
            output.metadataObjectTypes = [.qr]
        }
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        vc.previewLayer = preview
        vc.view.layer.addSublayer(preview)
        context.coordinator.session = session
        DispatchQueue.global(qos: .userInitiated).async { session.startRunning() }
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: ScannerVC, coordinator: Coordinator) {
        let s = coordinator.session
        DispatchQueue.global(qos: .userInitiated).async { s?.stopRunning() }
    }

    final class ScannerVC: UIViewController {
        var previewLayer: AVCaptureVideoPreviewLayer?
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let parent: QRScannerSheet
        var session: AVCaptureSession?
        var handled = false
        init(parent: QRScannerSheet) { self.parent = parent }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !handled,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let val = obj.stringValue else { return }
            handled = true
            let s = session
            DispatchQueue.global(qos: .userInitiated).async { s?.stopRunning() }
            parent.onCodeScanned(val)
            parent.dismiss()
        }
    }
}
