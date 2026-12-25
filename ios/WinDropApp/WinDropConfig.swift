import Foundation

enum WinDropConfig {
    static let hostKey = "pc_host"
    static let portKey = "pc_port"
    static let tokenKey = "pairing_code"
    static let defaultPort = 8765

    static var host: String {
        get { UserDefaults.standard.string(forKey: hostKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: hostKey) }
    }

    static var port: Int {
        get {
            let stored = UserDefaults.standard.integer(forKey: portKey)
            return stored > 0 ? stored : defaultPort
        }
        set { UserDefaults.standard.set(newValue, forKey: portKey) }
    }

    static var token: String {
        get { UserDefaults.standard.string(forKey: tokenKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: tokenKey) }
    }

    static func normalizedBaseURL(host rawHost: String = host, port: Int = port) -> URL? {
        var cleaned = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        if cleaned.lowercased().hasPrefix("http://") {
            cleaned = String(cleaned.dropFirst(7))
        } else if cleaned.lowercased().hasPrefix("https://") {
            cleaned = String(cleaned.dropFirst(8))
        }
        while cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }

        if cleaned.contains(":") {
            return URL(string: "http://\(cleaned)")
        }
        return URL(string: "http://\(cleaned):\(port)")
    }
}
