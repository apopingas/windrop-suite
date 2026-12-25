# WinDrop (`windrop-suite`)

AirDrop local de iPhone a Windows por Wi-Fi, siguiendo la **guía maestra v2** (App Intent en segundo plano con `LongRunningIntent` en iOS 27, sin Share Extension ni App Group).

> **Estado actual: Fase 1 (Prueba de fuego)**
> Solo se ha implementado la app iOS con un intent que recibe un video y simula 2 minutos de progreso en la Dynamic Island. La carpeta `windows/` queda vacía hasta confirmar la Fase 1.

---

## Estructura del repositorio

```text
windrop-suite/
├── .github/
│   └── workflows/
│       └── build-ipa.yml      # Compila WinDrop.ipa sin firma en runs-on: xcode-27
├── ios/
│   ├── project.yml            # Configuración de XcodeGen (target y scheme: WinDropApp, iOS 27.0)
│   └── WinDropApp/
│       ├── WinDropApp.swift
│       ├── ContentView.swift
│       ├── EnviarAPCIntent.swift
│       └── TransferLogStore.swift
├── windows/                   # Vacía hasta la Fase 2
└── README.md
```

---

## Validación de `LongRunningIntent` (iOS 27 / WWDC26 sesión 345)

Se validó el diseño contra la documentación oficial de Apple (`developer.apple.com/documentation/appintents/longrunningintent`) y la sesión 345 de WWDC26:

- `LongRunningIntent` refina `ProgressReportingIntent` y `AppIntent`, permitiendo superar el límite estándar de 30 segundos en segundo plano.
- El trabajo se ejecuta dentro de `try await performBackgroundTask { ... }`.
- Actualizar `progress` (`totalUnitCount`, `completedUnitCount`, `localizedDescription`, `localizedAdditionalDescription`) con frecuencia es obligatorio: actúa como *heartbeat* para mantener viva la extensión de ejecución y alimenta automáticamente la **Live Activity** gestionada por el sistema en la Dynamic Island y pantalla de bloqueo.
- `EnviarAPC` inspecciona únicamente `file.fileURL` para obtener el tamaño del archivo sin cargar el video en memoria.
- Se incluyen en `Info.plist`: `NSSupportsLiveActivities`, `NSLocalNetworkUsageDescription` y `NSAppTransportSecurity.NSAllowsLocalNetworking`.

---

## Pasos de prueba (Fase 1)

### 1. Compilar y descargar el IPA
1. Abre la pestaña **Actions** del repositorio en GitHub.
2. Entra a la ejecución más reciente de **Build Unsigned IPA** (o ejecútalo manualmente con **Run workflow**).
3. Descarga el artefacto **`WinDrop-IPA`** y descomprímelo para obtener `WinDrop.ipa`.

### 2. Instalar con SideStore
1. Instala `WinDrop.ipa` en tu iPhone (iOS 27+, idealmente iPhone 14 Pro o posterior para ver la Dynamic Island) usando **SideStore**.
2. Abre **WinDrop** una vez para que iOS registre el App Intent.

> **Aviso sobre SideStore:** Desde el 25 de diciembre de 2026 hay reportes de que Apple rechaza inicios de sesión de herramientas de sideload (errores `-20970` y `-29004`). Si aparecen, **no insistas** (la cuenta podría bloquearse) y actualiza la herramienta antes de reintentar.

### 3. Crear el atajo "Enviar a PC" (una sola vez)
1. Abre la app **Atajos** en el iPhone y crea un atajo nuevo llamado **`Enviar a PC`**.
2. Toca la información del atajo (`i` / detalles) y activa **Mostrar en la hoja de compartir**, aceptando **medios y archivos**.
3. Añade la acción **Enviar a PC** de **WinDrop**.
4. En el parámetro **Archivo**, selecciona **Entrada del atajo** (sin añadir acciones de conversión).
5. En **Fotos**, abre la hoja de **Compartir**, toca **Editar acciones** y añade **Enviar a PC** a favoritos.

### 4. Ejecutar la prueba de fuego (criterio de aprobación de Fase 1)
1. En **Fotos**, selecciona un **video grande** y toca **Compartir > Enviar a PC**.
2. Verifica que:
   - El intent arranca sin abrir la app en primer plano.
   - Aparece la Live Activity en la **Dynamic Island** mostrando el progreso (`0%` hasta `100%`).
   - Supera sin cortarse los **30 segundos** y completa los **120 segundos (2 minutos)**.
3. Abre **WinDrop** y revisa el **Historial de pruebas**: debería mostrar el nombre del archivo, tamaño, `URL en disco: Sí`, `Duración: ~120s / 120s` y estado **Completado**.

---

## Siguiente paso

Cuando confirmes que la Fase 1 funciona correctamente en tu iPhone con SideStore, pasaremos a la **Fase 2** (servidor FastAPI en `windows/` + subida real por trozos de 8 MB con verificación SHA-256).
