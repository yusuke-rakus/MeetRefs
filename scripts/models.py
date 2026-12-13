"""Manage local model files and the LM Studio resources owned by this run."""

import json
import os
import subprocess
from contextlib import ExitStack, contextmanager
from pathlib import Path

from api.lm_studio import MODEL, model_key
from api.server import ROOT, asr_path

GGUF = "Qwen3-4B-Instruct-2507-Q4_K_M.gguf"
ASR_REPO = "mlx-community/Qwen3-ASR-0.6B-8bit"


def asr_installed():
    path = asr_path()
    return all(
        (path / name).is_file()
        for name in (
            "config.json",
            "model.safetensors",
            "vocab.json",
            "merges.txt",
            "tokenizer_config.json",
        )
    )


def lms(*args, timeout=120):
    try:
        subprocess.run(["lms", *args], check=True, timeout=timeout)
    except (OSError, subprocess.SubprocessError) as exc:
        raise RuntimeError(f"lms {args[0]} に失敗しました。LM Studio を確認してください。") from exc


def status(*args):
    try:
        output = subprocess.check_output(["lms", *args, "--json"], timeout=10)
        return json.loads(output)
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        raise RuntimeError(f"lms {' '.join(args)} で状態を取得できません。") from exc


def installed_key():
    models = status("ls", "--llm")
    key = model_key()
    for model in models:
        if model["modelKey"] == key or key in model.get("variants", []):
            return key
    if key == MODEL:
        # A standalone GGUF import can have its own key instead of a catalog entry.
        for model in models:
            if Path(model["path"]).name == GGUF:
                return model["modelKey"]
    return None


def prepare_models():
    if not asr_installed():
        if os.getenv("MEET_ASR_MODEL_PATH"):
            raise RuntimeError("MEET_ASR_MODEL_PATH の Qwen3-ASR を確認してください。")
        from huggingface_hub import snapshot_download

        snapshot_download(ASR_REPO, local_dir=asr_path())
    if installed_key():
        return
    if model_key() != MODEL:
        raise RuntimeError("MEET_LM_STUDIO_MODEL で指定したモデルを LM Studio に登録してください。")
    file = ROOT / ".local/qwen3-4b" / GGUF
    if file.is_file():
        lms("import", str(file), "--symbolic-link", "--user-repo", MODEL, "--yes")
    else:
        lms("get", MODEL + "@q4_k_m", "--gguf", "--yes", timeout=3600)
    if not installed_key():
        raise RuntimeError("質問判定モデルの登録を確認できません。lms ls を確認してください。")


@contextmanager
def studio_session():
    with ExitStack() as cleanup:
        if status("daemon", "status")["status"] != "running":
            lms("daemon", "up")
            cleanup.callback(lms, "daemon", "down")
        server = status("server", "status")
        if server["running"] and server["port"] != 1234:
            raise RuntimeError("既存の LM Studio サーバーのポートを 1234 に設定してください。")
        key = installed_key()
        if not key:
            raise RuntimeError("質問判定モデルがありません。mise run setup を実行してください。")
        loaded = status("ps")
        instance = next((m for m in loaded if m["modelKey"] == key), None)
        if instance:
            identifier = instance["identifier"]
        else:
            identifier = "meet-docs-question"
            if any(m["identifier"] == identifier for m in loaded):
                raise RuntimeError(f"別のモデルが {identifier} を使用中です。")
            lms(
                "load",
                key,
                "--identifier",
                identifier,
                "--context-length",
                "4096",
                "--parallel",
                "1",
                "--yes",
            )
            cleanup.callback(lms, "unload", identifier)
        if not server["running"]:
            lms("server", "start", "--bind", "127.0.0.1", "--port", "1234")
            cleanup.callback(lms, "server", "stop")
        yield identifier
