import Foundation
import Combine

@MainActor
final class NetworkSync: ObservableObject {
    @Published var serverURLString: String {
        didSet { UserDefaults.standard.set(serverURLString, forKey: "sitescan_server_url") }
    }
    @Published var isConnected = false
    @Published var pendingQueueCount = 0
    @Published var lastStatusText = "آماده اتصال"

    private let queueFileURL: URL
    private var offlineQueue: [(endpoint: String, body: Data)] = []
    private var isFlushing = false
    private let session: URLSession

    init() {
        let saved = UserDefaults.standard.string(forKey: "sitescan_server_url") ?? "http://10.135.215.45:9096"
        self.serverURLString = saved
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.queueFileURL = docs.appendingPathComponent("sitescan_offline_queue.json")
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 4.0
        cfg.timeoutIntervalForResource = 18.0
        self.session = URLSession(configuration: cfg)
        loadQueue()
    }

    func setServerFromQR(_ scanned: String) {
        let clean = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("http://") || clean.hasPrefix("https://") {
            self.serverURLString = clean
            Task { await testConnection() }
        }
    }

    func enqueue(endpoint: String, encodable: Encodable) {
        guard let data = try? JSONEncoder().encode(AnyEncodable(encodable)) else { return }
        offlineQueue.append((endpoint: endpoint, body: data))
        if offlineQueue.count > 600 {
            offlineQueue.removeFirst(offlineQueue.count - 600)
        }
        pendingQueueCount = offlineQueue.count
        saveQueue()
        Task { await flush() }
    }

    func testConnection() async {
        guard let url = URL(string: "\(trimmedBase)/api/info") else {
            lastStatusText = "آدرس نامعتبر"
            isConnected = false
            return
        }
        do {
            let (_, resp) = try await session.data(from: url)
            if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                isConnected = true
                lastStatusText = "متصل به دسکتاپ"
                await flush()
            } else {
                isConnected = false
                lastStatusText = "پاسخ نامعتبر"
            }
        } catch {
            isConnected = false
            lastStatusText = "آفلاین (ذخیره در گوشی)"
        }
    }

    func flush() async {
        guard !isFlushing, !offlineQueue.isEmpty else { return }
        isFlushing = true
        defer { isFlushing = false }

        while !offlineQueue.isEmpty {
            let item = offlineQueue[0]
            guard let url = URL(string: "\(trimmedBase)\(item.endpoint)") else { break }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = item.body
            do {
                let (_, resp) = try await session.data(for: req)
                if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    offlineQueue.removeFirst()
                    pendingQueueCount = offlineQueue.count
                    isConnected = true
                    lastStatusText = "همگام‌سازی زنده فعال"
                } else {
                    isConnected = false
                    break
                }
            } catch {
                isConnected = false
                lastStatusText = "صف آفلاین: \(offlineQueue.count)"
                break
            }
        }
        saveQueue()
    }

    private var trimmedBase: String {
        serverURLString.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func saveQueue() {
        let serialized = offlineQueue.map { ["ep": $0.endpoint, "b64": $0.body.base64EncodedString()] }
        if let data = try? JSONSerialization.data(withJSONObject: serialized) {
            try? data.write(to: queueFileURL)
        }
    }

    private func loadQueue() {
        guard let data = try? Data(contentsOf: queueFileURL),
              let arr = try? JSONSerialization.jsonObject(withJSONObject: data) as? [[String: String]] else { return }
        offlineQueue = arr.compactMap { row in
            guard let ep = row["ep"], let b64 = row["b64"], let d = Data(base64Encoded: b64) else { return nil }
            return (ep, d)
        }
        pendingQueueCount = offlineQueue.count
    }
}

private struct AnyEncodable: Encodable {
    private let _encode: (Encoder) throws -> Void
    init(_ wrapped: Encodable) { _encode = wrapped.encode }
    func encode(to encoder: Encoder) throws { try _encode(encoder) }
}
