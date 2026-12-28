# Architecture

A container-first data platform for Indian equity market data (NSE end-of-day UDiFF Bhavcopy files). One multi-stage image runs the pipeline and dashboard, a 3-node Kind cluster hosts the workloads and hardened PostgreSQL 16 StatefulSet, Airflow 3.1.8 orchestrates daily runs via `KubernetesPodOperator`, and dbt transforms raw archives into analytical and monitoring marts.

This document describes the architecture **as built today**, along with design trade-offs, operational runbooks, and planned cloud/warehouse extensions.

---

## 1. End-to-End Data & Control Flow

```mermaid
flowchart LR
    NSE["NSE Archives<br/>(daily zip with CSV)"] -->|"HTTPS, cookie warm-up,<br/>retries, SHA-256"| ING["ingest (CLI Pod)"]
    ING -->|"COPY + DELETE/INSERT<br/>TLSv1.2+ / SCRAM"| RAW[("Cluster Postgres 16<br/>raw (ts_data1..4) + audit")]
    RAW --> DBT["dbt build & snapshot<br/>stg → int → core, monitoring, dq"]
    DBT --> MARTS[("Cluster Postgres 16<br/>core, monitoring, snapshots")]
    MARTS -->|"PGSSLMODE=require"| UI["Streamlit Dashboard<br/>(Deployment)"]

    AF["Airflow 3.1.8 (WSL)<br/>capmkt_daily (19:30 IST)"] -.->|"KubernetesPodOperator<br/>(ndots: 1)"| CHK["is-trading-day"]
    CHK -.->|"exit 0 (open) / 99 (holiday)"| ING
    ING -.-> DBT
    DBT -.-> CAL["load-calendar"]

    OV["OpenVINO Pod<br/>(/dev/dxg Intel UHD 620)"] -.->|"Side-Quest<br/>GPU Analytics"| MARTS
```

### Pipeline Execution & Exit-Code Contract
* **`check_trading_day` (`is-trading-day`):** Checks `ref.trading_calendar`. Exits **`99`** on known weekends/holidays so Airflow marks the task and all downstream steps *skipped* rather than failed.
* **`ingest` (`ingest --dataset bhavcopy_cm`):** Downloads the UDiFF zip archive, validates headers against `config/datasets.yml`, loads via PostgreSQL `COPY` inside a single `DELETE + INSERT` transaction per `trade_date`, and records status/checksums in `audit.ingestion_log`. Also exits **`99`** if NSE has not published a file.
* **`dbt_build` (`dbt build`):** Runs seeds (`meta_columns`, `meta_dq_rules`), views (`stg`, `int`), SCD Type 2 snapshots (`snap_security_master`), incremental facts (`fct_daily_prices`), marts (`core`, `monitoring`), and generic/custom data-quality tests (`dq`).
* **`refresh_calendar` (`load-calendar`):** Runs with `trigger_rule="none_failed"` so observed holidays or no-file dates fold back into `ref.trading_calendar`.

---

## 2. Deployment Topology (Windows, WSL2, & Kind)

| Component | Runtime Environment | Network / Port Exposure | Role & Responsibility |
| --------- | ------------------- | ----------------------- | --------------------- |
| **Editor, Browser, DBeaver** | Windows 11 Host | Connects to `127.0.0.1` | VS Code (Remote-WSL), DBeaver SQL client, Streamlit & Headlamp web UIs |
| **WSL2 Ubuntu 22.04 VM** | Host OS (`8 GB` RAM, `6` vCPU, `mirrored` net) | `localhost` shared with Windows | Hosts Docker Engine, Kind nodes, Airflow 3.1.8, and `portforward.sh` tunnels |
| **Pipeline & UI Image (`capmkt:0.3.2`)** | Docker (`runtime` target in `Dockerfile`) | Loaded into Kind (`crictl`) | Non-root (`UID 10001`), `uv`-locked Python 3.11 + `dbt-core 1.11` + `streamlit` |
| **Cluster Postgres (`postgres-0`)** | Kind StatefulSet (`capmkt-postgres:16`) | ClusterIP `5432`, NodePort `30432`, Host `127.0.0.1:5434` (`socat`) | **Primary warehouse (`capmkt`) & Airflow state (`airflow_meta`)** |
| **Compose Postgres (`capmkt-postgres`)** | Docker Compose on WSL | Host `127.0.0.1:5433` → `5432` | Isolated local dev/test database (`make db-up` / `make psql`) |
| **Airflow 3.1.8 (`airflow standalone`)** | WSL process (`~/airflow/.venv`) | UI `http://localhost:8080` | Schedules `capmkt_daily`; connects to `airflow_meta` on `<KIND_IP>:30432` (`sslmode=require`) |
| **Streamlit Dashboard** | Kind Deployment (`capmkt-streamlit`) | Port-forwarded to `http://localhost:8502` | Visualizes market summaries, price trends, and `ingestion_health` |
| **Headlamp K8s UI** | Kind Deployment (`kube-system:headlamp`) | Port-forwarded to `http://localhost:8085` | Cluster observability UI authenticated via `kube-system:headlamp-admin` (`cluster-admin`) |
| **OpenVINO GPU Pod** | Kind Deployment (`openvino`) | Privileged + `/dev/dxg` + `/usr/lib/wsl` | Intel UHD 620 (`0x3ea0`) iGPU hardware acceleration & benchmark runner |

---

## 3. Hardened PostgreSQL 16 & Storage Architecture

`postgres-0` is designed to mirror production cloud storage and security practices locally:

### 3.1 Storage & Tablespace Distribution (6 PVCs)

| PVC Name | Size | Mount Path | Purpose |
| -------- | ---- | ---------- | ------- |
| `data` | `2Gi` | `/var/lib/postgresql/data` | Base `PGDATA` (`/var/lib/postgresql/data/pgdata`) & system catalogs |
| `data1` | `15Gi` | `/var/lib/postgresql/data1` | Tablespace `ts_data1` (`/ts` subdir) — round-robin `raw.bhavcopy_cm_*` & `core.*` tables/indexes |
| `data2` | `15Gi` | `/var/lib/postgresql/data2` | Tablespace `ts_data2` (`/ts` subdir) — round-robin `raw.bhavcopy_cm_*` & `core.*` tables/indexes |
| `data3` | `15Gi` | `/var/lib/postgresql/data3` | Tablespace `ts_data3` (`/ts` subdir) — round-robin `raw.bhavcopy_cm_*` & `core.*` tables/indexes |
| `data4` | `15Gi` | `/var/lib/postgresql/data4` | Tablespace `ts_data4` (`/ts` subdir) — round-robin `raw.bhavcopy_cm_*` & `core.*` tables/indexes |
| `pg-logs` | `5Gi` | `/var/log/postgresql` | Isolated WAL/connection audit logs (`1d` / `50MB` rotation) |

### 3.2 Transport Security, Authentication, & Tuning
* **TLSv1.2+ & SCRAM-SHA-256:** `postgresql.conf` enforces `ssl = on` (`ssl_min_protocol_version = 'TLSv1.2'`) and `password_encryption = 'scram-sha-256'`. `pg_hba.conf` requires `scram-sha-256` on local sockets and `hostssl` connections, while explicitly rejecting unencrypted TCP connections (`hostnossl all all 0.0.0.0/0 reject`).
* **Non-Root Certificate Injection (`fix-permissions` initContainer):** Kubernetes mounts the `postgres-ssl` Secret (`server.crt`, `server.key`) as `root`. Before PostgreSQL starts, `fix-permissions` copies both files into an in-memory `emptyDir` (`/var/lib/postgresql/ssl`), sets `chmod 600` on `server.key`, and applies `chown -R 999:999` across all data, SSL, and log directories so the engine runs strictly as UID `999`.
* **Resource & Autovacuum Profile:** Configured with `1Gi` memory request / `2Gi` limit (eliminating prior OOM kills), `shared_buffers = 512MB`, `effective_cache_size = 1536MB`, `work_mem = 12MB`, `max_wal_size = 1GB`, and tuned autovacuum thresholds (`scale_factor = 0.05` vacuum / `0.02` analyze).
* **Side-by-Side Upgrade Readiness:** Custom image `capmkt-postgres:16` symlinks `/usr/lib/postgresql/16` to `/psql/16` and prepends `/psql/16/bin` to `PATH`.

---

## 4. Data Warehouse Model

| Schema | Built By | Key Objects & Behavior |
| ------ | -------- | ---------------------- |
| `raw` | Python loader | `bhavcopy_cm` (range-partitioned by `trade_date` across `ts_data1–ts_data4`), `sim_trades`. Protected by a `BEFORE UPDATE` trigger enforcing immutability (`DELETE + INSERT` only) and `BEFORE INSERT` normalization/hashing. |
| `audit` | Python loader | `ingestion_log` tracking `load_id`, `source_url`, `file_sha256`, `rows_in_file`, `rows_loaded`, and status (`STARTED`, `SUCCESS`, `NO_FILE`, `FAILED`, `SUPERSEDED`). Partial unique index guarantees at most one `SUCCESS` per `(dataset, trade_date)`. |
| `ref` | Python & dbt seeds | `trading_calendar`, plus `meta_columns` and `meta_dq_rules` synced from `config/datasets.yml`. |
| `stg` | dbt (`view`) | `stg_bhavcopy_cm` generated dynamically via `stg_select('bhavcopy_cm')`, filtering to `SUCCESS` loads. |
| `int` | dbt (`view`) | `int_security_latest` (latest attributes and surrogate `security_key` per `isin + series`). |
| `core` | dbt (`table` / `incremental`) | `fct_daily_prices` (`delete+insert` incremental with 3-day late-arrival lookback), `dim_security`, `daily_market_summary`. |
| `monitoring` | dbt (`table`) | `ingestion_health` (expected vs. loaded trading days, `out_of_sync` check), `dq_daily_summary`, `dq_latest`. |
| `snapshots` | dbt (`snapshot`) | `snap_security_master` (SCD Type 2 tracking changes in `symbol`, `series`, and `instrument_name`). |
| `dq` | dbt (`store_failures`) | Failing rows captured automatically by `metadata_dq` generic tests. |

---

## 5. Key Architectural Decisions & Trade-Offs

| Decision | Rationale | Trade-Off / Operational Cost |
| -------- | --------- | ---------------------------- |
| **Metadata-driven (`config/datasets.yml`)** | Adding columns, casts, or DQ rules requires editing YAML and running `sync_metadata_to_seeds.py`, avoiding repetitive SQL rewrites. | Generated seed CSVs must stay in sync with YAML (enforced by `--check` in CI). |
| **Idempotent `DELETE + INSERT` per `trade_date`** | Re-running failed dates or backfills replaces rows atomically in one transaction and marks prior audit rows `SUPERSEDED`. | Full-date replacement rather than row-level `UPSERT` (acceptable at ~2,500–3,000 rows/day). |
| **`socat` TCP tunnel (`5434`) vs. `kubectl port-forward`** | `kubectl port-forward` drops long-lived JDBC/SSL sessions over SPDY during large DBeaver queries; `socat` forwards raw TCP directly to Kind NodePort `30432`. | Requires `socat` installed on WSL host (automated via `scripts/bootstrap_host.sh`). |
| **Multi-stage `Dockerfile` (`runtime` & `postgres` targets)** | Keeps Python pipeline/dashboard image (`UID 10001`) and custom Postgres 16 image (`UID 999`) defined in one repository. | Builds must explicitly pass `--target runtime` or `--target postgres` (enforced in `Makefile` and `verify_full_rebuild.sh`). |
| **Pods configured with `ndots: 1`** | Prevents home/corporate router wildcard DNS search domains from hijacking single-label or external hostnames (`https://nseindia.com`). | Must be declared in pod specs (`KubernetesPodOperator` and Helm templates). |
| **Airflow 3 in local WSL `venv` + `K8s task pods`** | Keeps laptop memory under the `8 GB` WSL ceiling while still executing every pipeline step inside isolated Kubernetes pods (`KubernetesPodOperator`). | Hybrid control plane until Airflow moves into Kubernetes via Helm in Phase 5. |
| **OpenVINO Intel UHD 620 passthrough (`/dev/dxg`)** | Enables GPU-accelerated inference/analytics on host integrated graphics inside Kind (`p50 2.56 ms` vs `CPU 6.77 ms` on MLP benchmark). | Requires `privileged: true` and WSL host mounts (`/dev/dxg`, `/usr/lib/wsl`); non-portable to cloud nodes without GPU device plugins. |


## 6. Operations & Disaster Recovery Automation

- **Greenfield Host Provisioning (scripts/bootstrap_host.sh):** Installs OS packages (socat, postgresql-client, openssl, netcat-openbsd, make), CLIs (uv, kubectl, kind, helm), syncs .venv with pip seeded for VS Code, and builds the isolated Airflow 3.1.8 environment (~/airflow/.venv + ~/airflow/env.sh).
- **End-to-End Cluster Rebuild & Verification (scripts/verify_full_rebuild.sh):** Executes preflight checks, dumps globals.sql, capmkt_clean.sql, and airflow_meta_clean.sql, destroys and recreates the 3-node Kind cluster, rebuilds/loads images, recreates ts_data1–ts_data4, restores databases via kubectl cp, restarts tunnels/Airflow, and asserts SSL enforcement (sslmode=require pass / sslmode=disable reject), socat tunnel health, Streamlit health, and OpenVINO ['CPU', 'GPU'] detection.
- **Tunnel & Service Lifecycle (Makefile):**
  - `make release TAG=x.y.z` — builds, loads into Kind, deploys Helm chart, and updates Airflow's capmkt_image variable.
  - `make pf-start | pf-status | pf-stop` — manages background socat (5434) and kubectl port-forward (8502, 8085) loops.
  - `make airflow-up | airflow-status | airflow-logs` — manages local Airflow 3.1.8 services (http://localhost:8080).
  - `bash scripts/status_snapshot.sh` — generates a redacted point-in-time diagnostic audit of Git, Docker, Kind, Helm, Airflow, and Postgres.

# 7. Planned Extensions (Phases 3–6)

- **Phase 3 — AWS Infrastructure (Terraform + LocalStack / Live Sprint):** S3 raw/curated buckets with versioning and lifecycle rules, ECR, least-privilege IAM roles, GitHub Actions OIDC authentication, Secrets Manager, and ECS Fargate scheduling.
- **Phase 4 — Snowflake Warehouse:** RBAC role hierarchy (RAW_LOADER, TRANSFORMER, ANALYST), auto-suspending warehouses, external S3 stages with COPY INTO, dbt-snowflake SQL portability via adapter.dispatch, dynamic tables, and column masking policies.
- **Phase 5 — Full In-Cluster Orchestration & Enterprise CI/CD:** Migrating Airflow into Kubernetes via the official Helm chart and adding a Jenkinsfile (lint → test → build → Trivy scan → helm upgrade).
- **Phase 6 — Capital-Markets Domain Depth:** Corporate-action price adjustments (fct_daily_prices_adj), synthetic trade generation with injected breaks (sim_trades) and reconciliation marts (recon_trade_breaks, recon_summary), second NSE dataset onboarding via datasets.yml, and OpenVINO analytical batch workloads.

## 8. What is not built (yet)

- AWS (S3 landing zone, IAM, ECR, ECS or EKS) and Snowflake: not started.
- Airflow on Kubernetes through the official Helm chart: Airflow runs locally.
- Corporate-action adjustment, simulated trades with injected breaks, and reconciliation.
- Jenkins. CI is GitHub Actions only.
- The Postgres in the cluster stands in for a real warehouse; the cluster is a local kind cluster, not EKS.
