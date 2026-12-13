"""Limit one CLI session to explicitly supported Slack and Drive readers."""

import asyncio
import json
import os
import re
import signal
import tempfile
import tomllib
from contextlib import asynccontextmanager
from dataclasses import dataclass, field
from pathlib import Path


class Disconnected(Exception):
    pass


CHATGPT_BACKEND = "https://chatgpt.com/backend-api"
READERS = {
    "slack": ("search", "search_messages", "search_all", "fetch", "get_thread"),
    "google_drive": ("search", "fetch", "get_document_text"),
}
SERVERS = {"slack": "slack", "google_drive": "google_drive", "google-drive": "google_drive"}
# App names in CLI events are the raw MCP names, not the model's namespaces.
APP_TOOLS = {
    provider + separator + action: (provider, action)
    for provider, actions in READERS.items()
    for separator in ("_", "/", ".", "__")
    for action in actions
}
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


def reader(server: str, tool: str) -> tuple[str, str]:
    if server == "codex_apps" and tool in APP_TOOLS:
        return APP_TOOLS[tool]
    if server in SERVERS:
        provider = SERVERS[server]
        if tool in READERS[provider]:
            return provider, tool
        if tool in APP_TOOLS and APP_TOOLS[tool][0] == provider:
            return APP_TOOLS[tool]
    raise Disconnected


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
        keys = config.get("apps", {}).keys() | config.get("mcp_servers", {}).keys()
        if not all(re.fullmatch(r"[A-Za-z0-9_-]+", key) for key in keys):
            raise Disconnected
        return config, env
    except (OSError, ValueError, AttributeError) as exc:
        raise Disconnected from exc


@dataclass
class Catalog:
    apps: dict[str, set[str]] = field(default_factory=dict)
    servers: dict[str, set[str]] = field(default_factory=dict)

    def contains(self, server: str, tool: str) -> bool:
        if server == "codex_apps":
            return any(tool in names for names in self.apps.values())
        return tool in self.servers.get(server, ())

    @classmethod
    def from_status(cls, servers):
        catalog = cls()
        for server in servers:
            name = server["name"]
            for tool, info in server["tools"].items():
                hints = info.get("annotations") or {}
                if hints.get("readOnlyHint") is False or hints.get("destructiveHint"):
                    continue
                try:
                    reader(name, tool)
                except Disconnected:
                    continue
                if name == "codex_apps":
                    key = (info.get("_meta") or {}).get("connector_id")
                    if isinstance(key, str) and re.fullmatch(r"[A-Za-z0-9_-]+", key):
                        catalog.apps.setdefault(key, set()).add(tool)
                else:
                    catalog.servers.setdefault(name, set()).add(tool)
        return catalog


def restrictions(config: dict, available: Catalog | None):
    # Per-invocation TOML overrides merge with config.toml. Restrict explicit
    # exceptions as well as the default. Never put config secrets on argv.
    active = set()
    allowed = Catalog()
    options = []
    for name, entry in config.get("mcp_servers", {}).items():
        if name not in SERVERS or not entry.get("enabled", True):
            options.append(f"mcp_servers.{name}.enabled=false")
            continue
        if available is None:
            continue
        provider = SERVERS[name]
        permitted = available.servers.get(name, set()).copy()
        permitted.intersection_update(entry.get("enabled_tools", permitted))
        permitted.difference_update(entry.get("disabled_tools", []))
        if not any(reader(name, t)[1].startswith("search") for t in permitted):
            options.append(f"mcp_servers.{name}.enabled=false")
            continue
        active.add(provider)
        allowed.servers[name] = permitted
        options.append(f"mcp_servers.{name}.enabled_tools={json.dumps(sorted(permitted))}")

    if available is None:  # Only the metadata request, before any model or user input.
        return options, allowed
    options += ["apps._default.enabled=false", "apps._default.destructive_enabled=false"]
    apps = config.get("apps", {})
    for key in sorted((apps.keys() | available.apps.keys()) - {"_default"}):
        entry = apps.get(key, {})
        if key not in available.apps or not entry.get(
            "enabled", apps.get("_default", {}).get("enabled", True)
        ):
            options.append(f"apps.{key}.enabled=false")
            continue
        previous = entry.get("tools", {})
        permitted = {
            t
            for t in available.apps[key]
            if previous.get(t, {}).get("enabled", entry.get("default_tools_enabled", True))
        }
        allowed.apps[key] = permitted
        for t in permitted:
            provider, action = APP_TOOLS[t]
            if action.startswith("search"):
                active.add(provider)
        tools = ",".join(
            f"{json.dumps(t)}={{enabled={'true' if t in permitted else 'false'}}}"
            for t in sorted(permitted | previous.keys())
        )
        options += [
            f"apps.{key}.enabled=true",
            f"apps.{key}.default_tools_enabled=false",
            f"apps.{key}.destructive_enabled=false",
            f"apps.{key}.tools={{{tools}}}",
        ]
    if active != READERS.keys():
        raise Disconnected
    return options, allowed


@asynccontextmanager
async def cli(binary, command, available, *args, public=False):
    config, env = configuration()
    if public:
        options = ["features.apps=false"]
        options.extend(
            f"mcp_servers.{name}.enabled=false" for name in config.get("mcp_servers", {})
        )
        allowed = Catalog()
    else:
        options, allowed = restrictions(config, available)
    mode = "live" if public else "disabled"
    options.extend(
        (
            f'web_search="{mode}"',
            f'chatgpt_base_url="{CHATGPT_BACKEND}"',
            f'openai_base_url="{CHATGPT_BACKEND}/codex"',
        )
    )
    flags = [part for opt in OPTIONS + options for part in ("-c", opt)]
    # Only cwd is disposable. Codex reads its own normal login and OAuth store.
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
            yield proc, allowed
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
    async with cli(binary, "app-server", None) as (proc, _):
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


async def discover(binary: str) -> Catalog:
    """Request metadata once per meeting. No thread, model prompt or tool call."""
    try:
        async with asyncio.timeout(6), app_server(binary) as proc:
            # Only codex_apps and the explicitly named Slack/Drive servers are enabled.
            response = await rpc(
                proc, 2, "mcpServerStatus/list", {"detail": "toolsAndAuthOnly", "limit": 100}
            )
            catalog = Catalog.from_status(response["data"])
        _, allowed = restrictions(configuration()[0], catalog)
        return allowed
    except (OSError, ValueError, TypeError, KeyError, AttributeError) as exc:
        raise Disconnected from exc
