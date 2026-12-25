import SwiftUI

struct ContentView: View {
    @AppStorage("pc_host") private var pcHost = ""
    @AppStorage("pairing_code") private var pairingCode = ""
    @State private var logs: [TransferLogEntry] = TransferLogStore.load()

    var body: some View {
        NavigationStack {
            List {
                Section("Estado: Fase 1 (Prueba de fuego)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Esta compilación valida LongRunningIntent en iOS 27 con SideStore.")
                            .font(.subheadline)
                        Text("Al compartir un video con el atajo \"Enviar a PC\", el intent simulará 2 minutos (120 s) de progreso en la Dynamic Island sin cargar el video en memoria.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section("Cómo probar") {
                    Label("1. Abre Atajos y crea \"Enviar a PC\".", systemImage: "1.circle")
                    Label("2. Activa \"Mostrar en la hoja de compartir\".", systemImage: "2.circle")
                    Label("3. Añade la acción \"Enviar a PC\" de WinDrop y pásale Entrada del atajo.", systemImage: "3.circle")
                    Label("4. En Fotos elige un video grande > Compartir > Enviar a PC.", systemImage: "4.circle")
                }
                .font(.footnote)

                Section("Ajustes de PC (activos en Fase 2)") {
                    TextField("IP o nombre de la PC (ej. 192.168.1.50)", text: $pcHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Código de emparejamiento", text: $pairingCode)
                }

                Section {
                    if logs.isEmpty {
                        Text("Aún no hay ejecuciones registradas.")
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
                                        .foregroundStyle(entry.status == "Completado" ? .green : .orange)
                                }
                                Text("Tamaño: \(entry.formattedSize) · URL en disco: \(entry.hasFileURL ? "Sí" : "No")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text("Duración: \(entry.elapsedSeconds)s / \(entry.targetSeconds)s · \(entry.timestamp.formatted(date: .omitted, time: .standard))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    HStack {
                        Text("Historial de pruebas")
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
}
