import asyncio
import json
from contextlib import asynccontextmanager
from unittest.mock import AsyncMock, call

import httpx
import pytest
from fastapi import WebSocketDisconnect
from fastapi.testclient import TestClient

from api import server
from api.audio import FRAME_BYTES, MAX_TURN_FRAMES, SILENCE_FRAMES

HEADERS = {"host": server.HOST, "origin": server.ORIGIN}


@pytest.mark.parametrize(
    "headers",
    [
        {},
        {"origin": "https://example.org", "host": server.HOST},
        {**HEADERS, "host": "example.org"},
        {**HEADERS, "origin": server.ORIGIN + "a"},
    ],
)
def test_browser_boundary(headers):
    client = TestClient(server.create_app("fixture"))
    with pytest.raises(WebSocketDisconnect), client.websocket_connect("/demo", headers=headers):
        pytest.fail("unexpected origin")


def test_bad_pair():
    client = TestClient(server.create_app("fixture"))
    with client.websocket_connect("/demo", headers=HEADERS) as socket:
        socket.send_text("wrong")
        with pytest.raises(WebSocketDisconnect):
            socket.receive_json()


def test_demo_socket(monkeypatch):
    from api.demo import utterances

    monkeypatch.setattr(server, "utterances", lambda: utterances(0.55))
    client = TestClient(server.create_app("fixture"))
    with client.websocket_connect("/demo", headers=HEADERS) as socket:
        socket.send_text("fixture")
        assert socket.receive_json() == {"status": "running"}
        assert socket.receive_json() == {
            "card": {
                "summary": "切替は火曜で確定。金曜は旧案。",
                "source": "切替の決定メモ",
                "url": "memo.html",
            }
        }
        assert socket.receive_json() == {
            "card": {
                "summary": "星空フェスの開催日は8月24日です。",
                "source": "星空フェス 開催案内",
                "url": "web-demo.html",
                "web": True,
            }
        }
        assert socket.receive_json() == {"status": "done"}


@pytest.mark.parametrize("mode", ["live", "projects"])
def test_demo_only_server_rejects_live_routes(mode):
    client = TestClient(server.create_app("fixture"))
    with client.websocket_connect(f"/{mode}", headers=HEADERS) as socket:
        socket.send_text("fixture")
        assert socket.receive_json() == {"status": "disconnected"}


def test_projects_socket_lists_folder_projects_after_pairing(monkeypatch, tmp_path):
    from api import projects

    @asynccontextmanager
    async def app_server(binary, *, experimental):
        assert binary == "fixture" and experimental
        yield "app-server"

    rpc = AsyncMock(
        side_effect=[
            {
                "data": [{"id": "empty", "name": "フォルダなし", "roots": []}],
                "nextCursor": "next",
            },
            {
                "data": [
                    {
                        "id": "migration",
                        "name": "移行メモ",
                        "roots": [{"path": "/fixtures/api"}, {"path": "/fixtures/docs"}],
                    }
                ],
                "nextCursor": None,
            },
        ]
    )
    monkeypatch.setattr(projects.shutil, "which", lambda name: "fixture")
    monkeypatch.setattr(projects, "app_server", app_server)
    monkeypatch.setattr(projects, "rpc", rpc)
    client = TestClient(server.create_app("fixture", local_model=tmp_path))

    with pytest.raises(WebSocketDisconnect):
        with client.websocket_connect(
            "/projects", headers={**HEADERS, "origin": "https://example.org"}
        ):
            pytest.fail("unexpected origin")
    with client.websocket_connect("/projects", headers=HEADERS) as socket:
        socket.send_text("wrong")
        with pytest.raises(WebSocketDisconnect):
            socket.receive_json()
    rpc.assert_not_awaited()

    with client.websocket_connect("/projects", headers=HEADERS) as socket:
        socket.send_text("fixture")
        assert socket.receive_json() == {
            "projects": [
                {
                    "id": "migration",
                    "name": "移行メモ",
                    "roots": ["/fixtures/api", "/fixtures/docs"],
                }
            ]
        }
    assert rpc.await_args_list == [
        call("app-server", 2, "project/list", {"cursor": None, "limit": 100}),
        call("app-server", 3, "project/list", {"cursor": "next", "limit": 100}),
    ]


def test_live_rejects_unknown_project_before_connecting_audio(monkeypatch, tmp_path):
    from api import live
    from api.connectors import Disconnected

    read = AsyncMock(side_effect=Disconnected)
    serve = AsyncMock()
    monkeypatch.setattr(server, "read_project", read)
    monkeypatch.setattr(live, "serve_live", serve)
    client = TestClient(server.create_app("fixture", local_model=tmp_path))
    with client.websocket_connect("/live", headers=HEADERS) as socket:
        socket.send_json({"pair": "wrong", "projectId": "missing"})
        with pytest.raises(WebSocketDisconnect):
            socket.receive_json()
    read.assert_not_awaited()

    with client.websocket_connect("/live", headers=HEADERS) as socket:
        socket.send_json({"pair": "fixture", "projectId": "missing"})
        assert socket.receive_json() == {"status": "projectUnavailable"}
    read.assert_awaited_once_with("missing")
    serve.assert_not_awaited()


@pytest.mark.parametrize(
    ("decision", "expected"),
    [
        ({"search": True, "topic": "請求書の締切"}, "card"),
        ({"search": False, "topic": ""}, "running"),
        ({"search": True, "topic": "別の案件"}, "searchError"),
        ({"search": True, "topic": "請求書の締切"}, "web-card"),
        (None, "disconnected"),
    ],
)
def test_local_live_route(monkeypatch, tmp_path, decision, expected):
    from api import live, local_audio
    from api.engine import Card, WebCard, topics
    from api.lm_studio import BASE_URL, MODEL, LMStudio
    from api.projects import Project

    question = "請求書の締切は金曜で間違いない？"
    assert not list(topics(question))
    speech = b"\x00\x10" * (FRAME_BYTES // 2)
    card = Card(
        "請求書の締切は金曜で確定。",
        "決定メモ",
        "https://docs.google.com/document/d/abc123_example/edit",
    )

    @asynccontextmanager
    async def recognizer(path):
        assert path == tmp_path

        async def recognize(pcm):
            assert pcm == speech + bytes(FRAME_BYTES * SILENCE_FRAMES)
            return question

        yield recognize

    def respond(request):
        if request.url.path == "/api/v1/models":
            models = [{"type": "llm", "key": MODEL, "loaded_instances": [{"id": "fixture"}]}]
            return httpx.Response(200, json={"models": models if decision is not None else []})
        assert request.url.path == "/v1/chat/completions"
        body = json.loads(request.content)
        assert body["model"] == "fixture"
        assert json.loads(body["messages"][1]["content"]) == {"utterance": question}
        assert body["response_format"]["type"] == "json_schema"
        return httpx.Response(
            200,
            json={
                "choices": [{"finish_reason": "stop", "message": {"content": json.dumps(decision)}}]
            },
        )

    @asynccontextmanager
    async def studio():
        async with httpx.AsyncClient(
            base_url=BASE_URL, transport=httpx.MockTransport(respond)
        ) as client:
            judge = LMStudio(client, MODEL)
            await judge.connect()
            yield judge

    monkeypatch.delenv("OPENAI_API_KEY", raising=False)
    monkeypatch.setattr(local_audio, "local_recognizer", recognizer)
    monkeypatch.setattr(live, "lm_studio", studio)
    monkeypatch.setattr(live.shutil, "which", lambda name: "fixture")
    monkeypatch.setattr(live.CodexSearch, "connect", AsyncMock())
    find = AsyncMock(return_value=None if expected == "web-card" else card)
    web_find = AsyncMock(return_value=WebCard(card.summary, "開催案内", "https://example.org/info"))
    monkeypatch.setattr(live.WebSearch, "find", web_find)
    monkeypatch.setattr(live.CodexSearch, "find", find)
    project = Project("billing", "経理", ("/fixtures/billing",)) if expected == "card" else None
    read = AsyncMock(return_value=project)
    monkeypatch.setattr(server, "read_project", read)

    with TestClient(server.create_app("fixture", local_model=tmp_path)) as client:
        with client.websocket_connect("/live", headers=HEADERS) as socket:
            if project:
                socket.send_json({"pair": "fixture", "projectId": project.id})
            else:
                socket.send_text("fixture")
            if expected == "disconnected":
                assert socket.receive_json() == {"status": expected}
            else:
                startup = {"status": "running"}
                if project:
                    startup["projectName"] = project.name
                assert socket.receive_json() == startup
                socket.send_bytes(speech)
                for _ in range(SILENCE_FRAMES):
                    socket.send_bytes(bytes(FRAME_BYTES))
                assert socket.receive_json() == {
                    "status": "running" if expected in ("card", "web-card") else expected
                }
                if expected in ("card", "web-card"):
                    shown = socket.receive_json()["card"]
                    assert shown["summary"] == card.summary
                    assert ("web" in shown) == (expected == "web-card")

    if project:
        read.assert_awaited_once_with(project.id)
    else:
        read.assert_not_awaited()
    if expected in ("card", "web-card"):
        find.assert_awaited_once_with("請求書の締切")
    else:
        find.assert_not_awaited()
    if expected == "web-card":
        web_find.assert_awaited_once_with("請求書の締切")
    else:
        web_find.assert_not_awaited()


def test_local_audio_keeps_latest_complete_turn():
    from api.local_audio import LocalAudio

    async def run():
        frame = b"\x00\x10" * (FRAME_BYTES // 2)
        recognize = AsyncMock(return_value="切替は火曜で間違いない？")
        audio = LocalAudio(recognize)
        await audio.append(frame)
        for _ in range(SILENCE_FRAMES):
            await audio.append(bytes(FRAME_BYTES))
        await audio.append(frame)
        for _ in range(MAX_TURN_FRAMES - 1):
            await audio.append(frame)

        assert await anext(audio.finals()) == recognize.return_value
        recognize.assert_awaited_once_with(frame * MAX_TURN_FRAMES)

    asyncio.run(run())


@pytest.mark.parametrize("bad", [{"web": False}, {"topic": "検索語"}])
def test_demo_rejects_client_messages_after_pairing(bad):
    client = TestClient(server.create_app("fixture"))
    with client.websocket_connect("/demo", headers=HEADERS) as socket:
        socket.send_text("fixture")
        assert socket.receive_json() == {"status": "running"}
        socket.send_json(bad)
        with pytest.raises(WebSocketDisconnect):
            socket.receive_json()
