"""Check local dependencies and search metadata without sending a meeting query."""

import asyncio
import shutil
import subprocess
from pathlib import Path

from api.codex import Disconnected, check_login

from .models import asr_installed, installed_key, status


def report(name, ok):
    print(f"{'✓' if ok else '✗'} {name}", flush=True)
    return bool(ok)


async def check_search():
    codex = shutil.which("codex")
    if not report("Codex CLI", codex):
        return False
    try:
        await check_login(codex)
    except (Disconnected, TimeoutError):
        print(
            "✗ Codex CLI の接続を確認できません。codex login status と CLI 設定を確認してください。"
        )
        return False
    return report("ChatGPT ログイン", True)


def main():
    checks = []
    for name in ("node", "pnpm", "python", "uv"):
        try:
            version = subprocess.check_output([name, "--version"], text=True, timeout=10).strip()
        except (OSError, subprocess.SubprocessError):
            checks.append(report(name, False))
        else:
            checks.append(
                report(version if version.lower().startswith(name) else f"{name} {version}", True)
            )
    checks.append(report("フロントエンド依存関係", Path("node_modules/.bin/vite").exists()))
    checks.append(report("Qwen3-ASR", asr_installed()))
    try:
        import mlx.core as mx

        checks.append(report("MLX / Metal", mx.metal.is_available()))
    except (ImportError, RuntimeError):
        checks.append(report("MLX / Metal", False))
    try:
        server = status("server", "status")
        if server["running"]:
            checks.append(report("LM Studio ポート 1234", server["port"] == 1234))
        else:
            print("LM Studio サーバー停止中（start で起動）")
        key = installed_key()
        checks.append(report(f"LM Studio モデル {key or '未登録'}", key))
    except RuntimeError as exc:
        checks.append(report(str(exc), False))
    checks.append(asyncio.run(check_search()))
    return 0 if all(checks) else 1


if __name__ == "__main__":
    raise SystemExit(main())
