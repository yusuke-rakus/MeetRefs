"""Final utterances in, verified cards out. No transcript history."""

import asyncio
import hashlib
import re
import secrets
import time
import unicodedata
from dataclasses import dataclass
from typing import Protocol

TOPIC = re.compile(r"(?:[一-龥々ぁ-んァ-ヶーa-zA-Z0-9_-]|(?<=[a-zA-Z0-9]) (?=[a-zA-Z0-9])){2,32}")
SLACK = re.compile(
    r"https://[a-z0-9][a-z0-9-]{0,62}\.slack\.com/archives/[CGD][A-Z0-9]{6,}/p[0-9]{16}"
)
DRIVE = re.compile(
    r"https://(?:docs\.google\.com/document/d/[a-zA-Z0-9_-]{10,}/edit|"
    r"drive\.google\.com/file/d/[a-zA-Z0-9_-]{10,}/view)"
)
UNDECIDED = re.compile(
    "未定|未決|未だ|不確定|決定していな|決定しない|決定では|未合意|撤回|取り消|白紙|検討案|未確定|未承認|検討中|見送り|決まっていな|決まってな|確定していな|確定しない|確定では|保留|予定|[?？]"
)
CONFIRMED = re.compile(
    r"(?:確定|決定|承認済み?|合意済み?)(?:です|した|しました)?(?:[。！!、]|$)|決まりました|決まった"
)
QUESTION = re.compile(
    r"(?:だっけ|でしたっけ|だったっけ|で合って(?:る|いますか)|でいいんだっけ|"
    r"決まった|確定した|決まりましたか|確定しましたか|(?:いつ|誰|どこ|いくら|何人|何日|何年|何時|何曜日)(?:ですか)?|ですか)$"
)


@dataclass(frozen=True)
class Document:
    name: str
    url: str
    text: str


@dataclass(frozen=True)
class Card:
    summary: str
    source: str
    url: str


@dataclass(frozen=True)
class WebCard(Card):
    web: bool = True


class Search(Protocol):
    async def find(self, topic: str) -> Card | None: ...


def topics(final: str):
    normalized = unicodedata.normalize("NFKC", final)
    for line in re.findall(r"[^。!?\n]+[。!?]?", normalized):
        explicit = line.endswith("?")
        line = line.rstrip("。!?")
        clause = line.rsplit("、", 1)[-1].strip()
        match = QUESTION.search(clause)
        if not match or len(clause) > 100:
            continue
        prefix = clause[: match.start()]
        if not explicit and "っけ" not in match[0] and not match[0].endswith("か"):
            continue
        if match[0] == "ですか" and not re.search(r"って|[はもが]", prefix):
            continue
        subject = re.split(r"って|[はもが]", prefix, maxsplit=1)[0].strip()
        if TOPIC.fullmatch(subject):
            yield subject


def verify(card: Card, topic: str, docs: list[Document], demo=False) -> bool:
    # Only allow verbatim, complete decision sentences from this lookup.
    if not (
        SLACK.fullmatch(card.url) or DRIVE.fullmatch(card.url) or (demo and card.url == "memo.html")
    ):
        return False
    if not (
        1 <= len(card.summary) <= 100 and 1 <= len(card.source) <= 80 and len(card.url) <= 2048
    ):
        return False
    if not card.summary.isprintable() or not card.source.isprintable() or not card.source.strip():
        return False
    if (
        topic not in card.summary
        or not CONFIRMED.search(card.summary)
        or UNDECIDED.search(card.summary)
    ):
        return False
    return any(
        d.name == card.source
        and d.url == card.url
        and card.summary in [line.strip() for line in d.text.splitlines()]
        for d in docs
    )


class Session:
    def __init__(self, search: Search, *, web_search: Search, interval=4.0, timeout=20):
        self.search = search
        self.web_search = web_search
        self.salt = secrets.token_bytes(16)
        self.interval = interval
        self.timeout = timeout
        self.last = float("-inf")
        self.recent = {}
        self.shown = set()
        self.busy = False

    async def _find(self, topic: str) -> Card | None:
        web = asyncio.create_task(self.web_search.find(topic))
        try:
            internal = await self.search.find(topic)
            return internal if internal is not None else await web
        finally:
            web.cancel()
            await asyncio.gather(web, return_exceptions=True)

    async def accept(self, final: str) -> Card | None:
        targets = list(topics(final))
        del final
        for topic in targets:
            if card := await self.accept_topic(topic):
                return card
        return None

    async def accept_topic(self, topic: str) -> Card | None:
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
                card = await self._find(topic)
            if card and (key, card.url) not in self.shown:
                self.shown.add((key, card.url))
                return card
        finally:
            self.busy = False
        return None
