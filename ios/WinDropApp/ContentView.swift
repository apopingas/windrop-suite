import SwiftUI

struct ContentView: View {
    @AppStorage(WinDropConfig.hostKey) private var pcHost = ""
    @AppStorage(WinDropConfig.portKey) private var pcPort = WinDropConfig.defaultPort
    @AppStorage(WinDropConfig.tokenKey) private var pairingCode = ""

    @State private var logs: [TransferLogEntry] = TransferLogStore.load()
    @State private var isTesting = false
    @State private var testStatusMessage: String?
    @State private var testSucceeded = false

    var body: some View {
        NavigationStack {
            List {
                Section("Conexión con la PC (Fase 2)") {
                    TextField("IP o nombre de la PC (ej. 192.168.1.40)", text: $pcHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    HStack {
                        Text("Puerto")
                        Spacer()
                        TextField("8765", value: $pcPort, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }

                    TextField("Código de emparejamiento", text: $pairingCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()

                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView()
                                    .padding(.trailing, 4)
                            } else {
                                Image(systemName: "wifi")
                            }
                            Text(isTesting ? "Probando conexión..." : "Probar conexión")
                        }
                    }
                    .disabled(isTesting || pcHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pairingCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let message = testStatusMessage {
                        Label(
                            message,
                            systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(testSucceeded ? .green : .red)
                    }
                }

                Section {
                    if logs.isEmpty {
                        Text("Aún no hay envíos registrados.")
                            .foregroundStyle(.secondary)
                            .font(.footnote)
                    } else {
                        ForEach(logs) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(entry.filename)
                                        .font(.headline)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(entry.status)
                                        .font(.caption.bold())
                                        .foregroundStyle(entry.status.hasPrefix("Completado") ? .green : .orange)
                                }
                                HStack(spacing: 8) {
                                    Text(entry.formattedSize)
                                    if let speed = entry.speedMBps {
                                        Text(String(format: "· %.1f MB/s", speed))
                                    }
                                    Text("· \(entry.elapsedSeconds)s")
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)

                                if let sha = entry.sha256 {
                                    Text("SHA-256: \(sha.prefix(16))…")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }

                                Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    HStack {
                        Text("Historial de envíos")
                        Spacer()
                        Button("Actualizar") {
                            logs = TransferLogStore.load()
                        }
                        .font(.caption)
                    }
                }
            }
            .navigationTitle("WinDrop")
            .toolbar {
                if !logs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Limpiar") {
                            TransferLogStore.clear()
                            logs = []
                        }
                    }
                }
            }
            .onAppear {
                logs = TransferLogStore.load()
            }
        }
    }

    private func testConnection() async {
        isTesting = true
        testStatusMessage = nil
        defer { isTesting = false }

        guard let baseURL = WinDropConfig.normalizedBaseURL(host: pcHost, port: pcPort) else {
            testSucceeded = false
            testStatusMessage = "IP o nombre de PC inválido."
            return
        }

        let client = WinDropClient(
            baseURL: baseURL,
            token: pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        do {
            let pong = try await client.ping()
            testSucceeded = true
            testStatusMessage = "Conectado a \(pong.hostname) (guardado en Descargas\\WinDrop)"
        } catch {
            testSucceeded = false
            testStatusMessage = error.localizedDescription
        }
    }
}
