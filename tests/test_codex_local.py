"""Real codex exec with disposable credentials, a loopback model and two fake apps."""

import asyncio
import base64
import json
import shutil
import threading
import time
from datetime import UTC, datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pytest

from api import connectors
from api.codex import CodexSearch
from api.demo import DemoWebSearch
from api.engine import Card, Session

URL = "https://docs.google.com/document/d/abc123_example/edit"
LINE = "切替は火曜で確定。金曜は旧案。"
META = {"slack": "connector_test_s", "google_drive": "connector_test_d", "other": "connector_extra"}


def configure(home, url):
    # Both API origins are loopback. No host login, keychain, marketplace or model required.
    (home / "config.toml").write_text(f"""
chatgpt_base_url = "{url}/backend-api"
openai_base_url = "{url}/v1"
cli_auth_credentials_store = "file"
mcp_oauth_credentials_store = "file"
model = "gpt-5.4"
model_provider = "fixture"
[model_providers.fixture]
name = "Fixture"
base_url = "{url}/v1"
wire_api = "responses"
[features]
enable_request_compression = false
[apps.connector_extra]
enabled = true
[apps.connector_test_d.tools.google_drive_edit]
enabled = true
[mcp_servers.extra]
url = "{url}/extra"
""")
    claims = {
        "exp": int(time.time()) + 3600,
        "https://api.openai.com/auth": {
            "chatgpt_plan_type": "plus",
            "chatgpt_account_id": "fixture",
        },
    }
    payload = base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
    token = f"e30.{payload}.fixture"
    (home / "auth.json").write_text(
        json.dumps(
            {
                "auth_mode": "chatgpt",
                "tokens": {
                    "id_token": token,
                    "access_token": token,
                    "refresh_token": "fixture",
                    "account_id": "fixture",
                },
                "last_refresh": datetime.now(UTC).isoformat(),
            }
        )
    )


def tools():
    return [
        dict(
            name=f"{provider}_{action}",
            description="fixture",
            inputSchema={"type": "object", "properties": {"query": {"type": "string"}}},
            annotations={
                "readOnlyHint": action == "search",
                "destructiveHint": False,
                "openWorldHint": False,
            },
            _meta={"connector_id": app, "connector_name": provider, "tool_name": action},
        )
        for provider, app in META.items()
        for action in ("search", "post", "edit")
    ]


@pytest.mark.skipif(not shutil.which("codex"), reason="Codex CLI not installed")
def test_cli_uses_configured_apps_and_filters_tools(monkeypatch, tmp_path):
    requests, calls, unexpected = [], [], []

    class Mock(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def reply(self, status, data):
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps(data).encode())

        def do_GET(self):
            self.reply(404, {})

        def do_POST(self):
            data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if self.path == "/v1/responses":
                return self.model(data)
            if self.path != "/backend-api/ps/mcp":
                unexpected.append(self.path)
                return self.reply(404, {})
            if "id" not in data:
                return self.reply(202, {})
            method = data["method"]
            if method == "initialize":
                result = dict(
                    protocolVersion="2025-06-18",
                    capabilities={"tools": {}},
                    serverInfo={"name": "fixture", "version": "1"},
                )
            elif method == "tools/list":
                result = {"tools": tools()}
            elif method == "tools/call":
                name = data["params"]["name"]
                calls.append((name, data["params"]["arguments"]))
                hits = (
                    [{"display_title": "決定メモ", "display_url": URL, "content": LINE}]
                    if name == "google_drive_search"
                    else []
                )
                result = {
                    "content": [
                        {"type": "text", "text": json.dumps({"results": hits}, ensure_ascii=False)}
                    ]
                }
            else:
                result = {}
            self.reply(200, dict(jsonrpc="2.0", id=data["id"], result=result))

        def model(self, data):
            requests.append(data)
            n = len(requests)
            if n <= 2:
                provider = ("slack", "google_drive")[n - 1]
                item = dict(
                    type="function_call",
                    id=f"fc_{n}",
                    call_id=f"call_{n}",
                    namespace="mcp__codex_apps__" + provider,
                    name="_search",
                    arguments='{"query":"切替"}',
                )
            else:
                answer = dict(summary=LINE, source="決定メモ", url=URL)
                item = dict(
                    type="message",
                    role="assistant",
                    id="msg_1",
                    content=[dict(type="output_text", text=json.dumps(answer, ensure_ascii=False))],
                )
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for evt in [
                dict(type="response.created", response=dict(id=f"resp_{n}")),
                dict(type="response.output_item.done", item=item),
                dict(
                    type="response.completed",
                    response=dict(id=f"resp_{n}", status="completed", output=[item]),
                ),
            ]:
                self.wfile.write(
                    ("event: " + evt["type"] + "\ndata: " + json.dumps(evt) + "\n\n").encode()
                )

    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("CODEX_HOME", str(tmp_path))
    with ThreadingHTTPServer(("127.0.0.1", 0), Mock) as httpd:
        origin = f"http://127.0.0.1:{httpd.server_port}"
        configure(tmp_path, origin)
        monkeypatch.setattr(connectors, "CHATGPT_BACKEND", origin + "/backend-api")
        # The stock provider discovers ChatGPT workspace routing before inference.
        # Keep the fake transport on loopback while exercising real CLI auth and apps.
        monkeypatch.setattr(
            connectors,
            "OPTIONS",
            [option for option in connectors.OPTIONS if not option.startswith("model_provider=")],
        )
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()
        try:
            session = Session(CodexSearch(shutil.which("codex")), web_search=DemoWebSearch())
            card = asyncio.run(session.accept("切替って金曜だっけ？"))
        finally:
            httpd.shutdown()
            thread.join()
    assert card == Card(LINE, "決定メモ", URL)
    assert not unexpected
    assert calls == [
        ("slack_search", {"query": "切替"}),
        ("google_drive_search", {"query": "切替"}),
    ]
    assert LINE in json.dumps(requests[-1]["input"], ensure_ascii=False)
    for request in requests:
        for tool in request["tools"]:
            if tool["type"] == "namespace":
                assert (tool["name"], [t["name"] for t in tool["tools"]]) in [
                    ("message_user", ["request_user_input"]),
                    ("mcp__codex_apps__slack", ["_search"]),
                    ("mcp__codex_apps__google_drive", ["_search"]),
                ]
            else:
                assert tool["type"] == "function"
                assert tool["name"] in {
                    "list_mcp_resources",
                    "list_mcp_resource_templates",
                    "read_mcp_resource",
                }
