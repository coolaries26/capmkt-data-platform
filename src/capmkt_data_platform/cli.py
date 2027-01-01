"""Command line interface.

    python -m capmkt_data_platform.cli download --date 2026-11-06
    python -m capmkt_data_platform.cli ingest --date today
    python -m capmkt_data_platform.cli ingest-range --start 2025-07-01 --end today
    python -m capmkt_data_platform.cli backfill --start 2025-07-01 --end 2026-11-06   (download only)
    python -m capmkt_data_platform.cli healthcheck
    python -m capmkt_data_platform.cli load-sample

Exit codes (designed for Airflow and Kubernetes):
    0   success (downloaded or loaded, or a valid cached file was reused)
    99  no file on the server  -> Airflow marks the task SKIPPED; the Helm CronJob treats it as success
    1   failure                -> task fails and is retried

The last line printed on stdout is a JSON document, which Airflow can push to
XCom. Logs go to stderr.
"""

from __future__ import annotations

import json
import logging
import os
import time
from collections import Counter
from datetime import date, datetime
from pathlib import Path
from typing import Annotated

import psycopg
import typer

from capmkt_data_platform.dates import parse_trade_date
from capmkt_data_platform.db import connect
from capmkt_data_platform.ingest.loader import (
    SUCCESS,
    load_day,
    record_download_failure,
    record_no_file,
)
from capmkt_data_platform.ingest.nse_client import (
    CACHED,
    DOWNLOADED,
    FAILED,
    NO_FILE,
    NseClient,
    NseError,
    iter_weekdays,
    read_payload_bytes,
)
from capmkt_data_platform.ingest.parser import ParseError, parse_bhavcopy
from capmkt_data_platform.logging_config import configure_logging
from capmkt_data_platform.metadata import MetadataError, load_dataset
from capmkt_data_platform.settings import Settings, get_settings

EXIT_OK = 0
EXIT_FAILED = 1
EXIT_NO_FILE = 99

DATE_FORMAT = "%Y-%m-%d"
log = logging.getLogger(__name__)

app = typer.Typer(
    no_args_is_help=True, add_completion=False, help="capmkt data platform CLI"
)


def build_client(settings: Settings) -> NseClient:
    return NseClient(
        settings.landing_dir,
        timeout=settings.http_timeout_seconds,
        max_attempts=settings.http_max_attempts,
        backoff_seconds=settings.http_backoff_seconds,
    )


def _emit(payload: dict) -> None:
    typer.echo(json.dumps(payload, default=str))


def _parse_day(value: str) -> date:
    """Parse YYYY-MM-DD, 'today' or 'yesterday' (India date) for a CLI option."""
    try:
        return parse_trade_date(value)
    except ValueError as exc:
        raise typer.BadParameter(str(exc)) from exc


# ---------for WSL docker and airflow-----------
def _dsn() -> str:
    # 5432 is the port INSIDE the Docker network. The published host port (for example 5433)
    # is only for tools running on your machine and must never be the default here.
    return (
        f"host={os.environ.get('PGHOST', 'localhost')} "
        f"port={os.environ.get('PGPORT', '5432')} "
        f"dbname={os.environ['PGDATABASE']} "
        f"user={os.environ['PGUSER']} "
        f"password={os.environ['PGPASSWORD']}"
    )


# ---------for WSL docker and airflow-----------


@app.callback()
def main(
    log_level: Annotated[str, typer.Option("--log-level", envvar="LOG_LEVEL")] = "INFO",
    log_file: Annotated[
        Path | None, typer.Option("--log-file", help="Optional log file path")
    ] = None,
) -> None:
    configure_logging(log_level, log_file)


@app.command()
def parse(
    zip_file: Annotated[Path, typer.Argument(help="Landed bhavcopy zip or csv")],
    trade_date: Annotated[datetime, typer.Option("--date", formats=[DATE_FORMAT])],
    dataset: Annotated[str, typer.Option("--dataset")] = "bhavcopy_cm",
) -> None:
    """Validate a landed file and print row counts. Writes nothing."""
    settings = get_settings()
    try:
        cfg = load_dataset(settings.datasets_file, dataset)
        file_format = cfg.get("file_format", "zip")
        raw_csv = read_payload_bytes(zip_file, file_format)
        parsed = parse_bhavcopy(raw_csv, cfg, trade_date.date())
    except (MetadataError, ParseError, NseError) as exc:
        log.error("%s", exc)
        raise typer.Exit(EXIT_FAILED) from exc
    _emit({"columns": len(parsed.columns), "rows": parsed.row_count})


@app.command()
def download(
    trade_date: Annotated[
        datetime, typer.Option("--date", formats=[DATE_FORMAT], help="YYYY-MM-DD")
    ],
    dataset: Annotated[str, typer.Option("--dataset")] = "bhavcopy_cm",
    force: Annotated[
        bool, typer.Option("--force", help="Re-download even if a valid file exists")
    ] = False,
    fail_on_missing: Annotated[
        bool,
        typer.Option(
            "--fail-on-missing",
            help="Exit 1 (retry) instead of 99 (skip) when the file is missing. "
            "Use in Airflow for days already known to be trading days.",
        ),
    ] = False,
) -> None:
    """Download one day's file into data/landing/<dataset>/."""
    settings = get_settings()
    try:
        cfg = load_dataset(settings.datasets_file, dataset)
    except MetadataError as exc:
        log.error("%s", exc)
        raise typer.Exit(EXIT_FAILED) from exc

    client = build_client(settings)
    result = client.download_day(
        dataset, cfg["url_template"], trade_date.date(), force=force
    )
    _emit(result.to_dict())

    if result.status in (DOWNLOADED, CACHED):
        raise typer.Exit(EXIT_OK)
    if result.status == NO_FILE:
        raise typer.Exit(EXIT_FAILED if fail_on_missing else EXIT_NO_FILE)
    raise typer.Exit(EXIT_FAILED)


@app.command()
def backfill(
    start: Annotated[datetime, typer.Option("--start", formats=[DATE_FORMAT])],
    end: Annotated[datetime, typer.Option("--end", formats=[DATE_FORMAT])],
    dataset: Annotated[str, typer.Option("--dataset")] = "bhavcopy_cm",
    pause: Annotated[
        float | None, typer.Option("--pause", help="Seconds between requests")
    ] = None,
    force: Annotated[bool, typer.Option("--force")] = False,
    include_weekends: Annotated[
        bool,
        typer.Option(
            "--include-weekends",
            help="Also try Saturdays and Sundays (special sessions)",
        ),
    ] = False,
) -> None:
    """Download (only) every weekday in a date range. Holidays show up as NO_FILE, which is fine.

    This does NOT load anything into the database. Use `ingest-range` to download and load.
    """
    settings = get_settings()
    try:
        cfg = load_dataset(settings.datasets_file, dataset)
    except MetadataError as exc:
        log.error("%s", exc)
        raise typer.Exit(EXIT_FAILED) from exc

    client = build_client(settings)
    file_format = cfg.get("file_format", "zip")
    results = client.backfill(
        dataset,
        cfg["url_template"],
        start.date(),
        end.date(),
        file_format,
        pause=settings.request_pause_seconds if pause is None else pause,
        force=force,
        include_weekends=include_weekends,
    )
    counts = Counter(r.status for r in results)
    failed_dates = [r.trade_date.isoformat() for r in results if r.status == FAILED]
    _emit({"dataset": dataset, "counts": dict(counts), "failed_dates": failed_dates})
    raise typer.Exit(EXIT_FAILED if failed_dates else EXIT_OK)


def _ingest_one(
    settings: Settings,
    cfg: dict,
    dataset: str,
    day: date,
    *,
    client: NseClient | None = None,
    force: bool = False,
) -> tuple[int, dict]:
    """Download (if needed) and load one trade date. Returns (exit_code, json_payload)."""
    file_format = cfg.get("file_format", "zip")
    download_res = (client or build_client(settings)).download_day(
        dataset, cfg["url_template"], day, file_format, force=force
    )

    audit_conn = data_conn = None
    try:
        audit_conn = connect(settings, autocommit=True)
        if download_res.status == NO_FILE:
            load = record_no_file(audit_conn, dataset, download_res)
        elif download_res.status == FAILED:
            load = record_download_failure(audit_conn, dataset, download_res)
        else:  # DOWNLOADED or CACHED
            data_conn = connect(settings)
            load = load_day(audit_conn, data_conn, dataset, cfg, download_res)
    except (
        psycopg.Error,
        RuntimeError,
    ) as exc:  # database unreachable, or no PGPASSWORD
        log.error("database error: %s", exc)
        return EXIT_FAILED, {
            "download": download_res.to_dict(),
            "load": None,
            "error": str(exc),
        }
    finally:
        for conn in (data_conn, audit_conn):
            if conn is not None:
                conn.close()

    payload = {"download": download_res.to_dict(), "load": load.to_dict()}
    if load.status == SUCCESS:
        return EXIT_OK, payload
    if download_res.status == NO_FILE:
        return EXIT_NO_FILE, payload
    return EXIT_FAILED, payload


@app.command()
def ingest(
    trade_date: Annotated[
        str,
        typer.Option("--date", help="YYYY-MM-DD, 'today' or 'yesterday' (India date)"),
    ],
    dataset: Annotated[str, typer.Option("--dataset")] = "bhavcopy_cm",
    force: Annotated[
        bool, typer.Option("--force", help="Re-download even if a file exists")
    ] = False,
    fail_on_missing: Annotated[
        bool,
        typer.Option(
            "--fail-on-missing",
            help="Exit 1 (retry) instead of 99 (skip) when the file is missing.",
        ),
    ] = False,
) -> None:
    """Download one day's file (if needed) and load it into the raw table."""
    settings = get_settings()
    day = _parse_day(trade_date)
    try:
        cfg = load_dataset(settings.datasets_file, dataset)
    except MetadataError as exc:
        log.error("%s", exc)
        raise typer.Exit(EXIT_FAILED) from exc

    code, payload = _ingest_one(settings, cfg, dataset, day, force=force)
    _emit(payload)
    if code == EXIT_NO_FILE and fail_on_missing:
        code = EXIT_FAILED
    raise typer.Exit(code)


@app.command("ingest-range")
def ingest_range(
    start: Annotated[str, typer.Option("--start", help="YYYY-MM-DD")],
    end: Annotated[
        str, typer.Option("--end", help="YYYY-MM-DD, 'today' or 'yesterday'")
    ] = "today",
    dataset: Annotated[str, typer.Option("--dataset")] = "bhavcopy_cm",
    pause: Annotated[
        float | None, typer.Option("--pause", help="Seconds between dates")
    ] = None,
    force: Annotated[bool, typer.Option("--force")] = False,
) -> None:
    """Download AND load every weekday in a range.

    Safe to re-run: each date is replaced atomically, so repeating a range gives the same
    result. Holidays are reported as NO_FILE and do not fail the run.
    """
    settings = get_settings()
    first, last = _parse_day(start), _parse_day(end)
    if first > last:
        raise typer.BadParameter("--start must not be after --end")
    try:
        cfg = load_dataset(settings.datasets_file, dataset)
    except MetadataError as exc:
        log.error("%s", exc)
        raise typer.Exit(EXIT_FAILED) from exc

    client = build_client(settings)
    pause_seconds = settings.request_pause_seconds if pause is None else pause
    counts: Counter[str] = Counter()
    failed_dates: list[str] = []
    for index, day in enumerate(iter_weekdays(first, last)):
        if index:
            time.sleep(pause_seconds)
        code, _payload = _ingest_one(
            settings, cfg, dataset, day, client=client, force=force
        )
        if code == EXIT_OK:
            status = "LOADED"
        elif code == EXIT_NO_FILE:
            status = "NO_FILE"
        else:
            status = "FAILED"
            failed_dates.append(day.isoformat())
        counts[status] += 1
        log.info("%s %s", day.isoformat(), status)

    _emit({"dataset": dataset, "counts": dict(counts), "failed_dates": failed_dates})
    raise typer.Exit(EXIT_FAILED if failed_dates else EXIT_OK)


# ---------for WSL docker and airflow-----------
@app.command()
def healthcheck() -> None:
    """Connect to Postgres, print schema and row counts. Exit 1 on failure."""
    try:
        with psycopg.connect(_dsn(), connect_timeout=5) as conn, conn.cursor() as cur:
            cur.execute(
                "select count(*) from information_schema.schemata "
                "where schema_name in ('raw','audit','ref','stg','core')"
            )
            schemas = cur.fetchone()[0]
            cur.execute("select count(*) from raw.bhavcopy_cm")
            rows = cur.fetchone()[0]
    except Exception as exc:
        typer.echo(f"UNHEALTHY: {exc}", err=True)
        raise typer.Exit(code=EXIT_FAILED) from exc
    typer.echo(f"OK schemas={schemas} raw.bhavcopy_cm rows={rows}")


@app.command("load-sample")
def load_sample() -> None:
    """Stand-in ingest job: idempotently loads 3 sample rows for a fixed past date."""
    sample_date = date(2026, 11, 13)
    rows = [
        ("AAA", 100, 110, 95, 105, 100),
        ("BBB", 50, 52, 49, 51, 50),
        ("CCC", 200, 210, 198, 205, 199),
    ]
    with psycopg.connect(_dsn()) as conn, conn.cursor() as cur:
        cur.execute("delete from raw.bhavcopy_cm where trade_date = %s", (sample_date,))
        cur.execute(
            "update audit.ingestion_log set status = 'SUPERSEDED' "
            "where dataset = 'sample' and trade_date = %s and status = 'SUCCESS'",
            (sample_date,),
        )
        cur.execute(
            "insert into audit.ingestion_log (dataset, trade_date, source_url, status, rows_loaded, finished_at) "
            "values ('sample', %s, 'local://sample', 'SUCCESS', %s, now()) returning load_id",
            (sample_date, len(rows)),
        )
        load_id = cur.fetchone()[0]
        cur.executemany(
            "insert into raw.bhavcopy_cm (load_id, trade_date, symbol, series, open_price, high_price, "
            "low_price, close_price, prev_close_price) values (%s, %s, %s, 'EQ', %s, %s, %s, %s, %s)",
            [(load_id, sample_date, *r) for r in rows],
        )
    typer.echo(f"loaded {len(rows)} sample rows, load_id={load_id}")


@app.command("generate-trades")
def generate_trades_cmd(
    batch_id: Annotated[
        str, typer.Option("--batch-id", help="Batch identifier for idempotent reload")
    ] = "sim-v1",
    trade_date: Annotated[
        str | None,
        typer.Option(
            "--trade-date",
            help="Optional single date (YYYY-MM-DD, 'today', 'yesterday')",
        ),
    ] = None,
    trades_per_day: Annotated[
        int,
        typer.Option(
            "--trades-per-day", help="Synthetic trades sampled per trading day"
        ),
    ] = 50,
    break_rate: Annotated[
        float,
        typer.Option(
            "--break-rate", help="Fraction of trades with injected breaks (0.02 = 2%)"
        ),
    ] = 0.02,
    seed: Annotated[
        int, typer.Option("--seed", help="Random seed for reproducibility")
    ] = 42,
) -> None:
    """Generate synthetic trades in raw.sim_trades with controlled reconciliation breaks."""
    from capmkt_data_platform.sim.generate_trades import generate_sim_trades

    target_date = _parse_day(trade_date) if trade_date else None
    settings = get_settings()
    conn = None
    try:
        conn = connect(settings)
        stats = generate_sim_trades(
            conn,
            batch_id=batch_id,
            trade_date=target_date,
            trades_per_day=trades_per_day,
            break_rate=break_rate,
            seed=seed,
        )
    except (psycopg.Error, RuntimeError) as exc:
        log.error("generate-trades failed: %s", exc)
        raise typer.Exit(EXIT_FAILED) from exc
    finally:
        if conn is not None:
            conn.close()

    _emit({"batch_id": batch_id, "trade_date": target_date, **stats})
    raise typer.Exit(EXIT_OK)


from capmkt_data_platform.calendar_cli import register

register(app)
# ---------for WSL docker and airflow-----------

if __name__ == "__main__":
    app()
