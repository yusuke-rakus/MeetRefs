"""Run Qwen3-ASR on buffered utterances in memory on the Mac."""

import asyncio
import json
import platform
from collections.abc import Awaitable, Callable
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager
from pathlib import Path

from .audio import FRAME_BYTES, MAX_TURN_FRAMES, SAMPLE_RATE, SILENCE_FRAMES, quiet_frame

Recognize = Callable[[bytes], Awaitable[str]]


def load_qwen(model_path: Path) -> Callable[[bytes], str]:
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise RuntimeError("ローカル文字起こしには Apple Silicon Mac が必要です。")
    if not (model_path / "config.json").is_file():
        raise RuntimeError(f"Qwen3-ASR のモデルを {model_path} に配置してください。")
    config = json.loads((model_path / "config.json").read_text(encoding="utf-8"))
    if config.get("model_type") != "qwen3_asr":
        raise RuntimeError(f"{model_path} に Qwen3-ASR の MLX 版を指定してください。")
    try:
        import mlx.core as mx
        import numpy as np
        from mlx_audio.stt import load
        from scipy.signal import resample_poly
    except ModuleNotFoundError as exc:
        raise RuntimeError(
            "requirements-local.txt の依存パッケージをインストールしてください。"
        ) from exc
    except ImportError as exc:
        raise RuntimeError(
            "MLX を初期化できません。Metal が使える Mac 上で起動してください。"
        ) from exc

    # MLX's default stream belongs to the worker thread that loads and runs the model.
    stream = mx.new_stream(mx.gpu)
    with mx.stream(stream):
        model = load(model_path)

    def transcribe(pcm: bytes) -> str:
        samples = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768
        samples = resample_poly(samples, 16000, SAMPLE_RATE)
        with mx.stream(stream):
            result = model.generate(samples, language="ja", max_tokens=256, verbose=False)
        return result.text.strip()

    return transcribe


@asynccontextmanager
async def local_recognizer(model_path: Path):
    loop = asyncio.get_running_loop()
    executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="qwen-asr")
    try:
        transcribe = await loop.run_in_executor(executor, load_qwen, model_path)

        async def recognize(pcm: bytes) -> str:
            return await loop.run_in_executor(executor, transcribe, pcm)

        yield recognize
    finally:
        executor.shutdown(wait=False, cancel_futures=True)


class LocalAudio:
    def __init__(self, recognize: Recognize):
        self.recognize = recognize
        self.pcm = bytearray()
        self.quiet = 0
        self.turns: asyncio.Queue[bytes] = asyncio.Queue(maxsize=1)

    async def append(self, pcm: bytes):
        silent = quiet_frame(pcm)
        if not self.pcm and silent:
            return

        self.pcm.extend(pcm)
        self.quiet = self.quiet + 1 if silent else 0
        if self.quiet >= SILENCE_FRAMES or len(self.pcm) >= MAX_TURN_FRAMES * FRAME_BYTES:
            # Keep the newest waiting utterance if ASR falls behind the meeting.
            if self.turns.full():
                self.turns.get_nowait()
            self.turns.put_nowait(bytes(self.pcm))
            self.pcm.clear()
            self.quiet = 0

    async def finals(self):
        while True:
            pcm = await self.turns.get()
            text = await self.recognize(pcm)
            if text:
                yield text
