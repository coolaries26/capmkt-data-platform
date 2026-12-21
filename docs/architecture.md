# Architecture

A container-first pipeline for NSE end-of-day equity data. One image does the work, Kubernetes runs it, Airflow schedules
it, dbt models it, Postgres stores it. This page describes what exists **today**; the last section lists what does not.

## 1. Data flow

```mermaid
flowchart LR
    NSE["NSE archive files<br/>(daily zip with one CSV)"] -->|"HTTPS, retries,<br/>checksum"| ING["ingest (CLI in container)"]
    ING --> RAW[("Postgres<br/>raw + audit")]
    RAW --> DBT["dbt build<br/>stg, int, core,<br/>monitoring, snapshot, tests"]
    DBT --> MARTS[("Postgres marts<br/>core, monitoring, snapshots")]
    MARTS --> UI["Streamlit dashboard"]
    AF["Airflow DAG capmkt_daily<br/>19:30 IST, Mon-Fri"] -.->|"KubernetesPodOperator"| ING
    AF -.->|"KubernetesPodOperator"| DBT
```

The DAG has two tasks, `ingest` then `dbt_build`. Each runs as a short-lived pod from the same image. `ingest` exits with
code **99** when the exchange published no file (a holiday); Airflow marks that task *skipped* and skips the rest, so a holiday is
neither a failure nor a retry.

## 2. Where things run

| Piece | Runs in | Notes |
| ----- | ------- | ----- |
| Editor, browser, DBeaver | Windows | reach WSL services on `localhost` |
| Docker Engine, kind, kubectl, helm, make, uv | WSL2 Ubuntu | repo clone at `~/projects/capmkt-data-platform` |
| Pipeline image `capmkt:<tag>` | Docker, loaded into kind | one image for ingest, dbt and the dashboard |
| Kubernetes cluster | kind: 1 control plane, 2 workers | local stand-in for a managed cluster |
| Cluster Postgres (`postgres-0`) | StatefulSet with a PVC | holds the pipeline data |
| Compose Postgres | Docker Compose | dev database and Airflow's metadata database |
| Airflow 3 | local process (`airflow standalone`) in its own virtualenv | tasks still run as pods in the cluster |
| Streamlit dashboard | Deployment in the cluster | port-forwarded to `localhost:8502` |
| Headlamp | Deployment in the cluster | cluster UI, port-forwarded to `localhost:8085` |

Everything under `Makefile` is the interface: `make release TAG=x.y.z` builds, loads into kind, deploys, and points the DAG at the
new tag in one step.

## 3. Data model

| Schema | Built by | Contents |
| ------ | -------- | -------- |
| `raw` | Python loader | exact source rows, partitioned by `trade_date`, immutable (a trigger blocks UPDATE) |
| `audit` | Python loader | one row per load attempt: status, row counts, checksum, timings |
| `ref` | dbt seeds | `meta_columns`, `meta_dq_rules`, generated from `config/datasets.yml` |
| `stg` | dbt view | typed, renamed columns from metadata; only rows of successful `bhavcopy_cm` loads |
| `int` | dbt view | latest attributes per security |
| `core` | dbt | `fct_daily_prices` (incremental), `dim_security`, `daily_market_summary` |
| `monitoring` | dbt | `ingestion_health`: one row per expected trading day, with gaps and fact-table sync |
| `snapshots` | dbt snapshot | SCD Type 2 history of security name, ISIN and type |

## 4. Design decisions and the reasoning

| Decision | Why | Cost |
| -------- | --- | ---- |
| **Metadata-driven**: `config/datasets.yml` drives columns, transforms and data-quality rules; a script turns it into dbt seeds | adding a column or a rule is a YAML change, not new SQL | one more generated artefact; CI checks it is in sync |
| **Idempotent loads**: each trade date is replaced in a single transaction, with one SUCCESS audit row per date | retries and backfills are safe to repeat | a symbol that disappears from a reload needs a full refresh to clear |
| **Raw is immutable and audited** | every table row traces to a load, a file and a checksum | extra storage |
| **Exit code 99 for "no file"** | separates holidays from failures for Airflow and Kubernetes | callers must know the convention (documented in the CLI) |
| **Incremental fact table keyed on load time** | picks up new days, corrected reloads and historical backfills | rows loaded in the last 24 hours are reprocessed each run (harmless: delete+insert) |
| **`ingestion_health` plus a sync test** | gaps and stale facts announce themselves | the expected-days window needs `health_since` once history is partial |
| **One image for every role** | one thing to build, scan, tag and deploy | 1.15 GB; a lean pipeline image and a separate dashboard image are the next step |
| **Non-root (UID 10001), no secrets in images** | least privilege; `.env` never enters an image (`.dockerignore`) | writable paths must be created explicitly |
| **Airflow outside the cluster for now** | the laptop has limited memory; the tasks still run as pods | it is not Airflow-on-Kubernetes (see section 6) |
| **Pods use `ndots: 1`** | stops search-domain suffixes from hijacking external lookups on this network | needs setting on every batch pod |

## 5. Operations

- **Daily run:** Airflow `capmkt_daily` at 19:30 IST on weekdays, retries 3 times, 15 minutes apart.
- **Backfill:** Airflow's backfill feature on the same DAG, or `ingest-range` as a Kubernetes Job (`helm upgrade --set backfill.enabled=true ...`).
- **Health:** `monitoring.ingestion_health` and the dashboard's first tab; dbt warns on missing days and on a fact table out of step with raw.
- **Reproducibility:** CI runs lint, unit tests, seed check, `dbt parse`, a `dbt build` on an empty Postgres, and only then builds the
  image. Images are published to GHCR on version tags.
- **State check:** `bash scripts/status_snapshot.sh` writes a redacted report of the repo, cluster, Airflow and database.

## 6. What is not built (yet)

- AWS (S3 landing zone, IAM, ECR, ECS or EKS) and Snowflake: not started.
- Airflow on Kubernetes through the official Helm chart: Airflow runs locally.
- A trading-day task, failure alerts and a data-quality results table in the DAG.
- Corporate-action adjustment, simulated trades with injected breaks, and reconciliation.
- Jenkins. CI is GitHub Actions only.
- The Postgres in the cluster stands in for a real warehouse; the cluster is a local kind cluster, not EKS.
