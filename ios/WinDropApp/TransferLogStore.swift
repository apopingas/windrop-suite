import Foundation

struct TransferLogEntry: Codable, Identifiable, Sendable {
    let id: UUID
    let filename: String
    let fileSizeBytes: Int64?
    let hasFileURL: Bool
    let status: String
    let elapsedSeconds: Int
    let sha256: String?
    let speedMBps: Double?
    let timestamp: Date

    var formattedSize: String {
        guard let fileSizeBytes else { return "Desconocido" }
        return ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
}

enum TransferLogStore {
    private static let key = "windrop_transfer_logs_v2"
    private static let maxEntries = 30

    static func load() -> [TransferLogEntry] {
        guard let data = UserDefaults.standard.data(forKey: key) else {
            return []
        }
        return (try? JSONDecoder().decode([TransferLogEntry].self, from: data)) ?? []
    }

    static func append(_ entry: TransferLogEntry) {
        var entries = load()
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
