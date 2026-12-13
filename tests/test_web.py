import asyncio
import json
import sys
from unittest.mock import AsyncMock

import pytest

from api.codex import Disconnected
from api.demo import WEB_QUESTION
from api.engine import Card, Session, WebCard, topics
from api.web import WebSearch, cited_card

TOPIC = "星空フェスの開催日"
URL = "https://events.example.org/guide"
SUMMARY = "星空フェスの開催日は8月24日です。"
CARD = WebCard(SUMMARY, "開催案内", URL)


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


def test_only_one_confirmed_topic_to_separate_web_request(monkeypatch, tmp_path):
    from api.web import INSTRUCTIONS

    monkeypatch.setenv("CODEX_HOME", str(tmp_path))
    monkeypatch.setenv("OPENAI_API_KEY", "fixture-api-key")
    (tmp_path / "config.toml").write_text(
        '[mcp_servers.slack]\nurl="http://127.0.0.1:9"\n[apps.extra]\nenabled=true\n'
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
assert 'mcp_servers.slack.enabled=false' in args
assert "--ephemeral" in args and "--output-schema" in args
prompt = sys.stdin.read()
assert prompt.startswith({INSTRUCTIONS!r})
assert json.loads(prompt[{len(INSTRUCTIONS)}:]) == {{"topic": {TOPIC!r}}}
assert "秘密" not in prompt
print({output!r})
""")
    binary.chmod(0o700)

    async def run():
        internal = AsyncMock()
        internal.find.return_value = None
        session = Session(internal, web_search=WebSearch(str(binary)), interval=0)
        assert await session.accept("雑談です。") is None
        assert await session.accept("秘密の打合せです。" + WEB_QUESTION) == CARD
        assert await session.accept(WEB_QUESTION) is None
        internal.find.assert_awaited_once_with(TOPIC)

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
        "https://internal.local/memo",
        "https://team.slack.com/archives/C123456/p1234567890123456",
        "https://docs.google.com/document/d/abc123_example/edit",
        "https://events.example.org\\@attacker.org",
        "https://events.example.org\n/path",
    ],
)
def test_bad_web_links_even_when_cited(url):
    assert cited_card(TOPIC, result(url)) is None


@pytest.mark.parametrize(
    "summary",
    [
        "開催日の情報はありません。",
        TOPIC + "は未定です。",
        TOPIC + "長" * 100,
        TOPIC + "は確認できません。",
    ],
)
def test_not_a_web_answer(summary):
    assert cited_card(TOPIC, result(summary=summary)) is None


def test_session_cancellation_cancels_web_search():
    async def run():
        local, web = AsyncMock(), AsyncMock()
        local.find.return_value = None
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
        session = Session(local, web_search=web)
        lookup = asyncio.create_task(session.accept(WEB_QUESTION))
        await asyncio.wait_for(started.wait(), 1)
        lookup.cancel()
        with pytest.raises(asyncio.CancelledError):
            await asyncio.wait_for(lookup, 1)
        assert cancelled.is_set()
        assert not session.busy and not session.shown

    asyncio.run(run())


def test_internal_priority_and_no_public_fallback_on_cli_failure():
    async def run():
        local, web = AsyncMock(), AsyncMock()
        web.find.return_value = CARD
        internal = Card(
            "切替は火曜で確定。",
            "決定メモ",
            "https://docs.google.com/document/d/abc123_example/edit",
        )
        local.find.return_value = internal
        session = Session(local, web_search=web, interval=0)
        assert await session.accept("切替って金曜だっけ？") == internal
        local.find.side_effect = Disconnected
        with pytest.raises(Disconnected):
            await session.accept(WEB_QUESTION)

    asyncio.run(run())


def test_web_timeout_recovers():
    async def run():
        local, web = AsyncMock(), AsyncMock()
        local.find.return_value = None

        async def slow(topic):
            await asyncio.sleep(5)

        web.find.side_effect = slow
        session = Session(local, web_search=web, interval=0, timeout=0.02)
        with pytest.raises(TimeoutError):
            await session.accept(WEB_QUESTION)
        assert not session.shown and not session.busy

    asyncio.run(run())


def test_multiword_product():
    assert list(topics("Google Meetの上限って何人？")) == ["Google Meetの上限"]
