import asyncio
import json
import sys
from unittest.mock import AsyncMock

import pytest

from api.engine import Card, Session
from api.web import WebSearch, cited_card

TOPIC = "東京タワーの高さ"
URL = "https://events.example.org/guide"
SUMMARY = "東京タワーの高さは333メートルです。"
CARD = Card(SUMMARY, "施設案内", URL)


def event(kind, **fields):
    return {"type": "item.completed", "item": {"type": kind, **fields}}


def events(url=URL, summary=SUMMARY):
    return [
        event(
            "web_search", action={"type": "search"}, results=[{"url": url, "title": CARD.source}]
        ),
        event(
            "agent_message",
            text=json.dumps({"summary": summary, "source": "モデルの出典名", "url": url}),
        ),
        {"type": "turn.completed"},
    ]


def lines(rows):
    return "\n".join(json.dumps(row) for row in rows).encode()


def result(url=URL, summary=SUMMARY):
    return lines(events(url, summary))


def test_send_only_the_confirmed_topic_to_codex(monkeypatch, tmp_path):
    from api.web import INSTRUCTIONS

    monkeypatch.setenv("CODEX_HOME", str(tmp_path))
    monkeypatch.setenv("OPENAI_API_KEY", "fixture-api-key")
    (tmp_path / "config.toml").write_text(
        '[mcp_servers.extra]\nurl="http://127.0.0.1:9"\n[apps.extra]\nenabled=true\n'
    )
    binary = tmp_path / "codex"
    output = result().decode()
    binary.write_text(f"""#!{sys.executable}
import json, os, sys
args = sys.argv[1:]
assert "OPENAI_API_KEY" not in os.environ
if args == ["login", "status"]:
    print("Logged in using ChatGPT", file=sys.stderr)
    sys.exit(0)
assert args[:2] == ["--no-daemon", "exec"]
assert 'web_search="live"' in args
assert 'model_provider="openai"' in args
assert 'features.apps=false' in args
assert 'mcp_servers.extra.enabled=false' in args
assert "--ephemeral" in args and "--output-schema" in args
prompt = sys.stdin.read()
assert prompt.startswith({INSTRUCTIONS!r})
assert json.loads(prompt[{len(INSTRUCTIONS)}:]) == {{"topic": {TOPIC!r}}}
print({output!r})
""")
    binary.chmod(0o700)

    async def run():
        session = Session(WebSearch(str(binary)), interval=0)
        assert await session.accept_topic(TOPIC) == CARD
        assert await session.accept_topic(TOPIC) is None

    asyncio.run(run())


def test_citation_must_be_verified():
    assert cited_card(TOPIC, result()) == CARD
    rows = events()
    rows[0]["item"]["results"][0]["url"] = URL + "/unrelated"
    assert cited_card(TOPIC, lines(rows)) is None
    rows = events()
    rows[0]["item"]["results"][0]["error"] = {"status": 404}
    assert cited_card(TOPIC, lines(rows)) is None
    with pytest.raises(ValueError):
        cited_card(TOPIC, lines(events()[1:]))
    with pytest.raises(ValueError):
        cited_card(TOPIC, lines([event("mcp_tool_call"), *events()]))


@pytest.mark.parametrize(
    "url",
    [
        "http://events.example.org/info",
        "https://events.example.org@evil.com/test",
        "javascript:alert(0)",
        "https://127.0.0.1:8765/",
        "https://[::1]/",
        "https://xn--a.org/",
        "https://internal.local/path",
        "https://events.example.org\\@attacker.org",
        "https://events.example.org\n/path",
    ],
)
def test_bad_web_links_even_when_cited(url):
    assert cited_card(TOPIC, result(url)) is None


@pytest.mark.parametrize(
    "summary",
    [
        "高さの情報はありません。",
        TOPIC + "は未定です。",
        TOPIC + "長" * 100,
        TOPIC + "は確認できません。",
    ],
)
def test_not_a_web_answer(summary):
    assert cited_card(TOPIC, result(summary=summary)) is None


def test_session_cancellation_cancels_web_search():
    async def run():
        web = AsyncMock()
        started = asyncio.Event()
        cancelled = asyncio.Event()

        async def late(topic):
            started.set()
            try:
                await asyncio.sleep(10)
            except asyncio.CancelledError:
                cancelled.set()
                raise

        web.find.side_effect = late
        session = Session(web)
        lookup = asyncio.create_task(session.accept_topic(TOPIC))
        await asyncio.wait_for(started.wait(), 1)
        lookup.cancel()
        with pytest.raises(asyncio.CancelledError):
            await asyncio.wait_for(lookup, 1)
        assert cancelled.is_set()
        assert not session.busy and not session.shown

    asyncio.run(run())


def test_web_timeout_recovers():
    async def run():
        web = AsyncMock()

        async def slow(topic):
            await asyncio.sleep(5)

        web.find.side_effect = slow
        session = Session(web, interval=0, timeout=0.02)
        with pytest.raises(TimeoutError):
            await session.accept_topic(TOPIC)
        assert not session.shown and not session.busy

    asyncio.run(run())


@pytest.mark.parametrize("login_message", ["Not logged in", "Logged in using an API key"])
def test_search_requires_chatgpt_login(monkeypatch, tmp_path, login_message):
    monkeypatch.setenv("CODEX_HOME", str(tmp_path))
    binary = tmp_path / "codex"
    binary.write_text(f"""#!{sys.executable}
import sys
if sys.argv[1:] == ["login", "status"]:
    print({login_message!r})
else:
    open({str(tmp_path / "called")!r}, "w").close()
""")
    binary.chmod(0o700)
    with pytest.raises(RuntimeError, match="Codex"):
        asyncio.run(WebSearch(str(binary)).find(TOPIC))
    assert not (tmp_path / "called").exists()
