import asyncio
import base64
import hashlib
import hmac
import json
import os
from contextlib import asynccontextmanager
from dataclasses import asdict
from pathlib import Path

import uvicorn
from fastapi import FastAPI, WebSocket, WebSocketDisconnect

from .codex import Disconnected
from .projects import list_projects, read_project, valid_project_id

ROOT = Path(__file__).resolve().parents[1]
PUBLIC = json.loads((ROOT / "public/manifest.json").read_text())["key"]
ID = (
    hashlib.sha256(base64.b64decode(PUBLIC))
    .hexdigest()[:32]
    .translate(str.maketrans("0123456789abcdef", "abcdefghijklmnop"))
)
ORIGIN = "chrome-extension://" + ID
HOST = "127.0.0.1:8765"


def asr_path() -> Path:
    return Path(os.getenv("MEET_ASR_MODEL_PATH") or ROOT / ".local/qwen3-asr").expanduser()


def create_app(pair: str, *, local_model: Path | None = None):
    @asynccontextmanager
    async def lifespan(app: FastAPI):
        from .local_audio import local_recognizer

        async with local_recognizer(local_model or asr_path()) as recognize:
            app.state.recognize = recognize
            yield

    app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)

    @app.websocket("/{mode}")
    async def session(ws: WebSocket, mode: str):
        if (
            ws.headers.getlist("origin") != [ORIGIN]
            or ws.headers.getlist("host") != [HOST]
            or mode not in ("live", "projects")
        ):
            await ws.close(code=1008)
            return
        await ws.accept()
        try:
            async with asyncio.timeout(3):
                supplied = await ws.receive_text()
            project_id = None
            if mode == "live" and supplied.startswith("{"):
                start = json.loads(supplied)
                if (
                    not isinstance(start, dict)
                    or set(start) != {"pair", "projectId"}
                    or not isinstance(start["pair"], str)
                    or not valid_project_id(start["projectId"])
                ):
                    await ws.close(code=1008)
                    return
                supplied, project_id = start["pair"], start["projectId"]
            if not pair or not hmac.compare_digest(pair.encode(), supplied.encode()):
                await ws.close(code=1008)
                return
            if mode == "projects":
                try:
                    projects = await list_projects()
                except Disconnected:
                    await ws.send_json({"status": "disconnected"})
                else:
                    await ws.send_json({"projects": [asdict(project) for project in projects]})
            else:
                from .live import serve_live

                project = None
                if project_id is not None:
                    try:
                        project = await read_project(project_id)
                    except Disconnected:
                        await ws.send_json({"status": "projectUnavailable"})
                        await ws.close()
                        return
                await serve_live(ws, recognize=app.state.recognize, project=project)
            await ws.close()
        except WebSocketDisconnect:
            pass
        except Exception:
            # Never forward exception bodies, provider payloads or validation errors.
            try:
                await ws.close(code=1011)
            except Exception:
                pass

    return app


def live_server() -> uvicorn.Server:
    pair_file = ROOT / ".local/pair"
    if not pair_file.is_file():
        raise SystemExit("先に mise run build を実行してください")
    config = uvicorn.Config(
        create_app(pair_file.read_text(), local_model=asr_path()),
        host="127.0.0.1",
        port=8765,
        access_log=False,
        proxy_headers=False,
        ws_max_size=16384,
        ws_per_message_deflate=False,
        log_level="info",
    )
    return uvicorn.Server(config)


if __name__ == "__main__":
    live_server().run()
