"""Run isolated Codex CLI calls for public searches and local project metadata."""

import asyncio
import json
import os
import re
import signal
import tempfile
import tomllib
from contextlib import asynccontextmanager
from pathlib import Path

from .engine import Card


class Disconnected(Exception):
    pass


CHATGPT_BACKEND = "https://chatgpt.com/backend-api"
SCHEMA = Path(__file__).with_name("schema.json").resolve()
MAX_OUTPUT = 4 * 1024 * 1024
DISABLED = (
    "shell_tool",
    "shell_snapshot",
    "unified_exec",
    "plugins",
    "remote_plugin",
    "hooks",
    "goals",
    "multi_agent_v2",
    "code_mode",
    "view_image",
    "image_generation",
    "browser_use",
    "computer_use",
    "in_app_browser",
    "memories",
    "skill_mcp_dependency_install",
)
OPTIONS = [
    'approval_policy="never"',
    'sandbox_mode="read-only"',
    'model_provider="openai"',
    'history.persistence="none"',
    "agents.enabled=false",
    "project_doc_max_bytes=0",
    "skills.include_instructions=false",
    "analytics.enabled=false",
    "notify=[]",
    'otel.exporter="none"',
    'otel.trace_exporter="none"',
    'otel.metrics_exporter="none"',
    *[f"features.{name}=false" for name in DISABLED],
]


def configuration():
    home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").expanduser().resolve()
    env = {
        "HOME": str(Path.home()),
        "CODEX_HOME": str(home),
        "PATH": os.environ.get("PATH", os.defpath),
        "RUST_LOG": "off",
    }
    path = home / "config.toml"
    try:
        config = tomllib.loads(path.read_text()) if path.is_file() else {}
        keys = config.get("mcp_servers", {}).keys()
        if not all(re.fullmatch(r"[A-Za-z0-9_-]+", key) for key in keys):
            raise Disconnected
        return config, env
    except (OSError, ValueError, AttributeError) as exc:
        raise Disconnected from exc


async def check_login(binary):
    _, env = configuration()
    with tempfile.TemporaryDirectory() as directory:
        try:
            async with asyncio.timeout(3):
                login = await asyncio.create_subprocess_exec(
                    binary,
                    "login",
                    "status",
                    env=env,
                    cwd=directory,
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.STDOUT,
                )
                try:
                    status, _ = await login.communicate()
                finally:
                    if login.returncode is None:
                        try:
                            login.kill()
                        except ProcessLookupError:
                            pass
                        await login.wait()
            if login.returncode or b"Logged in using ChatGPT" not in status.splitlines():
                raise Disconnected
        except (OSError, TimeoutError) as exc:
            raise Disconnected from exc


@asynccontextmanager
async def cli(binary, command, *args):
    config, env = configuration()
    mode = "live" if command == "exec" else "disabled"
    options = [
        *OPTIONS,
        "features.apps=false",
        *(f"mcp_servers.{name}.enabled=false" for name in config.get("mcp_servers", {})),
        f'web_search="{mode}"',
        f'chatgpt_base_url="{CHATGPT_BACKEND}"',
        f'openai_base_url="{CHATGPT_BACKEND}/codex"',
    ]
    flags = [part for opt in options for part in ("-c", opt)]
    await check_login(binary)
    with tempfile.TemporaryDirectory() as directory:
        try:
            proc = await asyncio.create_subprocess_exec(
                binary,
                "--no-daemon",
                command,
                "--strict-config",
                *flags,
                *args,
                env=env,
                cwd=directory,
                start_new_session=True,
                limit=16 * 1024 * 1024,
                stdin=asyncio.subprocess.PIPE,
                stdout=asyncio.subprocess.PIPE,
                stderr=asyncio.subprocess.DEVNULL,
            )
        except (OSError, TimeoutError) as exc:
            raise Disconnected from exc
        try:
            yield proc
        finally:
            if proc.returncode is None:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                await proc.communicate()


async def rpc(proc, request_id, method, params):
    request = {"id": request_id, "method": method, "params": params}
    proc.stdin.write(json.dumps(request).encode() + b"\n")
    await proc.stdin.drain()
    while line := await proc.stdout.readline():
        event = json.loads(line)
        if event.get("id") == request_id:
            return event["result"]
    raise Disconnected


@asynccontextmanager
async def app_server(binary: str, *, experimental: bool = False):
    async with cli(binary, "app-server") as proc:
        params = {"clientInfo": {"name": "meet_docs", "version": "0.1.0"}}
        if experimental:
            params["capabilities"] = {"experimentalApi": True}
        await rpc(proc, 1, "initialize", params)
        proc.stdin.write(b'{"method":"initialized"}\n')
        yield proc
        proc.stdin.close()
        # Give the metadata-only server a chance to exit on EOF before cleanup.
        try:
            await asyncio.wait_for(proc.wait(), timeout=0.5)
        except TimeoutError:
            pass


def unique_fields(pairs):
    if len(dict(pairs)) != len(pairs):
        raise ValueError
    return dict(pairs)


def parse_card(answer) -> Card | None:
    if not isinstance(answer, str) or len(answer) > 4096:
        raise ValueError
    data = json.loads(answer, object_pairs_hook=unique_fields)
    if (
        not isinstance(data, dict)
        or set(data) != {"summary", "source", "url"}
        or not all(isinstance(value, str) for value in data.values())
    ):
        raise ValueError
    if not any(data.values()):
        return None
    return Card(**data)


async def exec_json(binary, prompt):
    async with cli(
        binary,
        "exec",
        "--ephemeral",
        "--skip-git-repo-check",
        "--sandbox",
        "read-only",
        "--json",
        "--output-schema",
        str(SCHEMA),
        "-",
    ) as proc:
        proc.stdin.write(prompt.encode())
        proc.stdin.close()
        raw = bytearray()
        while chunk := await proc.stdout.read(65536):
            raw.extend(chunk)
            if len(raw) > MAX_OUTPUT:
                raise ValueError
        if await proc.wait():
            raise Disconnected
    return raw
