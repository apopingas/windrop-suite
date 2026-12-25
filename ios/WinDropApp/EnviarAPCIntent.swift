import AppIntents
import CryptoKit
import Foundation
import UniformTypeIdentifiers

struct EnviarAPC: LongRunningIntent {
    static let title: LocalizedStringResource = "Enviar a PC"
    static let description = IntentDescription(
        "Envía un video o archivo a tu PC con Windows por Wi-Fi sin recompresión y con verificación SHA-256."
    )

    @Parameter(title: "Archivo")
    var file: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Enviar \(\.$file) a PC")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let baseURL = WinDropConfig.normalizedBaseURL(),
              !WinDropConfig.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WinDropError.missingConfiguration
        }

        guard let fileURL = file.fileURL else {
            throw WinDropError.missingFileURL
        }

        let filename = file.filename
        let mimeType = file.type?.preferredMIMEType ?? "application/octet-stream"
        let client = WinDropClient(baseURL: baseURL, token: WinDropConfig.token.trimmingCharacters(in: .whitespacesAndNewlines))
        let startedAt = Date()

        var fileSizeBytes: Int64 = 0
        var activeTransferID: String?

        do {
            let result = try await performBackgroundTask { () async throws -> CompleteTransferResponse in
                let accessed = fileURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        fileURL.stopAccessingSecurityScopedResource()
                    }
                }

                fileSizeBytes = Self.fileSize(at: fileURL)
                let formattedTotal = ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)

                // 1. POST /api/request
                progress.totalUnitCount = 100
                progress.completedUnitCount = 0
                progress.localizedDescription = "Conectando con la PC"
                progress.localizedAdditionalDescription = "\(filename) (\(formattedTotal))"

                let requestResp = try await client.requestTransfer(
                    filename: filename,
                    size: fileSizeBytes,
                    mimeType: mimeType
                )
                activeTransferID = requestResp.transfer_id
                let chunkSize = max(1 * 1024 * 1024, requestResp.chunk_size)

                // 2. Esperar aprobación (máximo 60 s, actualizando progress cada segundo)
                var currentStatus = requestResp.status
                var confirmedOffset: Int64 = 0
                var waitedSeconds = 0
                let maxWaitSeconds = 60

                if currentStatus == "pending" {
                    progress.totalUnitCount = Int64(maxWaitSeconds)
                    progress.localizedDescription = "Esperando a la PC"
                }

                while currentStatus == "pending" {
                    try Task.checkCancellation()
                    if waitedSeconds >= maxWaitSeconds {
                        await client.cancelTransfer(transferID: requestResp.transfer_id)
                        throw WinDropError.approvalTimeout
                    }
                    progress.completedUnitCount = Int64(waitedSeconds)
                    progress.localizedAdditionalDescription = "Esperando aprobación (\(waitedSeconds)/\(maxWaitSeconds) s)"
                    try await Task.sleep(for: .seconds(1))
                    waitedSeconds += 1

                    let st = try await client.fetchStatus(transferID: requestResp.transfer_id)
                    currentStatus = st.status
                    confirmedOffset = st.bytes_received
                }

                if currentStatus == "rejected" {
                    throw WinDropError.rejectedByPC
                }
                guard currentStatus == "accepted" else {
                    throw WinDropError.serverError(statusCode: 400, message: "Estado inesperado: \(currentStatus)")
                }

                // 3. Subir por trozos de 8 MB en streaming + SHA-256 incremental (sin cargar en RAM)
                let handle = try FileHandle(forReadingFrom: fileURL)
                defer { try? handle.close() }

                progress.totalUnitCount = max(1, fileSizeBytes)
                progress.completedUnitCount = confirmedOffset
                progress.localizedDescription = "Enviando \(filename)"
                progress.localizedAdditionalDescription = "0% · 0 / \(formattedTotal)"

                var hasher = SHA256()
                var hashedOffset: Int64 = 0
                let uploadStart = Date()
                let maxRetriesPerChunk = 5

                while confirmedOffset < fileSizeBytes {
                    try Task.checkCancellation()

                    try handle.seek(toOffset: UInt64(confirmedOffset))
                    let remaining = fileSizeBytes - confirmedOffset
                    let readLen = Int(min(Int64(chunkSize), remaining))
                    guard let chunkData = try handle.read(upToCount: readLen), !chunkData.isEmpty else {
                        break
                    }

                    // Avanzar el SHA-256 solo sobre los bytes nuevos más allá de hashedOffset
                    let chunkEnd = confirmedOffset + Int64(chunkData.count)
                    if chunkEnd > hashedOffset {
                        let startInChunk = Int(max(0, hashedOffset - confirmedOffset))
                        if startInChunk == 0 {
                            hasher.update(data: chunkData)
                        } else {
                            hasher.update(data: chunkData.subdata(in: startInChunk..<chunkData.count))
                        }
                        hashedOffset = chunkEnd
                    }

                    var uploaded = false
                    var attempt = 0
                    while !uploaded {
                        try Task.checkCancellation()
                        do {
                            let uploadResp = try await client.uploadChunk(
                                transferID: requestResp.transfer_id,
                                offset: confirmedOffset,
                                chunk: chunkData
                            )
                            confirmedOffset = uploadResp.bytes_received
                            uploaded = true
                        } catch WinDropError.offsetMismatch(let expectedOffset) {
                            confirmedOffset = expectedOffset
                            uploaded = true
                        } catch {
                            attempt += 1
                            if attempt >= maxRetriesPerChunk {
                                throw error
                            }
                            // Reintento desde el último byte confirmado por el servidor
                            progress.localizedAdditionalDescription = "Reintentando conexión (\(attempt)/\(maxRetriesPerChunk))..."
                            try await Task.sleep(for: .seconds(Double(attempt)))
                            if let st = try? await client.fetchStatus(transferID: requestResp.transfer_id) {
                                confirmedOffset = st.bytes_received
                                if confirmedOffset != chunkEnd - Int64(chunkData.count) {
                                    // Offset cambió: salir para releer desde confirmedOffset
                                    uploaded = true
                                }
                            }
                        }
                    }

                    let elapsed = max(0.1, Date().timeIntervalSince(uploadStart))
                    let speedMBps = (Double(confirmedOffset) / (1024.0 * 1024.0)) / elapsed
                    let percent = fileSizeBytes > 0 ? Int((Double(confirmedOffset) / Double(fileSizeBytes)) * 100.0) : 100
                    let sentFormatted = ByteCountFormatter.string(fromByteCount: confirmedOffset, countStyle: .file)

                    progress.completedUnitCount = confirmedOffset
                    progress.localizedAdditionalDescription = String(
                        format: "%d%% · %@ / %@ · %.1f MB/s",
                        percent,
                        sentFormatted,
                        formattedTotal,
                        speedMBps
                    )
                }

                // 4. POST /api/complete/{id} con SHA-256
                progress.localizedDescription = "Verificando SHA-256"
                progress.localizedAdditionalDescription = "Confirmando integridad en la PC..."

                let digest = hasher.finalize()
                let sha256Hex = digest.map { String(format: "%02x", $0) }.joined()
                let completeResp = try await client.completeTransfer(
                    transferID: requestResp.transfer_id,
                    sha256: sha256Hex
                )
                progress.completedUnitCount = progress.totalUnitCount
                return completeResp
            }

            let elapsed = max(1, Int(Date().timeIntervalSince(startedAt)))
            let speed = (Double(fileSizeBytes) / (1024.0 * 1024.0)) / max(0.1, Date().timeIntervalSince(startedAt))
            TransferLogStore.append(
                TransferLogEntry(
                    id: UUID(),
                    filename: result.filename,
                    fileSizeBytes: result.size,
                    hasFileURL: true,
                    status: "Completado (SHA-256 OK)",
                    elapsedSeconds: elapsed,
                    sha256: result.sha256,
                    speedMBps: speed,
                    timestamp: Date()
                )
            )

            let sizeText = ByteCountFormatter.string(fromByteCount: result.size, countStyle: .file)
            return .result(
                dialog: "Enviado a PC: \(result.filename) (\(sizeText)) · SHA-256 verificado."
            )
        } catch {
            if let tid = activeTransferID {
                await client.cancelTransfer(transferID: tid)
            }
            let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
            let status = (error is CancellationError) ? "Cancelado" : "Error: \(error.localizedDescription)"
            TransferLogStore.append(
                TransferLogEntry(
                    id: UUID(),
                    filename: filename,
                    fileSizeBytes: fileSizeBytes > 0 ? fileSizeBytes : nil,
                    hasFileURL: true,
                    status: status,
                    elapsedSeconds: elapsed,
                    sha256: nil,
                    speedMBps: nil,
                    timestamp: Date()
                )
            )
            throw error
        }
    }

    private static func fileSize(at url: URL) -> Int64 {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize {
            return Int64(size)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            return size.int64Value
        }
        return 0
    }
}

struct WinDropShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: EnviarAPC(),
            phrases: [
                "Enviar a PC con \(.applicationName)",
                "Mandar video a PC con \(.applicationName)"
            ],
            shortTitle: "Enviar a PC",
            systemImageName: "arrow.up.circle.fill"
        )
    }
}
