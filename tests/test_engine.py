import asyncio
from unittest.mock import AsyncMock

import pytest

from api.codex import Disconnected
from api.engine import Session

ASK = "富士山の標高"


def test_rate_and_busy():
    async def run():
        search = AsyncMock()
        search.find.return_value = None
        session = Session(search)
        notify = AsyncMock()
        await asyncio.gather(
            session.accept_topic(ASK, on_search=notify),
            session.accept_topic("東京タワーの高さ", on_search=notify),
        )
        notify.assert_awaited_once_with()
        assert search.find.await_count == 1
        assert not session.shown

    asyncio.run(run())


@pytest.mark.parametrize("exception", [Disconnected, RuntimeError])
def test_failure_releases_session(exception):
    search = AsyncMock()
    search.find.side_effect = exception
    session = Session(search)
    with pytest.raises(exception):
        asyncio.run(session.accept_topic(ASK))
    assert not session.shown and not session.busy


def test_timeout_cancels():
    async def slow(_):
        await asyncio.sleep(5)

    search = AsyncMock()
    search.find.side_effect = slow
    session = Session(search, timeout=0.01)
    with pytest.raises(TimeoutError):
        asyncio.run(session.accept_topic(ASK))
    assert not session.shown and not session.busy


@pytest.mark.parametrize("invalid", ["", "x", "長" * 33, "https://example.org"])
def test_invalid_topic_is_not_sent(invalid):
    search = AsyncMock()
    with pytest.raises(ValueError):
        asyncio.run(Session(search).accept_topic(invalid))
    search.find.assert_not_awaited()
