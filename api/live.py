import asyncio
import shutil
from dataclasses import asdict

from fastapi import WebSocket, WebSocketDisconnect

from .channel import receive
from .codex import Disconnected, check_login
from .engine import Session
from .lm_studio import lm_studio
from .local_audio import LocalAudio, Recognize
from .projects import Project
from .web import WebSearch


async def serve_live(ws: WebSocket, *, recognize: Recognize, project: Project | None = None):
    binary = shutil.which("codex")
    if not binary:
        await ws.send_json({"status": "disconnected"})
        return
    session = Session(WebSearch(binary))

    async def searching():
        await ws.send_json({"status": "running", "searching": True})

    async def lookup(line: str):
        try:
            topic = await judge.topic(line)
            card = await session.accept_topic(topic, on_search=searching) if topic else None
        except Disconnected:
            raise
        except Exception:
            await ws.send_json({"status": "searchError"})
        else:
            await ws.send_json({"status": "running"})
            if card:
                await ws.send_json({"card": asdict(card)})

    try:
        async with lm_studio() as judge, asyncio.TaskGroup() as tasks:
            await check_login(binary)
            adapter = LocalAudio(recognize)

            async def consume():
                pending = None
                async for line in adapter.finals():
                    if pending is None or pending.done():
                        pending = tasks.create_task(lookup(line))
                    del line

            tasks.create_task(consume())
            startup = {"status": "running"}
            if project is not None:
                startup["projectName"] = project.name
            await ws.send_json(startup)
            await receive(ws, adapter.append)
    except* WebSocketDisconnect:
        pass
    except* Disconnected:
        await ws.send_json({"status": "disconnected"})
