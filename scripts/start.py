"""Own a single foreground API per checkout, with a local stop command."""

import argparse
import asyncio
import fcntl
import os
import socket
import subprocess
from pathlib import Path

from api.codex import Disconnected
from api.lm_studio import lm_studio
from api.server import live_server

from .doctor import check_search
from .models import asr_installed, studio_session

CONTROL = Path(".local/meet-docs.sock")


async def serve():
    server = live_server()

    def request_stop(reader, writer):
        server.should_exit = True
        writer.close()

    async with await asyncio.start_unix_server(request_stop, path=CONTROL):
        print("Qwen3-ASR を読み込んでいます。", flush=True)
        await server.serve()


async def check_model():
    try:
        async with lm_studio() as judge:
            print(f"LM Studio 接続済み ({judge.model})", flush=True)
    except Disconnected as exc:
        raise RuntimeError("LM Studio のモデルと API 認証を確認してください。") from exc


def start():
    if not asr_installed() or not Path("node_modules/.bin/vite").is_file():
        raise RuntimeError("初回の準備が必要です。mise run setup を実行してください。")
    with socket.socket() as probe:
        probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            probe.bind(("127.0.0.1", 8765))
        except OSError as exc:
            raise RuntimeError("ポート 8765 を使用中の API を停止してください。") from exc
    if not asyncio.run(check_search()):
        raise RuntimeError("codex login で ChatGPT にログインしてください。")
    with studio_session() as identifier:
        os.environ["MEET_LM_STUDIO_MODEL"] = identifier
        asyncio.run(check_model())
        subprocess.run(["pnpm", "build"], check=True)
        asyncio.run(serve())


def stop():
    # A checkout-local socket avoids trusting a stale PID or killing unrelated APIs.
    with socket.socket(socket.AF_UNIX) as client:
        try:
            client.connect(str(CONTROL))
        except (FileNotFoundError, ConnectionRefusedError):
            print("このプロジェクトの API は起動していません。")
            return
    print("停止を要求しました。")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--stop", action="store_true")
    if parser.parse_args().stop:
        stop()
        return
    CONTROL.parent.mkdir(mode=0o700, exist_ok=True)
    with CONTROL.with_suffix(".lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Meet Docs はすでに起動中です。") from None
        try:
            start()
        except KeyboardInterrupt:
            pass
        except (RuntimeError, subprocess.CalledProcessError) as exc:
            raise SystemExit(str(exc)) from exc
        finally:
            CONTROL.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
