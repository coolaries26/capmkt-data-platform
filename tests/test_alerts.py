"""Tests for airflow/dags/capmkt_alerts.py (the DAGs folder is not a package, so load the module by path)."""

import importlib.util
import logging
from pathlib import Path
from types import SimpleNamespace

import pytest

MODULE = Path(__file__).resolve().parents[1] / "airflow" / "dags" / "capmkt_alerts.py"

ALERT_ENV_VARS = [
    "ALERT_CHANNEL",
    "AIRFLOW_UI_URL",
    "WHATSAPP_API_VERSION",
    "WHATSAPP_PHONE_NUMBER_ID",
    "WHATSAPP_TOKEN",
    "WHATSAPP_TO",
    "WHATSAPP_TEMPLATE",
    "WHATSAPP_TEMPLATE_LANG",
    "WHATSAPP_API_BASE",
    "CALLMEBOT_PHONE",
    "CALLMEBOT_APIKEY",
    "CALLMEBOT_API_BASE",
    "TELEGRAM_BOT_TOKEN",
    "TELEGRAM_CHAT_ID",
    "TELEGRAM_API_BASE",
]


@pytest.fixture()
def alerts(monkeypatch):
    for name in ALERT_ENV_VARS:
        monkeypatch.delenv(name, raising=False)
    spec = importlib.util.spec_from_file_location("capmkt_alerts", MODULE)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class FakeResponse:
    def __init__(self, status_code=200):
        self.status_code = status_code


@pytest.fixture()
def calls(alerts, monkeypatch):
    """Capture outgoing HTTP calls instead of making them."""
    recorded = []

    def fake_post(url, **kwargs):
        recorded.append(("POST", url, kwargs))
        return FakeResponse(200)

    def fake_get(url, **kwargs):
        recorded.append(("GET", url, kwargs))
        return FakeResponse(200)

    monkeypatch.setattr(alerts.requests, "post", fake_post)
    monkeypatch.setattr(alerts.requests, "get", fake_get)
    return recorded


def configure_whatsapp(monkeypatch, template=None):
    monkeypatch.setenv("ALERT_CHANNEL", "whatsapp_cloud")
    monkeypatch.setenv("WHATSAPP_API_VERSION", "v99.0")
    monkeypatch.setenv("WHATSAPP_PHONE_NUMBER_ID", "12345")
    monkeypatch.setenv("WHATSAPP_TOKEN", "TOKEN-SECRET-VALUE")
    monkeypatch.setenv("WHATSAPP_TO", "919999999999")
    if template:
        monkeypatch.setenv("WHATSAPP_TEMPLATE", template)


def test_default_channel_is_log_only_and_makes_no_network_call(alerts, calls, caplog):
    with caplog.at_level(logging.WARNING):
        assert alerts.send_alert("hello") is False
    assert calls == []
    assert "ALERT (log only)" in caplog.text


def test_whatsapp_free_text_payload(alerts, calls, monkeypatch):
    configure_whatsapp(monkeypatch)
    assert alerts.send_alert("line one\nline two") is True
    method, url, kwargs = calls[0]
    assert (method, url) == ("POST", "https://graph.facebook.com/v99.0/12345/messages")
    assert kwargs["headers"] == {"Authorization": "Bearer TOKEN-SECRET-VALUE"}
    assert kwargs["json"]["type"] == "text"
    assert kwargs["json"]["to"] == "919999999999"
    assert kwargs["json"]["text"]["body"] == "line one\nline two"


def test_whatsapp_template_payload_flattens_newlines(alerts, calls, monkeypatch):
    configure_whatsapp(monkeypatch, template="pipeline_alert")
    alerts.send_alert("capmkt FAILED: capmkt_daily\ntask: ingest\n\n\nerror:      boom")
    body = calls[0][2]["json"]
    assert body["type"] == "template"
    assert body["template"]["name"] == "pipeline_alert"
    text = body["template"]["components"][0]["parameters"][0]["text"]
    assert "\n" not in text and "\t" not in text and "    " not in text
    assert "capmkt FAILED: capmkt_daily | task: ingest | error:" in text


def test_whatsapp_missing_configuration_is_reported_not_raised(
    alerts, calls, monkeypatch, caplog
):
    monkeypatch.setenv("ALERT_CHANNEL", "whatsapp_cloud")
    with caplog.at_level(logging.WARNING):
        assert alerts.send_alert("x") is False
    assert calls == []
    assert "WHATSAPP_TOKEN" in caplog.text and "WHATSAPP_API_VERSION" in caplog.text


def test_callmebot_uses_params_and_never_logs_the_api_key(
    alerts, calls, monkeypatch, caplog
):
    monkeypatch.setenv("ALERT_CHANNEL", "callmebot")
    monkeypatch.setenv("CALLMEBOT_PHONE", "+919999999999")
    monkeypatch.setenv("CALLMEBOT_APIKEY", "KEY-SECRET-VALUE")
    with caplog.at_level(logging.INFO):
        assert alerts.send_alert("a message") is True
    method, url, kwargs = calls[0]
    assert (method, url) == ("GET", "https://api.callmebot.com/whatsapp.php")
    assert kwargs["params"] == {
        "phone": "+919999999999",
        "text": "a message",
        "apikey": "KEY-SECRET-VALUE",
    }
    assert "KEY-SECRET-VALUE" not in caplog.text


def test_telegram_payload(alerts, calls, monkeypatch):
    monkeypatch.setenv("ALERT_CHANNEL", "telegram")
    monkeypatch.setenv("TELEGRAM_BOT_TOKEN", "123:ABC")
    monkeypatch.setenv("TELEGRAM_CHAT_ID", "42")
    assert alerts.send_alert("hi") is True
    _method, url, kwargs = calls[0]
    assert url == "https://api.telegram.org/bot123:ABC/sendMessage"
    assert kwargs["json"] == {"chat_id": "42", "text": "hi"}


def test_several_channels_one_failing_does_not_stop_the_others(alerts, monkeypatch):
    monkeypatch.setenv("ALERT_CHANNEL", "callmebot, telegram")
    monkeypatch.setenv("CALLMEBOT_PHONE", "+91")
    monkeypatch.setenv("CALLMEBOT_APIKEY", "k")
    monkeypatch.setenv("TELEGRAM_BOT_TOKEN", "t")
    monkeypatch.setenv("TELEGRAM_CHAT_ID", "1")
    seen = []

    def boom(*a, **k):
        raise alerts.requests.ConnectionError("network down")

    def ok(url, **k):
        seen.append(url)
        return FakeResponse(200)

    monkeypatch.setattr(alerts.requests, "get", boom)
    monkeypatch.setattr(alerts.requests, "post", ok)
    assert (
        alerts.send_alert("x") is True
    )  # telegram delivered although callmebot raised
    assert any("telegram" in u for u in seen)


def test_http_error_status_returns_false(alerts, monkeypatch):
    monkeypatch.setenv("ALERT_CHANNEL", "telegram")
    monkeypatch.setenv("TELEGRAM_BOT_TOKEN", "t")
    monkeypatch.setenv("TELEGRAM_CHAT_ID", "1")
    monkeypatch.setattr(alerts.requests, "post", lambda *a, **k: FakeResponse(401))
    assert alerts.send_alert("x") is False


def test_unknown_channel_is_ignored(alerts, calls, monkeypatch, caplog):
    monkeypatch.setenv("ALERT_CHANNEL", "carrier-pigeon")
    with caplog.at_level(logging.WARNING):
        assert alerts.send_alert("x") is False
    assert "unknown alert channel" in caplog.text


def test_redaction_masks_tokens_urls_and_passwords(alerts):
    raw = "PGPASSWORD=hunter2 token: abc12345 postgresql://u:p4ss@h/db Authorization: Bearer abcdefghijkl"
    cleaned = alerts.redact(raw)
    for secret in ("hunter2", "abc12345", "p4ss", "abcdefghijkl"):
        assert secret not in cleaned


def test_failure_message_contains_the_essentials_and_masks_secrets(alerts, monkeypatch):
    monkeypatch.setenv("AIRFLOW_UI_URL", "http://localhost:8080/")
    context = {
        "task_instance": SimpleNamespace(
            dag_id="capmkt_daily", task_id="dbt_build", try_number=4
        ),
        "run_id": "scheduled__2026-12-10T14:00:00+00:00",
        "exception": Exception("connection failed password=letmein"),
    }
    message = alerts.build_failure_message(context)
    assert (
        "capmkt_daily" in message and "dbt_build" in message and "attempt 4" in message
    )
    assert "scheduled__2026-12-10" in message
    assert "http://localhost:8080/dags/capmkt_daily" in message
    assert "letmein" not in message


def test_notify_failure_survives_a_broken_context(alerts, calls):
    alerts.notify_failure({})  # no task instance, no exception: must not raise
    alerts.notify_failure({"task_instance": object()})


def test_secret_values_are_masked_even_inside_a_url_path(alerts, monkeypatch):
    monkeypatch.setenv("TELEGRAM_BOT_TOKEN", "123456:ABCdef-SECRET")
    error = "HTTPSConnectionPool: Max retries exceeded with url: /bot123456:ABCdef-SECRET/sendMessage (connection refused)"
    assert "ABCdef-SECRET" not in alerts.redact(error)


def test_connection_errors_do_not_leak_the_token_into_the_log(
    alerts, monkeypatch, caplog
):
    monkeypatch.setenv("ALERT_CHANNEL", "telegram")
    monkeypatch.setenv("TELEGRAM_BOT_TOKEN", "123456:ABCdef-SECRET")
    monkeypatch.setenv("TELEGRAM_CHAT_ID", "1")

    def refuse(url, **kwargs):
        raise alerts.requests.ConnectionError(f"connection refused for url: {url}")

    monkeypatch.setattr(alerts.requests, "post", refuse)
    with caplog.at_level(logging.WARNING):
        assert alerts.send_alert("x") is False
    assert "ABCdef-SECRET" not in caplog.text


def test_failure_message_without_an_exception_points_to_the_task_log(alerts):
    """Airflow 3.1 passes no exception in the callback context; the message must still be useful."""
    ti = SimpleNamespace(
        dag_id="capmkt_daily",
        task_id="ingest",
        try_number=2,
        log_url="http://localhost:8080/dags/capmkt_daily/runs/r1/tasks/ingest",
    )
    message = alerts.build_failure_message({"task_instance": ti, "run_id": "r1"})
    assert "details are in the task log" in message
    assert "no exception text" not in message
    assert message.rstrip().endswith(
        "http://localhost:8080/dags/capmkt_daily/runs/r1/tasks/ingest"
    )


def test_failure_message_falls_back_to_the_dag_page_when_there_is_no_log_url(
    alerts, monkeypatch
):
    monkeypatch.setenv("AIRFLOW_UI_URL", "http://localhost:8080")
    ti = SimpleNamespace(dag_id="capmkt_daily", task_id="ingest", try_number=1)
    assert (
        alerts.build_failure_message({"task_instance": ti})
        .rstrip()
        .endswith("http://localhost:8080/dags/capmkt_daily")
    )


def test_a_log_url_that_raises_does_not_break_the_alert(alerts):
    class Broken:
        dag_id, task_id, try_number = "d", "t", 1

        @property
        def log_url(self):
            raise RuntimeError("cannot compute")

    assert "capmkt FAILED: d" in alerts.build_failure_message(
        {"task_instance": Broken()}
    )
