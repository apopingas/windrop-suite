import AppIntents
import Foundation

struct EnviarAPC: LongRunningIntent {
    static let title: LocalizedStringResource = "Enviar a PC"
    static let description = IntentDescription(
        "Envía un video o archivo a tu PC con Windows. En la Fase 1 simula 2 minutos de progreso en segundo plano."
    )

    @Parameter(title: "Archivo")
    var file: IntentFile

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let filename = file.filename
        let (fileSizeBytes, hasFileURL) = Self.inspectFileMetadata(from: file)
        let formattedSize = fileSizeBytes.map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        } ?? "tamaño desconocido"

        let totalSeconds = 120
        let startedAt = Date()

        do {
            try await performBackgroundTask {
                progress.totalUnitCount = Int64(totalSeconds)
                progress.completedUnitCount = 0
                progress.localizedDescription = "Enviando \(filename)"
                progress.localizedAdditionalDescription = "Fase 1: 0% · 0/\(totalSeconds) s (\(formattedSize))"

                for second in 1...totalSeconds {
                    try Task.checkCancellation()
                    try await Task.sleep(for: .seconds(1))

                    let percent = Int((Double(second) / Double(totalSeconds)) * 100.0)
                    progress.completedUnitCount = Int64(second)
                    progress.localizedAdditionalDescription = "\(percent)% · \(second)/\(totalSeconds) s (\(formattedSize))"
                }
            }

            let elapsed = max(1, Int(Date().timeIntervalSince(startedAt)))
            TransferLogStore.append(
                TransferLogEntry(
                    id: UUID(),
                    filename: filename,
                    fileSizeBytes: fileSizeBytes,
                    hasFileURL: hasFileURL,
                    status: "Completado",
                    elapsedSeconds: elapsed,
                    targetSeconds: totalSeconds,
                    timestamp: Date()
                )
            )

            return .result(
                dialog: "Fase 1 completada: \(filename) (\(formattedSize)) en \(elapsed) s."
            )
        } catch {
            let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
            let status = (error is CancellationError) ? "Cancelado" : "Error: \(error.localizedDescription)"
            TransferLogStore.append(
                TransferLogEntry(
                    id: UUID(),
                    filename: filename,
                    fileSizeBytes: fileSizeBytes,
                    hasFileURL: hasFileURL,
                    status: status,
                    elapsedSeconds: elapsed,
                    targetSeconds: totalSeconds,
                    timestamp: Date()
                )
            )
            throw error
        }
    }

    /// Inspecciona tamaño usando únicamente `fileURL` (sin cargar el archivo completo en memoria).
    private static func inspectFileMetadata(from intentFile: IntentFile) -> (Int64?, Bool) {
        guard let url = intentFile.fileURL else {
            return (nil, false)
        }

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize {
            return (Int64(size), true)
        }

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            return (size.int64Value, true)
        }

        return (nil, true)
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
