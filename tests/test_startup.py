from unittest.mock import Mock, call

import pytest

from scripts import models


@pytest.fixture
def studio(monkeypatch):
    states = {
        ("daemon", "status"): {"status": "running"},
        ("server", "status"): {"running": True, "port": 1234},
        ("ls", "--llm"): [{"modelKey": models.MODEL}],
        ("ps",): [{"modelKey": models.MODEL, "identifier": "existing"}],
    }
    command = Mock()
    monkeypatch.delenv("MEET_LM_STUDIO_MODEL", raising=False)
    monkeypatch.setattr(models, "status", lambda *args: states[args])
    monkeypatch.setattr(models, "lms", command)
    return states, command


def test_reuse_running_studio(studio):
    _, command = studio
    with models.studio_session() as identifier:
        assert identifier == "existing"
    command.assert_not_called()


def test_cleanup_after_startup_error(studio):
    states, command = studio
    states["daemon", "status"] = {"status": "stopped"}
    states["server", "status"] = {"running": False}
    states["ps",] = []
    with pytest.raises(RuntimeError, match="startup"):
        with models.studio_session() as identifier:
            assert identifier == "meet-docs-question"
            assert command.call_args == call(
                "server", "start", "--bind", "127.0.0.1", "--port", "1234"
            )
            raise RuntimeError("startup")
    assert command.call_args_list[-3:] == [
        call("server", "stop"),
        call("unload", "meet-docs-question"),
        call("daemon", "down"),
    ]


def test_preserve_running_model_when_only_server_needed(studio):
    states, command = studio
    states["server", "status"] = {"running": False}
    with models.studio_session() as identifier:
        assert identifier == "existing"
    assert command.call_args_list == [
        call("server", "start", "--bind", "127.0.0.1", "--port", "1234"),
        call("server", "stop"),
    ]


def test_refuse_conflicting_identifier(studio):
    states, command = studio
    states["ps",] = [{"modelKey": "other", "identifier": "meet-docs-question"}]
    with pytest.raises(RuntimeError, match="使用中"), models.studio_session():
        pytest.fail()
    command.assert_not_called()
