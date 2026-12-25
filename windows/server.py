from __future__ import annotations

import argparse
import asyncio
import hashlib
import hmac
import json
import os
import re
import secrets
import shutil
import socket
import sys
import threading
import time
import uuid
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import uvicorn
from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request, WebSocket, WebSocketDisconnect
from pydantic import BaseModel, Field

DEFAULT_PORT = 8765
CHUNK_SIZE_BYTES = 8 * 1024 * 1024  # 8 MB
MAX_CHUNK_BYTES = 16 * 1024 * 1024  # safety ceiling per PUT
BASE_DIR = Path(__file__).resolve().parent
CONFIG_PATH = BASE_DIR / "config.json"
DOWNLOADS_DIR = Path.home() / "Downloads" / "WinDrop"
INCOMPLETE_DIR = DOWNLOADS_DIR / ".incomplete"

WINDOWS_RESERVED_NAMES = {
    "CON", "PRN", "AUX", "NUL",
    *(f"COM{i}" for i in range(1, 10)),
    *(f"LPT{i}" for i in range(1, 10)),
}


def load_or_create_token() -> str:
    env_token = os.environ.get("WINDROP_TOKEN", "").strip()
    if env_token:
        return env_token

    if CONFIG_PATH.exists():
        try:
            data = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
            token = str(data.get("token", "")).strip()
            if token:
                return token
        except Exception:
            pass

    token = secrets.token_hex(4).upper()  # 8-char hex pairing code, easy to enter on iPhone
    CONFIG_PATH.write_text(
        json.dumps({"token": token}, indent=2),
        encoding="utf-8",
    )
    return token


def sanitize_filename(raw_name: str) -> str:
    name = raw_name.replace("\\", "/").split("/")[-1]
    name = re.sub(r'[\x00-\x1f<>:"/\\|?*]', "_", name)
    name = name.strip(" .")
    if not name:
        name = "archivo.bin"

    stem = Path(name).stem
    suffix = Path(name).suffix
    if stem.upper() in WINDOWS_RESERVED_NAMES:
        stem = f"_{stem}"
        name = f"{stem}{suffix}"

    if len(name) > 180:
        name = f"{stem[: 180 - len(suffix)]}{suffix}"
    return name


def unique_destination_path(directory: Path, filename: str) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    candidate = directory / filename
    if not candidate.exists():
        return candidate

    stem = candidate.stem
    suffix = candidate.suffix
    counter = 1
    while True:
        alt = directory / f"{stem} ({counter}){suffix}"
        if not alt.exists():
            return alt
        counter += 1


def detect_local_ips() -> list[str]:
    ips: list[str] = []
    try:
        hostname = socket.gethostname()
        for info in socket.getaddrinfo(hostname, None, socket.AF_INET):
            ip = info[4][0]
            if not ip.startswith("127.") and not ip.startswith("169.254.") and ip not in ips:
                ips.append(ip)
    except Exception:
        pass
    return ips


@dataclass
class TransferSession:
    transfer_id: str
    filename: str
    expected_size: int
    mime_type: str
    status: str  # pending | accepted | rejected | completed | cancelled
    part_path: Path
    bytes_received: int = 0
    created_at: float = field(default_factory=time.time)
    hasher: Any = field(default_factory=hashlib.sha256)
    saved_path: Path | None = None
    sha256: str | None = None
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)


class TransferRequestPayload(BaseModel):
    filename: str = Field(..., min_length=1, max_length=512)
    size: int = Field(..., ge=0)
    mime_type: str | None = Field(default="application/octet-stream")


class CompleteRequestPayload(BaseModel):
    sha256: str = Field(..., min_length=64, max_length=64)


class WinDropServerState:
    def __init__(self, token: str, auto_accept: bool) -> None:
        self.token = token
        self.auto_accept = auto_accept
        self.transfers: dict[str, TransferSession] = {}
        self.ws_clients: set[WebSocket] = set()
        self.loop: asyncio.AbstractEventLoop | None = None
        DOWNLOADS_DIR.mkdir(parents=True, exist_ok=True)
        INCOMPLETE_DIR.mkdir(parents=True, exist_ok=True)

    def verify_token(self, provided: str | None) -> bool:
        if not provided:
            return False
        return hmac.compare_digest(provided.strip(), self.token)

    def latest_pending(self) -> TransferSession | None:
        pending = [s for s in self.transfers.values() if s.status == "pending"]
        if not pending:
            return None
        return max(pending, key=lambda s: s.created_at)

    async def apply_decision(self, transfer_id: str, decision: str, source: str) -> bool:
        session = self.transfers.get(transfer_id)
        if not session or session.status != "pending":
            return False

        if decision == "accept":
            session.status = "accepted"
            print(f"[WinDrop] Transferencia {transfer_id[:8]} ({session.filename}) ACEPTADA desde {source}.")
            await self.broadcast(
                {
                    "type": "progress",
                    "transfer_id": transfer_id,
                    "filename": session.filename,
                    "bytes_received": session.bytes_received,
                    "expected_size": session.expected_size,
                    "percent": 0,
                }
            )
            return True
        if decision == "reject":
            session.status = "rejected"
            session.part_path.unlink(missing_ok=True)
            print(f"[WinDrop] Transferencia {transfer_id[:8]} ({session.filename}) RECHAZADA desde {source}.")
            await self.broadcast(
                {
                    "type": "cancelled",
                    "transfer_id": transfer_id,
                    "reason": "rejected",
                }
            )
            return True
        return False

    async def broadcast(self, event: dict[str, Any]) -> None:
        if not self.ws_clients:
            return
        dead: list[WebSocket] = []
        for ws in list(self.ws_clients):
            try:
                await ws.send_json(event)
            except Exception:
                dead.append(ws)
        for ws in dead:
            self.ws_clients.discard(ws)


PAIRING_TOKEN = load_or_create_token()
# Fase 3: aprobación manual por defecto (consola o Dynamic Island de PC).
AUTO_ACCEPT = os.environ.get("WINDROP_AUTO_ACCEPT", "0") == "1"
state = WinDropServerState(token=PAIRING_TOKEN, auto_accept=AUTO_ACCEPT)

app = FastAPI(title="WinDrop Server", version="3.0.0")


@app.on_event("startup")
async def on_startup() -> None:
    state.loop = asyncio.get_running_loop()


def require_token(
    authorization: str | None = Header(default=None),
    x_windrop_token: str | None = Header(default=None),
) -> None:
    candidate: str | None = None
    if x_windrop_token:
        candidate = x_windrop_token
    elif authorization and authorization.lower().startswith("bearer "):
        candidate = authorization[7:]

    if not state.verify_token(candidate):
        raise HTTPException(status_code=401, detail="Token de emparejamiento inválido o faltante.")


@app.get("/api/ping", dependencies=[Depends(require_token)])
async def ping() -> dict[str, Any]:
    return {
        "status": "ok",
        "service": "WinDrop",
        "phase": 3,
        "hostname": socket.gethostname(),
        "auto_accept": state.auto_accept,
        "save_dir": str(DOWNLOADS_DIR),
    }


@app.post("/api/request", dependencies=[Depends(require_token)])
async def create_transfer_request(payload: TransferRequestPayload) -> dict[str, Any]:
    transfer_id = uuid.uuid4().hex
    safe_name = sanitize_filename(payload.filename)
    part_path = INCOMPLETE_DIR / f"{transfer_id}.part"
    part_path.parent.mkdir(parents=True, exist_ok=True)
    part_path.write_bytes(b"")

    initial_status = "accepted" if state.auto_accept else "pending"
    session = TransferSession(
        transfer_id=transfer_id,
        filename=safe_name,
        expected_size=payload.size,
        mime_type=payload.mime_type or "application/octet-stream",
        status=initial_status,
        part_path=part_path,
    )
    state.transfers[transfer_id] = session

    size_mb = payload.size / (1024 * 1024)
    print(f"[WinDrop] Solicitud {transfer_id[:8]}: {safe_name} ({size_mb:.2f} MB) -> {initial_status}")
    if initial_status == "pending":
        print("          >> Acepta/Rechaza en la Dynamic Island de PC o escribe 'a' / 'r' + Enter en esta consola.")

    await state.broadcast(
        {
            "type": "incoming_request",
            "transfer_id": transfer_id,
            "filename": safe_name,
            "size": payload.size,
            "mime_type": session.mime_type,
            "status": initial_status,
        }
    )

    return {
        "transfer_id": transfer_id,
        "filename": safe_name,
        "status": initial_status,
        "chunk_size": CHUNK_SIZE_BYTES,
    }


@app.get("/api/status/{transfer_id}", dependencies=[Depends(require_token)])
async def get_transfer_status(transfer_id: str) -> dict[str, Any]:
    session = state.transfers.get(transfer_id)
    if not session:
        raise HTTPException(status_code=404, detail="Transferencia no encontrada.")

    return {
        "transfer_id": session.transfer_id,
        "filename": session.filename,
        "status": session.status,
        "bytes_received": session.bytes_received,
        "expected_size": session.expected_size,
    }


@app.put("/api/upload/{transfer_id}", dependencies=[Depends(require_token)])
async def upload_chunk(
    transfer_id: str,
    request: Request,
    offset: int = Query(..., ge=0),
) -> dict[str, Any]:
    session = state.transfers.get(transfer_id)
    if not session:
        raise HTTPException(status_code=404, detail="Transferencia no encontrada.")

    if session.status != "accepted":
        raise HTTPException(
            status_code=403,
            detail=f"La transferencia no está aprobada (estado actual: {session.status}).",
        )

    chunk = await request.body()
    if len(chunk) > MAX_CHUNK_BYTES:
        raise HTTPException(status_code=413, detail="El trozo supera el tamaño máximo permitido.")

    async with session.lock:
        if offset != session.bytes_received:
            raise HTTPException(
                status_code=409,
                detail={
                    "message": "Offset desincronizado.",
                    "expected_offset": session.bytes_received,
                },
            )

        if offset + len(chunk) > session.expected_size:
            raise HTTPException(
                status_code=413,
                detail="La subida supera el tamaño anunciado en /api/request.",
            )

        if chunk:
            with session.part_path.open("ab") as fh:
                fh.write(chunk)
            session.hasher.update(chunk)
            session.bytes_received += len(chunk)

    percent = (
        int((session.bytes_received / session.expected_size) * 100)
        if session.expected_size > 0
        else 100
    )
    await state.broadcast(
        {
            "type": "progress",
            "transfer_id": transfer_id,
            "filename": session.filename,
            "bytes_received": session.bytes_received,
            "expected_size": session.expected_size,
            "percent": percent,
        }
    )

    return {
        "transfer_id": transfer_id,
        "bytes_received": session.bytes_received,
        "expected_size": session.expected_size,
        "percent": percent,
    }


@app.post("/api/complete/{transfer_id}", dependencies=[Depends(require_token)])
async def complete_transfer(
    transfer_id: str,
    payload: CompleteRequestPayload,
) -> dict[str, Any]:
    session = state.transfers.get(transfer_id)
    if not session:
        raise HTTPException(status_code=404, detail="Transferencia no encontrada.")

    if session.status != "accepted":
        raise HTTPException(
            status_code=403,
            detail=f"La transferencia no se puede completar (estado: {session.status}).",
        )

    async with session.lock:
        if not session.part_path.exists():
            raise HTTPException(status_code=500, detail="Archivo temporal .part no encontrado.")

        actual_size = session.part_path.stat().st_size
        if actual_size != session.expected_size or session.bytes_received != session.expected_size:
            raise HTTPException(
                status_code=422,
                detail=f"Tamaño incompleto: recibidos {actual_size} de {session.expected_size} bytes.",
            )

        actual_sha256 = session.hasher.hexdigest().lower()
        expected_sha256 = payload.sha256.strip().lower()
        if not hmac.compare_digest(actual_sha256, expected_sha256):
            session.status = "cancelled"
            session.part_path.unlink(missing_ok=True)
            await state.broadcast(
                {
                    "type": "cancelled",
                    "transfer_id": transfer_id,
                    "reason": "sha256_mismatch",
                }
            )
            raise HTTPException(
                status_code=422,
                detail=f"SHA-256 no coincide. Esperado {expected_sha256}, recibido {actual_sha256}.",
            )

        dest_path = unique_destination_path(DOWNLOADS_DIR, session.filename)
        shutil.move(str(session.part_path), str(dest_path))
        session.status = "completed"
        session.saved_path = dest_path
        session.sha256 = actual_sha256

    elapsed = max(0.001, time.time() - session.created_at)
    speed_mb_s = (session.expected_size / (1024 * 1024)) / elapsed
    print(
        f"[WinDrop] COMPLETADO {dest_path.name} "
        f"({session.expected_size / (1024 * 1024):.2f} MB en {elapsed:.1f}s · {speed_mb_s:.1f} MB/s)\n"
        f"          SHA-256 OK: {actual_sha256}\n"
        f"          Guardado en: {dest_path}"
    )

    await state.broadcast(
        {
            "type": "completed",
            "transfer_id": transfer_id,
            "filename": dest_path.name,
            "saved_path": str(dest_path),
            "size": session.expected_size,
            "sha256": actual_sha256,
        }
    )

    return {
        "status": "completed",
        "transfer_id": transfer_id,
        "filename": dest_path.name,
        "saved_path": str(dest_path),
        "size": session.expected_size,
        "sha256": actual_sha256,
    }


@app.post("/api/cancel/{transfer_id}", dependencies=[Depends(require_token)])
async def cancel_transfer(transfer_id: str) -> dict[str, Any]:
    session = state.transfers.get(transfer_id)
    if not session:
        raise HTTPException(status_code=404, detail="Transferencia no encontrada.")

    async with session.lock:
        if session.status != "completed":
            session.status = "cancelled"
            session.part_path.unlink(missing_ok=True)

    await state.broadcast(
        {
            "type": "cancelled",
            "transfer_id": transfer_id,
            "reason": "client_cancelled",
        }
    )
    return {"status": "cancelled", "transfer_id": transfer_id}


@app.websocket("/ws")
async def websocket_endpoint(websocket: WebSocket) -> None:
    # Seguridad obligatoria: solo 127.0.0.1, con token y sin header Origin de navegador.
    client_host = websocket.client.host if websocket.client else ""
    origin = websocket.headers.get("origin")
    token = websocket.query_params.get("token") or websocket.headers.get("x-windrop-token")

    if client_host != "127.0.0.1" or origin is not None or not state.verify_token(token):
        await websocket.close(code=1008)
        return

    await websocket.accept()
    state.ws_clients.add(websocket)
    print(f"[WinDrop] Isla de PC conectada por WebSocket ({len(state.ws_clients)} cliente(s)).")

    # Si ya había una solicitud pendiente al conectar la isla, enviarla de inmediato.
    pending = state.latest_pending()
    if pending:
        await websocket.send_json(
            {
                "type": "incoming_request",
                "transfer_id": pending.transfer_id,
                "filename": pending.filename,
                "size": pending.expected_size,
                "mime_type": pending.mime_type,
                "status": pending.status,
            }
        )

    try:
        while True:
            msg = await websocket.receive_json()
            if msg.get("type") == "decision":
                tid = str(msg.get("transfer_id", ""))
                decision = str(msg.get("decision", ""))
                await state.apply_decision(tid, decision, source="Isla de PC")
    except WebSocketDisconnect:
        pass
    finally:
        state.ws_clients.discard(websocket)
        print(f"[WinDrop] Isla de PC desconectada ({len(state.ws_clients)} cliente(s)).")


def start_console_decision_thread() -> None:
    if not sys.stdin or not sys.stdin.isatty():
        return

    def _reader() -> None:
        while True:
            try:
                line = sys.stdin.readline()
                if not line:
                    break
                cmd = line.strip().lower()
                if cmd not in ("a", "accept", "aceptar", "s", "si", "r", "reject", "rechazar", "n", "no"):
                    continue
                pending = state.latest_pending()
                if not pending or not state.loop:
                    print("[WinDrop] No hay ninguna transferencia pendiente.")
                    continue
                decision = "accept" if cmd in ("a", "accept", "aceptar", "s", "si") else "reject"
                asyncio.run_coroutine_threadsafe(
                    state.apply_decision(pending.transfer_id, decision, source="Consola"),
                    state.loop,
                )
            except Exception:
                break

    t = threading.Thread(target=_reader, daemon=True)
    t.start()


def main() -> None:
    parser = argparse.ArgumentParser(description="Servidor local de WinDrop (puerto 8765)")
    parser.add_argument("--host", default="0.0.0.0", help="Dirección de escucha (default: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help="Puerto HTTP (default: 8765)")
    parser.add_argument(
        "--auto-accept",
        action="store_true",
        help="Aceptar transferencias automáticamente sin pedir confirmación.",
    )
    args = parser.parse_args()

    state.auto_accept = args.auto_accept
    ips = detect_local_ips()

    print("=" * 60)
    print("  WinDrop Server (Fase 3: Aceptar/Rechazar + Dynamic Island)")
    print("=" * 60)
    print(f"  Carpeta destino : {DOWNLOADS_DIR}")
    print(f"  Puerto          : {args.port}")
    print(f"  IPs locales     : {', '.join(ips) if ips else 'No detectadas'}")
    print(f"  Código (Token)  : {state.token}")
    print(f"  Aprobación      : {'AUTO' if state.auto_accept else 'MANUAL (Isla de PC / Consola [a/r])'}")
    print("=" * 60)

    if not state.auto_accept:
        start_console_decision_thread()

    uvicorn.run(app, host=args.host, port=args.port, log_level="info")


if __name__ == "__main__":
    main()
