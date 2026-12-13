import asyncio

from .engine import Card, Document, WebCard, verify

WEB_QUESTION = "星空フェスの開催日はいつだっけ？"
LINES = (
    "では、移行の話に戻ります。",
    "切替って金曜だっけ？",
    "切替って金曜だっけ？",
    "通知方法も決まった？",
    "続きは次の定例で相談しましょう。",
    WEB_QUESTION,
)
DOCS = [
    Document("Slack #移行", "slack-demo", "切替は金曜案で調整中。"),
    Document(
        "切替の決定メモ",
        "memo.html",
        "切替は火曜で確定。金曜は旧案。\n通知方法は未決定。次回の定例で相談します。",
    ),
]


async def utterances(delay=1.4):
    for line in LINES:
        await asyncio.sleep(delay)
        yield line
    await asyncio.sleep(delay)


class DemoSearch:
    async def find(self, topic: str):
        for doc in DOCS:
            for line in doc.text.splitlines():
                card = Card(line, doc.name, doc.url)
                if verify(card, topic, DOCS, demo=True):
                    return card
        return None


class DemoWebSearch:
    async def find(self, topic: str):
        if topic == "星空フェスの開催日":
            return WebCard(
                "星空フェスの開催日は8月24日です。", "星空フェス 開催案内", "web-demo.html"
            )
        return None
