# WinDrop (`windrop-suite`)

AirDrop local de iPhone a Windows por Wi-Fi, siguiendo la **guía maestra v2** (App Intent en segundo plano con `LongRunningIntent` en iOS 27, sin Share Extension ni App Group).

> **Estado actual: Fase 2 (Envío real con verificación SHA-256)**
> - **Fase 1:** Superada en iPhone real con SideStore + iOS 27 + Dynamic Island (>30 s hasta 120 s con video grande).
> - **Fase 2:** Servidor FastAPI en `windows/server.py` + subida real por trozos de 8 MB desde iOS con verificación SHA-256.

---

## Estructura del repositorio

```text
windrop-suite/
├── .github/
│   └── workflows/
│       └── build-ipa.yml          # Compila WinDrop.ipa en xcode-27 y lo publica directo en Releases
├── ios/
│   ├── project.yml                # XcodeGen (target y scheme: WinDropApp, iOS 27.0)
│   └── WinDropApp/
│       ├── WinDropApp.swift
│       ├── WinDropConfig.swift
│       ├── WinDropClient.swift
│       ├── EnviarAPCIntent.swift  # Subida real 8 MB + reintentos + SHA-256 streaming
│       ├── TransferLogStore.swift
│       └── ContentView.swift      # Ajustes IP/token, "Probar conexión" e historial
├── windows/
│   ├── server.py                  # Servidor FastAPI (puerto 8765, Descargas\WinDrop)
│   ├── requirements.txt
│   ├── setup-firewall.ps1         # Regla de Firewall TCP 8765 solo en red Privada
│   └── start.bat
└── README.md
```

---

## Cómo probar la Fase 2

### 1. Instalar el nuevo `WinDrop.ipa` (descarga directa sin `.zip`)
1. Descarga `WinDrop.ipa` directamente desde **Releases → `WinDrop Latest Build`** en GitHub (sin descomprimir nada).
2. Instálalo en tu iPhone con **SideStore** (reemplazando la versión de Fase 1).

### 2. Iniciar el servidor en Windows
```powershell
cd windows
pip install -r requirements.txt
python server.py
```
Al arrancar te mostrará:
- Tus **IPs locales** (ej. `192.168.1.40`)
- Tu **Código de emparejamiento (Token)** (guardado en `windows/config.json`)
- La carpeta de destino (`Descargas\WinDrop`)

> Si Windows bloquea la conexión desde el iPhone, ejecuta `windows\setup-firewall.ps1` como Administrador para abrir el puerto `8765` únicamente en redes **Privadas**.

### 3. Configurar y probar conexión en el iPhone
1. Abre **WinDrop** en el iPhone.
2. Introduce la **IP de tu PC** y el **Código de emparejamiento**.
3. Toca **Probar conexión** (acepta el permiso de **Red local** si iOS lo pide). Debería salir en verde: `Conectado a <TU-PC>`.

### 4. Enviar un video real (criterio de aprobación de Fase 2)
1. En **Fotos**, elige un **video grande** → **Compartir** → **Enviar a PC**.
2. Mira el progreso real (`%`, MB enviados y velocidad en `MB/s`) en la **Dynamic Island**.
3. Al terminar, verifica:
   - El video aparece en `Descargas\WinDrop`.
   - En la consola de `server.py` y en el historial de WinDrop aparece **SHA-256 OK** (el servidor verifica tamaño exacto y hash SHA-256 antes de renombrar el `.part`).
   - Compara tamaño/calidad del archivo recibido con el original en Fotos.

---

## Siguiente paso

Cuando confirmes que el video llega a `Descargas\WinDrop` con el mismo SHA-256, pasaremos a la **Fase 3** (aceptar/rechazar desde consola y luego desde tu Dynamic Island de PC por WebSocket `127.0.0.1`).
