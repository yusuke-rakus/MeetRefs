"""Final utterances in, verified cards out. No transcript history."""

import asyncio
import hashlib
import re
import secrets
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Protocol

TOPIC = re.compile(r"(?:[一-龥々ぁ-んァ-ヶーa-zA-Z0-9_-]|(?<=[a-zA-Z0-9]) (?=[a-zA-Z0-9])){2,32}")


@dataclass(frozen=True)
class Card:
    summary: str
    source: str
    url: str


class Search(Protocol):
    async def find(self, topic: str) -> Card | None: ...


class Session:
    def __init__(self, search: Search, *, interval=4.0, timeout=45):
        self.search = search
        self.salt = secrets.token_bytes(16)
        self.interval = interval
        self.timeout = timeout
        self.last = float("-inf")
        self.recent = {}
        self.shown = set()
        self.busy = False

    async def accept_topic(
        self, topic: str, *, on_search: Callable[[], Awaitable[None]] | None = None
    ) -> Card | None:
        if not TOPIC.fullmatch(topic):
            raise ValueError
        key = hashlib.sha256(self.salt + topic.encode()).digest()
        now = time.monotonic()
        if (
            self.busy
            or now - self.last < self.interval
            or now - self.recent.get(key, float("-inf")) < 60
        ):
            return None
        self.busy = True
        self.last = self.recent[key] = now
        try:
            async with asyncio.timeout(self.timeout):
                if on_search:
                    await on_search()
                card = await self.search.find(topic)
            if card and (key, card.url) not in self.shown:
                self.shown.add((key, card.url))
                return card
        finally:
            self.busy = False
        return None
