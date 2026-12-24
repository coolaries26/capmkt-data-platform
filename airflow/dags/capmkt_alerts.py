"""Alerts for the capmkt DAGs: WhatsApp (official Cloud API, or CallMeBot), Telegram, or log-only.

Design rules
  - An alert must NEVER break or delay a pipeline run: every send is wrapped, short timeout, no exceptions escape.
  - Secrets come from environment variables only (see airflow/alerts.env.example), never from the DAG file or git.
  - Nothing that contains a secret is logged: not URLs with API keys, not request bodies.
  - With no channel configured it only writes to the Airflow log, so the DAG works the same everywhere.

Use in a DAG:
    from capmkt_alerts import notify_failure
    default_args = {"on_failure_callback": notify_failure}   # fires after the LAST retry has failed

Send a test message from a shell (with ~/airflow/env.sh sourced):
    python airflow/dags/capmkt_alerts.py "capmkt test alert"

Channels (ALERT_CHANNEL, comma-separate to use several):  log | whatsapp_cloud | callmebot | telegram
"""

from __future__ import annotations

import logging
import os
import re
import sys

import requests

log = logging.getLogger(__name__)

TIMEOUT_SECONDS = 10
MAX_TEXT = 900  # keeps well inside the WhatsApp template body limit (1024 characters)

# Redacts "token=abc", "apikey: abc", "Bearer abc", and passwords inside connection URLs.
_SECRET_PATTERNS = [
    (re.compile(r"(://[^:/@\s]+):[^@\s]+@"), r"\1:***@"),
    (re.compile(r"(?i)(bearer\s+)[A-Za-z0-9._~+/-]{8,}"), r"\1***"),
    (
        re.compile(
            r"(?i)((?:password|passwd|secret|token|api[_-]?key)[A-Za-z_]*\s*[=:]\s*)[^\s,;\"']+"
        ),
        r"\1***",
    ),
]


# Exact secret values are masked wherever they appear: some services (Telegram) put the token in the URL path,
# and a connection error repeats the URL, which no "key=value" pattern would catch.
_SECRET_ENV_VARS = ("WHATSAPP_TOKEN", "CALLMEBOT_APIKEY", "TELEGRAM_BOT_TOKEN")


def redact(text: str) -> str:
    for name in _SECRET_ENV_VARS:
        value = os.environ.get(name)
        if value and len(value) >= 4:
            text = text.replace(value, "***")
    for pattern, replacement in _SECRET_PATTERNS:
        text = pattern.sub(replacement, text)
    return text


def _response_ok(channel: str, response: requests.Response) -> bool:
    if 200 <= response.status_code < 300:
        log.info("alert sent via %s (HTTP %s)", channel, response.status_code)
        return True
    # Status code only: the body or URL could echo credentials.
    log.warning("alert via %s was rejected (HTTP %s)", channel, response.status_code)
    return False


def _missing(channel: str, **values: str | None) -> list[str]:
    missing = [name for name, value in values.items() if not value]
    if missing:
        log.warning(
            "alert channel %s is not configured, missing: %s",
            channel,
            ", ".join(missing),
        )
    return missing


# --------------------------------------------------------------------------------------------- channels
def _send_whatsapp_cloud(text: str) -> bool:
    """Meta WhatsApp Cloud API (official).

    Free text only reaches you inside the 24 hours after YOUR last message to the business number. For an
    alert that can arrive at any time, create an approved message template with ONE body variable and set
    WHATSAPP_TEMPLATE to its name.
    """
    env = os.environ
    if _missing(
        "whatsapp_cloud",
        WHATSAPP_API_VERSION=env.get("WHATSAPP_API_VERSION"),
        WHATSAPP_PHONE_NUMBER_ID=env.get("WHATSAPP_PHONE_NUMBER_ID"),
        WHATSAPP_TOKEN=env.get("WHATSAPP_TOKEN"),
        WHATSAPP_TO=env.get("WHATSAPP_TO"),
    ):
        return False

    base = env.get("WHATSAPP_API_BASE", "https://graph.facebook.com").rstrip("/")
    url = f"{base}/{env['WHATSAPP_API_VERSION']}/{env['WHATSAPP_PHONE_NUMBER_ID']}/messages"
    template = env.get("WHATSAPP_TEMPLATE")
    if template:
        # Template parameters may not contain newlines, tabs, or runs of more than 4 spaces.
        flat = re.sub(r"\s*\n\s*", " | ", text)
        flat = re.sub(r"[\t ]{4,}", "   ", flat)
        body = {
            "messaging_product": "whatsapp",
            "to": env["WHATSAPP_TO"],
            "type": "template",
            "template": {
                "name": template,
                "language": {"code": env.get("WHATSAPP_TEMPLATE_LANG", "en_US")},
                "components": [
                    {"type": "body", "parameters": [{"type": "text", "text": flat}]}
                ],
            },
        }
    else:
        body = {
            "messaging_product": "whatsapp",
            "to": env["WHATSAPP_TO"],
            "type": "text",
            "text": {"body": text},
        }
    response = requests.post(
        url,
        json=body,
        headers={"Authorization": f"Bearer {env['WHATSAPP_TOKEN']}"},
        timeout=TIMEOUT_SECONDS,
    )
    return _response_ok("whatsapp_cloud", response)


def _send_callmebot(text: str) -> bool:
    """CallMeBot: an unofficial, free relay for personal use. Messages pass through a third party."""
    env = os.environ
    if _missing(
        "callmebot",
        CALLMEBOT_PHONE=env.get("CALLMEBOT_PHONE"),
        CALLMEBOT_APIKEY=env.get("CALLMEBOT_APIKEY"),
    ):
        return False
    base = env.get("CALLMEBOT_API_BASE", "https://api.callmebot.com").rstrip("/")
    response = requests.get(
        f"{base}/whatsapp.php",
        params={
            "phone": env["CALLMEBOT_PHONE"],
            "text": text,
            "apikey": env["CALLMEBOT_APIKEY"],
        },
        timeout=TIMEOUT_SECONDS,
    )
    return _response_ok("callmebot", response)


def _send_telegram(text: str) -> bool:
    env = os.environ
    if _missing(
        "telegram",
        TELEGRAM_BOT_TOKEN=env.get("TELEGRAM_BOT_TOKEN"),
        TELEGRAM_CHAT_ID=env.get("TELEGRAM_CHAT_ID"),
    ):
        return False
    base = env.get("TELEGRAM_API_BASE", "https://api.telegram.org").rstrip("/")
    response = requests.post(
        f"{base}/bot{env['TELEGRAM_BOT_TOKEN']}/sendMessage",
        json={"chat_id": env["TELEGRAM_CHAT_ID"], "text": text},
        timeout=TIMEOUT_SECONDS,
    )
    return _response_ok("telegram", response)


_CHANNELS = {
    "whatsapp_cloud": _send_whatsapp_cloud,
    "callmebot": _send_callmebot,
    "telegram": _send_telegram,
}


# --------------------------------------------------------------------------------------------- public API
def send_alert(text: str) -> bool:
    """Send `text` on every configured channel. Returns True if at least one delivered. Never raises."""
    text = redact(text)[:MAX_TEXT]
    names = [
        n.strip().lower()
        for n in os.environ.get("ALERT_CHANNEL", "log").split(",")
        if n.strip()
    ]
    delivered = False
    for name in names:
        if name == "log":
            log.warning("ALERT (log only): %s", text.replace("\n", " | "))
            continue
        sender = _CHANNELS.get(name)
        if sender is None:
            log.warning(
                "unknown alert channel %r (use: log, whatsapp_cloud, callmebot, telegram)",
                name,
            )
            continue
        try:
            delivered = sender(text) or delivered
        except Exception as exc:  # noqa: BLE001 - an alert must never break the run
            log.warning(
                "alert via %s failed: %s", name, redact(f"{type(exc).__name__}: {exc}")
            )
    return delivered


def _first_text(*values) -> str | None:
    for value in values:
        if value:
            return str(value)
    return None


def _log_link(ti, default: str) -> str:
    """The task instance's own log URL when Airflow provides one; the DAG page otherwise."""
    try:
        url = getattr(ti, "log_url", None)
    except Exception:  # noqa: BLE001 - a property that cannot be computed must not stop the alert
        url = None
    return url or default


def build_failure_message(context: dict) -> str:
    ti = context.get("task_instance") or context.get("ti")
    dag = context.get("dag")
    dag_id = getattr(ti, "dag_id", None) or getattr(dag, "dag_id", None) or "?"
    task_id = getattr(ti, "task_id", None) or "?"
    try_number = getattr(ti, "try_number", None)
    run_id = context.get("run_id") or getattr(ti, "run_id", None) or "?"
    ui = os.environ.get("AIRFLOW_UI_URL", "http://localhost:8080").rstrip("/")
    # Airflow 3 does not put the exception in the callback context (verified on 3.1.8), earlier versions did.
    # Use it when it is there, and otherwise say plainly that the details are in the task log.
    raw_error = _first_text(
        context.get("exception"), context.get("error"), context.get("reason")
    )
    error = (
        redact(raw_error)[:300]
        if raw_error
        else "details are in the task log (link below)"
    )
    attempt = f" (attempt {try_number})" if try_number else ""
    return (
        f"capmkt FAILED: {dag_id}\n"
        f"task: {task_id}{attempt}\n"
        f"run: {run_id}\n"
        f"error: {error}\n"
        f"{_log_link(ti, f'{ui}/dags/{dag_id}')}"
    )


def notify_failure(context: dict) -> None:
    """Airflow on_failure_callback: runs once the task has failed for good (after its retries)."""
    try:
        send_alert(build_failure_message(context))
    except Exception as exc:  # noqa: BLE001
        log.warning("could not build or send the failure alert: %s", redact(str(exc)))


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    message = " ".join(sys.argv[1:]) or "capmkt test alert"
    ok = send_alert(message)
    print(
        "delivered"
        if ok
        else "NOT delivered (check ALERT_CHANNEL and the channel's variables; see the log lines above)"
    )
    sys.exit(0 if ok else 1)
