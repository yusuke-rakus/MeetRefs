"""Receive binary audio or detect a paired WebSocket disconnect."""

from collections.abc import Awaitable, Callable

from fastapi import WebSocket, WebSocketDisconnect


async def receive(
    ws: WebSocket,
    audio: Callable[[bytes], Awaitable[None]] | None = None,
):
    while True:
        message = await ws.receive()
        if message["type"] == "websocket.disconnect":
            raise WebSocketDisconnect(message["code"])
        if message.get("bytes") is not None and audio is not None:
            await audio(message["bytes"])
            continue
        raise ValueError("Unexpected WebSocket frame")
