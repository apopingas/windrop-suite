import Foundation

struct PingResponse: Decodable, Sendable {
    let status: String
    let service: String
    let phase: Int
    let hostname: String
    let auto_accept: Bool
    let save_dir: String
}

struct TransferRequestResponse: Decodable, Sendable {
    let transfer_id: String
    let filename: String
    let status: String
    let chunk_size: Int
}

struct TransferStatusResponse: Decodable, Sendable {
    let transfer_id: String
    let filename: String
    let status: String
    let bytes_received: Int64
    let expected_size: Int64
}

struct UploadChunkResponse: Decodable, Sendable {
    let transfer_id: String
    let bytes_received: Int64
    let expected_size: Int64
    let percent: Int
}

struct CompleteTransferResponse: Decodable, Sendable {
    let status: String
    let transfer_id: String
    let filename: String
    let saved_path: String
    let size: Int64
    let sha256: String
}

enum WinDropError: LocalizedError {
    case missingConfiguration
    case missingFileURL
    case rejectedByPC
    case approvalTimeout
    case offsetMismatch(expectedOffset: Int64)
    case serverError(statusCode: Int, message: String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .missingConfiguration:
            return "Configura la IP de tu PC y el código de emparejamiento dentro de WinDrop."
        case .missingFileURL:
            return "Atajos no entregó una URL de archivo en disco."
        case .rejectedByPC:
            return "La transferencia fue rechazada en la PC."
        case .approvalTimeout:
            return "Tiempo de espera agotado (60 s) esperando aprobación en la PC."
        case .offsetMismatch(let expected):
            return "Offset desincronizado; el servidor espera el byte \(expected)."
        case .serverError(let code, let message):
            return "Error del servidor (\(code)): \(message)"
        case .invalidResponse:
            return "Respuesta inválida del servidor."
        }
    }
}

struct WinDropClient: Sendable {
    let baseURL: URL
    let token: String

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private func authorizedRequest(path: String, method: String, queryItems: [URLQueryItem] = []) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        var req = URLRequest(url: components.url!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(token, forHTTPHeaderField: "X-WinDrop-Token")
        return req
    }

    private func decodeOrThrow<T: Decodable>(_ type: T.Type, data: Data, response: URLResponse) throws -> T {
        guard let http = response as? HTTPURLResponse else {
            throw WinDropError.invalidResponse
        }
        if http.statusCode == 409 {
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let detail = json["detail"] as? [String: Any],
               let expected = detail["expected_offset"] as? NSNumber {
                throw WinDropError.offsetMismatch(expectedOffset: expected.int64Value)
            }
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw WinDropError.serverError(statusCode: http.statusCode, message: text)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func ping() async throws -> PingResponse {
        let req = authorizedRequest(path: "api/ping", method: "GET")
        let (data, response) = try await Self.session.data(for: req)
        return try decodeOrThrow(PingResponse.self, data: data, response: response)
    }

    func requestTransfer(filename: String, size: Int64, mimeType: String) async throws -> TransferRequestResponse {
        var req = authorizedRequest(path: "api/request", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "filename": filename,
            "size": size,
            "mime_type": mimeType
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.session.data(for: req)
        return try decodeOrThrow(TransferRequestResponse.self, data: data, response: response)
    }

    func fetchStatus(transferID: String) async throws -> TransferStatusResponse {
        let req = authorizedRequest(path: "api/status/\(transferID)", method: "GET")
        let (data, response) = try await Self.session.data(for: req)
        return try decodeOrThrow(TransferStatusResponse.self, data: data, response: response)
    }

    func uploadChunk(transferID: String, offset: Int64, chunk: Data) async throws -> UploadChunkResponse {
        var req = authorizedRequest(
            path: "api/upload/\(transferID)",
            method: "PUT",
            queryItems: [URLQueryItem(name: "offset", value: String(offset))]
        )
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await Self.session.upload(for: req, from: chunk)
        return try decodeOrThrow(UploadChunkResponse.self, data: data, response: response)
    }

    func completeTransfer(transferID: String, sha256: String) async throws -> CompleteTransferResponse {
        var req = authorizedRequest(path: "api/complete/\(transferID)", method: "POST")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["sha256": sha256]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await Self.session.data(for: req)
        return try decodeOrThrow(CompleteTransferResponse.self, data: data, response: response)
    }

    func cancelTransfer(transferID: String) async {
        let req = authorizedRequest(path: "api/cancel/\(transferID)", method: "POST")
        _ = try? await Self.session.data(for: req)
    }
}
