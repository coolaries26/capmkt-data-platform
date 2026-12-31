# Capital Markets Data Platform

A container-first data platform for Indian equity market data (NSE end-of-day UDiFF Bhavcopy files).
Python and dbt on hardened PostgreSQL 16, orchestrated with Airflow 3, packaged with multi-stage Docker, deployed on Kubernetes (Kind + Helm), with Intel GPU acceleration (OpenVINO) and CI/CD via GitHub Actions.
(can be provisioned on AWS with Terraform), orchestrated with Airflow, shipped with Jenkins.

**Owner:** Alok Srivastava | **Python:** 3.11 | **Package manager:** uv | **Roadmap start:** 19 Nov 2026

> **Honest status:** This is a personal engineering portfolio project built to practise production-style data operations. It uses free public NSE data and is not a claim of production capital-markets employment. The roadmap below is the single source of truth for what is built and what remains. Tick boxes only when the deliverable exists in the repo.

---

## 1. What this project demonstrates

| Skill | Where to look in this repo | Phase |
| ----- | -------------------------- | ----- |
| **Docker & Supply Chain** | Multi-stage `Dockerfile` (`runtime` & custom `postgres` stages, `uv` locked builds, non-root UID `10001`), `docker-compose.yml`, `.dockerignore`, GitHub Actions CI publishing to GHCR | 1 |
| **Kubernetes & Helm** | 3-node Kind cluster (`1` control-plane, `2` workers), hardened Postgres 16 `StatefulSet` (6 PVCs, TLSv1.2+, `scram-sha-256`, `fix-permissions` initContainer), `Deployment`, `CronJob`, `Charts/capmkt` Helm chart, Headlamp RBAC UI | 1 |
| **Core Data Engineering** | `src/capmkt_data_platform/`, `config/datasets.yml` (metadata-driven schema & DQ rules), idempotent `DELETE + INSERT` loads, SHA-256 checksums, immutable raw triggers, `dbt` (`stg` → `int` → `core` / `monitoring` / `snapshots` / `dq`) | 2 |
| **Orchestration & Ops** | Airflow 3.1.8 (`KubernetesPodOperator` launching task pods in Kind), multi-channel failure alerts (`capmkt_alerts.py`), greenfield host bootstrapper (`bootstrap_host.sh`), automated cluster rebuild & verification (`verify_full_rebuild.sh`), `socat` SSL tunnels (`portforward.sh`) | 1, 2, 5 |
| **Hardware Acceleration (Side-Quest)** | `docker/openvino/Dockerfile`, `scripts/ov_bench.py` — Intel UHD 620 iGPU (`/dev/dxg` + `/usr/lib/wsl` passthrough into Kind) benchmarked against CPU | Side-Quest |
| **Cloud & Warehouse Portability** | AWS (S3, IAM, ECR, ECS/EKS, Secrets Manager via Terraform / LocalStack) and Snowflake (RBAC, external stages, `adapter.dispatch`) | 3, 4 |
| Jenkins, CI/CD | , `Jenkinsfile`, `.github/workflows/` | 5 |
| Capital-markets depth, scraping, provider onboarding | `dbt/models/marts/`, `src/.../ingest/`, a second dataset added through YAML only | 6 |

---

## 2. Architecture
### 2.0 Current Local Kubernetes & WSL Architecture
WINDOWS HOST (Browser & GUI Tools)
```
╔═════════════════════╤═════════════════════╤═════════════════════╗
║   DBeaver / psql    ║    Streamlit UI     ║   Headlamp K8s UI   ║
║  127.0.0.1:5434     ║   localhost:8502    ║   localhost:8085    ║
╠══════════╤══════════╪══════════╤══════════╪══════════╤══════════╣
║ (socat TCP)         │ (kubectl pf)        │ (kubectl pf)        ║
╠═════════════════════╪═════════════════════╪═════════════════════╣
║        ▼            |         ▼           |          ▼          ║
╠═════════════════════╧═════════════════════╧═════════════════════╣
║                 WSL2 UBUNTU 22.04 (8 GB RAM / 6 vCPU)           ║
║                                                                 ║
║  ╔═══════════════════════════╗   ╔═══════════════════════════╗  ║
║  ║   Airflow 3.1.8 (Local)   ║   ║  Compose Postgres (5433)  ║  ║
║  ║  ~/airflow/.venv          ║   ║  capmkt-postgres (dev/CI) ║  ║
║  ║  DAG: capmkt_daily        ║   ╚═══════════════════════════╝  ║
║  ╚═════════════┬═════════════╝                                  ║
║                │ KubernetesPodOperator + NodePort 30432 (SSL)   ║
║                ▼                                                ║
║  ╔═══════════════════════════════════════════════════════════╗  ║
║  ║            KIND CLUSTER: capmkt (3 Nodes)                 ║  ║
║  ║                                                           ║  ║
║  ║  ╔══════════════════════╗   ╔══════════════════════════╗  ║  ║
║  ║  ║  postgres-0 (StS)    ║   ║  Task Pods (ephemeral)   ║  ║  ║
║  ║  ║  • PG 16 + TLSv1.2+  ║◄──┤  • is-trading-day        ║  ║  ║
║  ║  ║  • scram-sha-256     ║   ║  • ingest (bhavcopy_cm)  ║  ║  ║
║  ║  ║  • 6 PVCs:           ║   ║  • dbt build / snapshot  ║  ║  ║
║  ║  ║    data, pg-logs,    ║   ║  • load-calendar         ║  ║  ║
║  ║  ║    ts_data1..4       ║   ╚════════════════════════──╝  ║  ║
║  ║  ║  • DBs: capmkt,      ║                                 ║  ║
║  ║  ║    airflow_meta      ║   ╔══════════════════════════╗  ║  ║
║  ║  ╚══════════════════════╝   ║  Deployments             ║  ║  ║
║  ║                             ║  • capmkt-streamlit      ║  ║  ║
║  ║  ╔══════════════════════╗   ║  • openvino (/dev/dxg)   ║  ║  ║
║  ║  ║ kube-system:headlamp ║   ╚══════════════════════════╝  ║  ║
║  ║  ╚══════════════════════╝                                 ║  ║
║  ╚═══════════════════════════════════════════════════════════╝  ║
╚═════════════════════════════════════════════════════════════════╝
```
### 2.1 Target architecture (end of Phase 5)

```
 SOURCES                  LANDING                 WAREHOUSE                    SERVING
 NSE archives ──╗
 Web scraping ──┼──►  S3 raw bucket  ──►  Snowflake RAW  ──►  dbt  ──►  Snowflake marts ──► Streamlit
 Vendor files ──╝     (immutable,           (COPY INTO via     (stg → int → core,
                       checksummed)          external stage)    recon, monitoring)
                          ▲                                          ▲
                          │                                          │
  Airflow (on Kubernetes) ┴── KubernetesPodOperator ── runs the pipeline image (ECR)

  Jenkins: lint → test → build image → scan → push → helm upgrade
  Terraform: S3, IAM, ECR, ECS/EKS, Secrets Manager, Snowflake roles and warehouses
```
### 2.2 Local architecture (Phases 1 and 2)
```
 NSE archives (HTTP, zip/csv)
        │
        ▼
 pipeline image (Docker)  ──►  Postgres 16 (compose, or StatefulSet on kind)
   ingest │ dbt │ dq                │ raw → stg → int → core / recon / monitoring
        ▲                           ▼
 K8s CronJob (19:30 IST, Mon-Fri)  Streamlit dashboard (Deployment + Service)
```
### 2.3 Data Warehouse Layers

| Layer        | Schema                        | Built by              | Purpose                                         |
| ----- | ------ | -------- | ------- |
| **Landing / Raw** | `raw` | Python loader (`COPY`) | Exact source rows partitioned by `trade_date` (`ts_data1–ts_data4`), immutable (`UPDATE` blocked by trigger) |
| **Audit** | `audit` | Python & triggers | Every download/load attempt (`load_id`, SHA-256 checksum, HTTP status, row counts) |
| **Reference** | `ref` | Python & dbt seeds | `trading_calendar`, generated `meta_columns`, `meta_dq_rules` |
| **Staging** | `stg` | dbt (metadata-driven) | Typed, cleaned, renamed views generated dynamically via `stg_select()` |
| **Intermediate** | `int` | dbt | Business-logic building blocks (`int_security_latest`, adjustment factors) |
| **Marts** | `core`, `recon`, `monitoring` | dbt | Facts, dimensions, daily market summary, ingestion health, DQ summaries |
| **Snapshots** | `snapshots` | dbt | SCD Type 2 security master (`snap_security_master`) |
| **Data Quality** | `dq` | dbt `store_failures` | Failed-row evidence tables captured by `metadata_dq` generic tests |

### 2.4 Design principles

1. **Container-first.** Nothing is installed on the host except Docker, kubectl and git. If it
   runs in compose it runs on Kubernetes, with the same image.
2. **Metadata-driven.** `config/datasets.yml` is the single source of truth for URLs, column
   mappings, types, keys and DQ rules. Adding a dataset is a YAML change plus a sync, not new SQL.
3. **Idempotent loads.** Reloading a trade date deletes and re-inserts that date in one transaction.
4. **Raw is immutable and auditable.** A trigger blocks UPDATE on raw tables. Every load has a
   `load_id`, a file checksum and row counts.
5. **Secrets never enter git or images.** Configuration comes from the environment, Kubernetes
   Secrets, then AWS Secrets Manager.
6. **Same models, two warehouses.** Postgres for fast local development, Snowflake as the target.
   Dialect differences are handled with `adapter.dispatch`, not forks.

### 2.5 Postgresql db connection details:
> At the moment there are 2 PostgreSQL server, and they do different jobs, and the real problem isn't resource use, it's that the two hold different data. Here is what each one is for:

> Originally, Postgres ran in WSL/Docker Compose on port `5433` while Kubernetes was introduced on port `5434`. Once the 2025/2026 backfill was migrated into the Kind cluster, each instance was assigned a strict, non-overlapping role in `Makefile`:

| | Compose Postgres (`make db-up`) | Cluster Postgres (`make helm-up`) |
| - | --- | --- |

| Attribute | Cluster Postgres (`postgres-0` in Kind) — **Primary** | Compose Postgres (`capmkt-postgres`) — **Local Dev / CI** |
| --------- | ----------------------------------------------------- | --------------------------------------------------------- |
| **Data** | Your local dev loads | What the Pods loaded (the 3,732 rows) |
| **Management** | `make helm-up` / `make psql-k8s` | `make db-up` / `make db-down` / `make psql` |
| **Where it runs** | A StatefulSet inside kind | Docker on WSL, host port 5433 |
| **Who uses it** | The pipeline Jobs and CronJob, the cluster dashboard, Airflow's metadata (`airflow_meta`) |  local `uv run` commands and tests, Windows tools | 
| **Ports** | ClusterIP `5432`, NodePort `30432`, Host `127.0.0.1:5434` (via `socat`) | Host `127.0.0.1:5433` → Container `5432` |
| **Databases** | `capmkt` (2025/2026 market dataset) & `airflow_meta` (Airflow 3 state) | Local unit/integration tests & scratch development |
| **Security** | TLSv1.2+ (`ssl = on`), `scram-sha-256`, `hostnossl ... reject` | Standard local development auth |


**Keep both, but give each one a fixed role.**
- **Compose Postgres:** Airflow's metadata and local development. This is the one Airflow needs running, because Airflow lives in WSL and expects it on `localhost:5433`.
- **Cluster Postgres:** pipeline data, whenever the pipeline runs on Kubernetes. This is the one that matters for the portfolio.
- **Stop what you no longer need:** the compose pipeline services are now redundant. `docker compose stop streamlit` frees memory, and so does `kind delete cluster` when you aren't working on Kubernetes. A Postgres idle costs very little, so memory isn't the main reason to simplify.

**To avoid mixing them up, added a helper target** to Makefile (TAB-indented):

```make
# Compose Postgres (capmkt-postgres) — Local Dev / CI
psql:
	docker compose exec -it postgres sh -c 'psql -U "$$POSTGRES_USER" -d "$$POSTGRES_DB"'

# The Postgres INSIDE the kind cluster (the compose one is `make psql`)
psql-k8s:
	kubectl -n capmkt exec -it postgres-0 -- sh -c 'psql -U "$$POSTGRES_USER" -d "$$POSTGRES_DB"'
```

`make psql` is the compose database, and `make psql-k8s` is the cluster one. For a GUI tool such as DBeaver, run `kubectl -n capmkt port-forward svc/postgres 5434:5432` and connect to `localhost:5434`.

**Could they be merged into one?** Two ways, and I'd avoid both for now:
1. **Pods use the compose Postgres.** This works if you join that container to kind's Docker network, or use the network's gateway address, but it's fragile. Your network's `domain.name` wildcard DNS (the problem we just fixed) also hijacks single-word external names like `capmkt-postgres` from inside pods. You would have to use a trailing-dot name or an IP.
2. **Compose Postgres only for Airflow, with SQLite instead.** Airflow's default SQLite is fine for a single-machine dev setup, so compose Postgres could go away completely. You already got the Postgres metadata database working, so I'd leave it unless you want one fewer moving part.
---
## 3. Infrastructure & Hardening Details

### 3.1 Hardened PostgreSQL 16 StatefulSet & Tablespace Partitioning
The cluster database runs a custom multi-stage image (`capmkt-postgres:16`, target `postgres` in `Dockerfile`) with `/psql/16` symlinks for side-by-side upgrade readiness and 6 PersistentVolumeClaims:

* **Storage & Tablespaces:**
  * `data` (`2Gi`): Base `PGDATA` directory (`/var/lib/postgresql/data/pgdata`).
  * `data1`–`data4` (`15Gi` each): Mounted at `/var/lib/postgresql/data{1..4}` backing tablespaces **`ts_data1`–`ts_data4`** to distribute `raw.bhavcopy_cm_*` partitions and `core.*` tables/indexes across independent volumes.
  * `pg-logs` (`5Gi`): Dedicated volume at `/var/log/postgresql` with daily/50 MB log rotation.
* **Security & Init Container (`fix-permissions`):**
  * TLS certificates (`certs/server.crt`, `certs/server.key`) are injected via the `postgres-ssl` Kubernetes Secret (never baked into images or tracked in git).
  * The `fix-permissions` initContainer copies certificates into an in-memory `emptyDir` (`/var/lib/postgresql/ssl`), enforces `chmod 600` on `server.key`, and assigns `chown -R 999:999` across all data/log mounts so PostgreSQL runs strictly as non-root UID `999`.
  * `pg_hba.conf` enforces `scram-sha-256` on all local and `hostssl` connections and explicitly rejects plaintext connections (`hostnossl all all 0.0.0.0/0 reject`).

### 3.2 Tunneling (`socat` + `kubectl port-forward`) & Headlamp UI
Managed by `scripts/portforward.sh` (`make pf-start | pf-stop | pf-status | pf-restart`):
* **Postgres (`127.0.0.1:5434` → `<KIND_CONTROL_PLANE_IP>:30432`):** Uses `socat` instead of `kubectl port-forward` so Windows DBeaver and `psql` maintain persistent TCP/SSL sessions without SPDY stream drops during large queries.
* **Streamlit (`http://localhost:8502`):** Port-forwarded to `svc/capmkt-streamlit:80`.
* **Headlamp (`http://localhost:8085`):** Deployed in `kube-system` with `cluster-admin` bound to `kube-system:headlamp-admin` (`make headlamp-install`, token via `make headlamp-token`).

### 3.3 Airflow 3.1.8 on Local WSL
Airflow runs in an isolated virtual environment (`~/airflow/.venv`, installed with official Apache Airflow 3.1.8 constraints to avoid dependency conflicts with `dbt-core`).
* Configured via `~/airflow/env.sh` to connect to Cluster Postgres (`airflow_meta`) on `<KIND_IP>:30432?sslmode=require` with TCP keepalives (`keepalives_idle=30`), `SQL_ALCHEMY_POOL_PRE_PING=True`, and `SQL_ALCHEMY_POOL_RECYCLE=60`.
* `airflow/dags/capmkt_daily.py` uses `KubernetesPodOperator` (`in_cluster=False`, `context="kind-capmkt"`, `ndots: 1`) to execute each step (`check_trading_day` → `ingest` → `dbt_build` → `refresh_calendar`) inside `capmkt:<IMAGE_TAG>` pods, with `airflow/dags/capmkt_alerts.py` sending failure notifications (WhatsApp Cloud API, CallMeBot, Telegram, or log).

### 3.4 OpenVINO Intel UHD 620 GPU Side-Quest
To test hardware-accelerated compute on the host laptop's integrated Intel UHD 620 GPU (`Intel(R) Graphics [0x3ea0]`):
* `kind-config.yaml` mounts `/dev/dxg` (WSL2 DirectX GPU paravirtualization device) and `/usr/lib/wsl` (read-only user-space GPU drivers) into all Kind nodes.
* `charts/capmkt/templates/OpenVINO.yaml` deploys `capmkt-openvino:dev` (`docker/openvino/Dockerfile`) with `privileged: true`, runs `scripts/ov_bench.py` on startup to compile and cache OpenCL/GPU kernels in `/cache`, and keeps the pod alive (`exec sleep infinity`) for interactive analytical jobs (`kubectl -n capmkt exec deployment/openvino -- ...`).
* **Measured Benchmark (ThinkPad T490, i5-8365U + UHD 620):** `CPU` compile `0.03s` (`p50 6.77 ms`), `GPU` compile `1.09s` (`p50 2.56 ms`, `p95 3.51 ms`, max relative FP16 difference `0.0032`).

### **What changes later:**
- **Phase 3 and 4 (AWS, Snowflake):** the warehouse moves to Snowflake, and the cluster Postgres is retired (`--set postgres.enabled=false`).
- **Airflow in the cluster:** if you later run Airflow in Kubernetes from its official Helm chart, it brings its own metadata database, and the compose Postgres is retired too.

So both are temporary, and the cluster one is the stand-in for the real warehouse.
>If you want to start cleanly, stop everything with `make db-down` and `make kind-down`, then bring up only what the next task needs. For the Airflow DAG test, that means `make db-up`, `make kind-up`, and `make helm-up IMAGE_TAG=0.2.0`.
---
## 4. Greenfield Setup & Cluster Rebuild Automation
### 4.1 Greenfield Host Bootstrap (`scripts/bootstrap_host.sh`)
Because `pyproject.toml` only tracks Python dependencies, `scripts/bootstrap_host.sh` provisions all OS-level binaries and isolated environments on a fresh Ubuntu/WSL2 machine in one command:
1. Installs OS packages via `apt`: `socat`, `postgresql-client`, `libpq-dev`, `openssl`, `netcat-openbsd`, `jq`, `make`, `build-essential`.
2. Installs CLI tools: `uv`, `kubectl`, `kind`, and `helm`.
3. Syncs the project virtual environment (`uv sync --locked --group dashboard` + `uv venv --seed` for VS Code `pip` inspection).
4. Creates the isolated Airflow 3.1.8 venv (`~/airflow/.venv`) with `apache-airflow-providers-cncf-kubernetes` and generates `~/airflow/env.sh`.

```bash
chmod +x scripts/bootstrap_host.sh
./scripts/bootstrap_host.sh
```
## 4.2 End-to-End Cluster Rebuild & Hardening Verification (scripts/verify_full_rebuild.sh)

> scripts/verify_full_rebuild.sh validates complete disaster recovery and infrastructure reproducibility from scratch:
1. Preflight Gate: Verifies required OS binaries, type: NodePort / nodePort: 30432 in postgres.yaml, and --target runtime / --target postgres in Dockerfile and Makefile.
2. Backup: Dumps globals.sql, capmkt_clean.sql, and airflow_meta_clean.sql from postgres-0.
3. Teardown & Image Build: Stops Airflow/tunnels, deletes the Kind cluster, verifies TLS certs, and builds capmkt:<TAG>, capmkt-postgres:16, and capmkt-openvino:dev.
4. Provision & Restore: Creates the 3-node Kind cluster, loads images, deploys Helm, creates ts_data1–ts_data4, and restores all databases via kubectl cp + local pod psql.
5. Automated Verification: Asserts all pods are Ready, verifies sslmode=require succeeds while sslmode=disable is rejected, tests the 127.0.0.1:5434 socat tunnel, checks Streamlit health, and prints OpenVINO ['CPU', 'GPU'] devices.
```bash
chmod +x scripts/verify_full_rebuild.sh
./scripts/verify_full_rebuild.sh 0.3.2
```
---
## 5. Repository layout
```
capmkt-data-platform/
├── .env.example                    # committed; the real .env is git-ignored
├── .dockerignore
├── .python-version
└── .github/
    └── workflows/
        └── ci.yml                # PR & main CI: lint, dbt build, Docker build & GHCR publish
├── README.md
├── Makefile                        # build, release, kind-up/down, helm-up/down, pf-, airflow-, ci
├── Dockerfile                      # Multi-stage: builder -> runtime (UID 10001) & postgres (PG 16)
├── docker-compose.yml              # Local dev Postgres (5433), tools, streamlit, openvino profile
├── kind-config.yaml                # 3-node Kind cluster with /dev/dxg, /usr/lib/wsl & port mappings
├── pyproject.toml / uv.lock        # Python 3.11 dependencies (uv)
├── config/datasets.yml             # Single source of truth for schema, transforms & DQ rules
├── db_design/ & docker/initdb/     # DDL source files & first-boot Postgres initialization scripts
└── src/
    └── capmkt_data_platform/       # cli.py, metadata.py, ingest/ (nse_client, parser, loader, backfill)
        ├── calendar_cli.py  
        ├── dates.py  
        ├── metadata.py       
        ├── settings.py
        ├── cli.py           
        ├── db.py     
        ├── logging_config.py  
        ├── nse_holidays.csv  
        ├── trading_calendar.py      
        └── ingest
            ├── backfill.py  
            ├── calendar.py  
            ├── loader.py  
            ├── nse_client.py  
            └── parser.py             
└── dbt/                            # models/ (staging, intermediate, marts/core, monitoring), macros/, seeds/, snapshots/, tests/, profiles.yml
    ├── dbt_project.yml
    ├── profiles.yml
    ├── analyses/  
    ├── dbt_packages/  
    ├── macros/
    └── models/
        └── staging
            ├── _sources.yml  
            ├── _sources_ref.yml  
            ├── stg_bhavcopy_cm.sql
            └── properties
                └── stg_bhavcopy_cm.yml  
        └── intermediate
            └── int_security_latest.sql
        └── marts
            ├── core
            └── monitoring
    └── seeds/
        ├── _seeds.yml  
        ├── meta_columns.csv  
        └── meta_dq_rules.csv
    └── snapshots/
        └── snap_security_master.yml
    ├── target/
    └── tests/
├── dashboards/streamlit_app.py     # Streamlit analytics & ingestion health dashboard
└── charts/capmkt/                  # Helm chart (postgres.yaml, streamlit.yaml, OpenVINO.yaml, cronjob, configmap)
    ├── Chart.yaml                  
    ├── values.yaml
    └── templates/
        ├── OpenVINO.yaml           # 
        ├── cronjob-ingest.yaml     # for daily cron job
        ├── configmap.yaml          # 
        ├── postgres.yaml           # 
        ├── job-backfill.yaml       #
        ├── job-calendar.yaml       #
        ├── job-dbt.yaml            #
        ├── postgres.yaml           #
        └── streamlit.yaml          # 
├── airflow/
    └── dags/                   # capmkt_daily.py (KubernetesPodOperator), capmkt_alerts.py
        ├── capmkt_alert_test.py
        ├── capmkt_alerts.py
        └── capmkt_daily.py
├── scripts/
    ├── bootstrap_host.sh
    ├── ov_bench.py
    ├── profile_landing.py
    ├── status_snapshot_1.sh
    ├── verify_full_rebuild.sh
    ├── airflow_ctl.sh
    ├── env.sh             
    ├── portforward.sh  
    ├── status_snapshot.sh  
    └── sync_metadata_to_seeds.py
├── bootstrap_host.sh           # Greenfield OS, CLI & Airflow 3.1.8 venv installer
├── verify_full_rebuild.sh      # Full backup -> destroy -> rebuild -> restore -> verify suite
├── portforward.sh              # Persistent socat (5434) & kubectl port-forward (8502, 8085) manager
├── airflow_ctl.sh              # Background Airflow standalone lifecycle controller
├── ov_bench.py                 # OpenVINO CPU vs Intel UHD 620 GPU benchmark
├── sync_metadata_to_seeds.py   # Syncs config/datasets.yml -> dbt/seeds/meta_*.csv
├── status_snapshot.sh          # Redacted diagnostic & audit report generator
├── Jenkinsfile                     # Phase 5
└── k8s/                            # kind-config.yaml, base/ manifests (Phase 1)
    ├── docs
    ├── scripts
    ├── test
    └── addons
        └── headlamp.yaml
    └── base
        ├── 00-namespace.yaml
        ├── 10-config.yaml
        ├── 20-postgres.yaml
        ├── 30-job-load-sample.yaml
        ├── 31-cronjob-ingest.yaml
        ├── 40-streamlit.yaml
        └── secret.example.yaml
├── terraform/                      # aws/ (Phase 3), snowflake/ (Phase 4)
├── scripts/
├── test/
└── docs/
    ├── design_plan.md              # original detailed Phase 2 design (Docker notes superseded)
    ├── lab/docker-k8s-lab.md       # the ten-day lab
    ├── lab/debug-log.md            # symptom, command, cause, fix
    ├── architecture.md
    ├── interview_notes.md
    └── daily_log/
```
- configmap.yaml: it turns the config: block in values.yaml into environment variables. Its name must be {{ .Release.Name }}-config, which is what the CronJob and Streamlit templates reference.
- postgres.yaml: its Service is named exactly postgres, without a release prefix, so PGHOST: postgres still resolves. The whole file is wrapped in {{- if .Values.postgres.enabled }}, so you can switch the database off in values.yaml.
- streamlit.yaml: it has the Deployment and Service, with the image, tag and replicas read from values.yaml.
## 5.1 What the lab covers (Thu 19 Nov to Wed 2 Dec, about 3 hours a day)

- **L1 to L5, Docker:** cleanup, Postgres in compose, a multi-stage non-root image, the pipeline running in compose, then a dashboard, an image scan, and a GitHub Actions build that pushes to GHCR.
- **L6 to L10, Kubernetes:** kind cluster basics, a Postgres StatefulSet, a Job and CronJob for ingest, dbt and Streamlit, and a Helm chart.
- **Break-it drills:** every day ends with one. Day 9 is a six-fault debugging exercise, which is the closest thing to what an interviewer will probe.
-- **OpenVINO on the Intel UHD 620:** This is a side quest to experiment using Intel GPU for date processing in pipe-line.
- **Interview questions:** an appendix of questions to rehearse.
---
## 6. Quick start
Requires Docker, git and make. Commands marked (Phase 1) work once that lab day is done.
```bash
# 1. Configure environment (never commit .env or certs/*.key)
cp .env.example .env

make db-up                        # Postgres 16 in compose (Phase 1, day 2)
make build                        # build the pipeline image (Phase 1, day 3)
make health                       # connectivity and schema check from a container (Phase 1, day 4)
docker compose up -d streamlit    # dashboard on http://localhost:8502 (Phase 1, day 5)

make kind-up                      # local Kubernetes cluster (Phase 1, day 6)
make helm-up                      # deploy the whole stack with Helm (Phase 1, day 10)

# 2. Build images, deploy Helm chart, and update Airflow image tag in one step
make release TAG=0.3.2

# 3. Manage background tunnels (Postgres :5434, Streamlit :8502, Headlamp :8085)
make pf-start | make pf-status | make pf-stop

# 4. Manage local Airflow 3 UI (http://localhost:8080)
make airflow-up | make airflow-status | make airflow-logs | make airflow-password

# 5. Connect to Postgres shells
make psql-k8s          # Cluster Postgres (postgres-0 in Kind)
make psql              # Local Docker Compose Postgres (port 5433)

# 6. Local CI checks (ruff, unit tests, metadata seed sync, dbt parse)
make ci
```

## 7. Roadmap & Cloud Emulation Strategy

### Cloud Emulation Strategy (Zero-Cost Local AWS & Snowflake)
Because free-tier cloud trials expire in 30–60 days, Phases 3 and 4 can be built and tested locally with zero ongoing cloud spend before running short-lived live teardown demos:
* **AWS Emulation (`LocalStack` + Terraform):** Run LocalStack in Docker (`localstack/localstack`) to emulate **S3** (raw/curated buckets with versioning), **IAM**, **Secrets Manager**, **CloudWatch Logs**, and **ECR** locally. Point Terraform's AWS provider endpoints (`tflocal`) at LocalStack so your HCL modules are 100% production-valid and ready for live AWS deployment via GitHub Actions OIDC. *(Note: `aws/aws-emulator` on GitHub is a minimal stub tool rather than a full multi-service AWS emulator; LocalStack Community Edition supports Terraform + S3 + IAM + Secrets Manager cleanly.)*
* **Snowflake Strategy:** Use a 30-day Snowflake trial account specifically for Phase 4 sprint execution—build the Terraform RBAC/warehouse/stage setup, run `dbt-snowflake` (`adapter.dispatch`), capture screenshots/query profiles, and export all SQL/Terraform artifacts into `terraform/snowflake/` and `docs/snowflake_design.md`.

### Phase Checklists

#### Phase 0: Hygiene
- [x] Stop tracking `.env`, `logs/`, and `*.key`/`*.crt`; rotate database password; commit `.env.example` only
- [x] Move original design plan to `docs/design_plan.md`; maintain `README.md` as source of truth
- [x] Add `Makefile`, `.dockerignore`, and `docs/daily_log/`

### Phase 1: Containers and Kubernetes (Weeks 1-2, 19 Nov to 2 Dec)

Guide: [`docs/lab/docker-k8s-lab.md`](docs/lab/docker-k8s-lab.md) (ten days, ten deliverables)

#### Phase 1: Containers & Kubernetes
- [x] Docker Engine in WSL2; Compose Postgres (`5433`) with healthcheck, named volume, and initdb DDL
- [x] Multi-stage `Dockerfile` (`uv` locked sync, non-root UID `10001`, custom `postgres:16` stage)
- [x] Compose stack: `postgres`, `app` (profile `tools`), `streamlit`; `depends_on: service_healthy`
- [x] CI pipeline (`.github/workflows/ci.yml`) verifying `lint`, `dbt build`, and Docker image build & publish to GHCR
- [x] 3-node Kind cluster (`1` control-plane, `2` workers); Deployments, rollouts, and rollbacks
- [x] Hardened Postgres 16 `StatefulSet` with 6 PVCs (`ts_data1–ts_data4`), TLSv1.2+ Secret, ConfigMap, and probes
- [x] Ingest packaged as Kubernetes Job and CronJob (suspended when Airflow DAG is active)
- [x] Streamlit Deployment/Service + Headlamp RBAC UI + `socat` TCP tunneling (`portforward.sh`)
- [x] Helm chart `charts/capmkt` with `values.yaml` & `values-local.yaml`
- [ ] Six-fault debugging drill documented in `docs/lab/debug-log.md` and Trivy vulnerability scan step added to CI

**Done when:** `make kind-up && helm install capmkt charts/capmkt -n capmkt --create-namespace`
brings up the whole stack from an empty machine, and you can explain every line of it.

#### Phase 2: Core Pipeline (Container-First)
- [x] NSE client (browser headers, cookie warm-up, `tenacity` retries, HTTP `404` handled as `NO_FILE` / exit code `99`)
- [x] Metadata-driven parser (`config/datasets.yml`); fast `COPY` loader; atomic `DELETE + INSERT` per date; audit logging; `backfill` CLI (2025/2026 dataset loaded)
- [x] `sync_metadata_to_seeds.py`; metadata-driven staging macro (`stg_select`); `metadata_dq` generic test
- [x] `fct_daily_prices` incremental model with late-arrival lookback; custom dbt tests (`assert_loaded_days_in_sync`, `assert_no_unresolved_days`, `assert_calendar_horizon`)
- [x] Unit test suite (`123` passing `pytest` tests) & `ruff` checks green in GitHub Actions CI

### Phase 3: AWS (Weeks 5-6, 17 to 30 Dec)

- [ ] Billing alarm and monthly budget **before** creating anything else
- [ ] Terraform with remote state: S3 raw and curated buckets (versioning, lifecycle), ECR, IAM roles with least privilege
- [ ] GitHub Actions authenticates to AWS with OIDC (no long-lived keys)
- [ ] Ingest writes immutable raw files to S3 and records the checksum in `audit.ingestion_log`
- [ ] Pipeline image runs on ECS Fargate via an EventBridge schedule (EKS as an optional short-lived exercise)
- [ ] Secrets Manager or SSM for credentials; CloudWatch logs and an alarm on failed runs; teardown script

### Phase 4: Snowflake, production style (Weeks 7-8, 31 Dec to 13 Jan)

- [ ] Role hierarchy (`RAW_LOADER`, `TRANSFORMER`, `ANALYST`), per-purpose warehouses with auto-suspend, resource monitor
- [ ] Storage integration, external stage on S3, `COPY INTO` raw tables, load history checked
- [ ] `dbt-snowflake` target; Postgres-specific SQL ported with `adapter.dispatch`; incremental models use merge
- [ ] Zero-copy clone for dev; a CI schema per pull request; time-travel recovery demonstrated
- [ ] One mart built with streams and tasks or a dynamic table; a masking policy on one column
- [ ] `docs/snowflake_design.md`: RBAC model, cost controls, and what you would change at scale

### Phase 5: Orchestration and CI/CD (Weeks 9-10, 14 to 27 Jan)

- [x] `capmkt_daily` DAG in Airflow 3.1.8 orchestrating Kind pods via `KubernetesPodOperator` (`check_trading_day` → `ingest` → `dbt_build` → `refresh_calendar`) with retries and failure callbacks (`capmkt_alerts.py`)
- [x] GitHub Actions CI running `lint`, `dbt build`, and image build/publish on PRs and pushes
- [ ] Airflow on Kubernetes (official Helm chart) running the pipeline with `KubernetesPodOperator`
- [ ] Jenkins in Docker with a `Jenkinsfile`: lint, test, build, scan, push, `helm upgrade`

### Phase 6: Capital-markets depth and onboarding (Weeks 11-12, 28 Jan to 10 Feb)

- [x] SCD Type 2 security master (`snap_security_master`, `dim_security`), `daily_market_summary`, and `ingestion_health` marts
- [x] Streamlit dashboard connected to hardened Cluster Postgres (`PGSSLMODE=require`)
- [X] DQ summary and ingestion-health mart; Streamlit pages for health, prices (raw vs adjusted) and breaks
- [ ] Second dataset onboarded through `datasets.yml` only; one web-scraping source (polite, rate-limited, terms checked)
- [X] Architecture doc, interview notes, CI badge, tag `v1.0.0`

## 7. Progress Tracker

| Phase | Target Window | Status | Tag / Milestone | Key Deliverables Completed |
| ----- | ------------- | ------ | --------------- | -------------------------- |
| **0. Hygiene** | 18 Nov 2026 | **Done** | — | Repo scaffold, `.env` / `*.key` git-ignored, `Makefile`, `.wslconfig` tuned (`8GB` RAM / `6` vCPU) |
| **1. Containers & K8s** | 19 Nov – 2 Dec | **Done** (95%) | `v0.2.0` | Multi-stage Docker, 3-node Kind, Helm chart, hardened PG 16 StatefulSet (`ts_data1–4`, TLSv1.2+), Headlamp, `socat` tunnels, `bootstrap_host.sh`, `verify_full_rebuild.sh` |
| **2. Core Pipeline** | 3 – 16 Dec | **Done** | `v0.3.0` / `0.3.2` | NSE UDiFF client, metadata-driven staging & DQ tests, `fct_daily_prices`, 2025/2026 backfill, 123 unit tests + CI |
| **5. Orchestration & CI** | 14 – 27 Jan | **In Progress** | `v0.3.2` | Airflow 3.1.8 `KubernetesPodOperator` DAG + multi-channel alerts + GitHub Actions CI/GHCR (`Airflow-on-K8s` & `Jenkinsfile` remaining) |
| **6. Capital-Markets Depth** | 28 Jan – 10 Feb | **In Progress** | — | SCD2 `snap_security_master`, `dim_security`, `ingestion_health`, Streamlit UI (`corp actions`, `recon`, & `2nd dataset` **In progress**) |
| **3. AWS** | 17 – 30 Dec | **Next** | `v0.4.0` | Terraform + LocalStack S3/IAM/Secrets Manager validation → live AWS OIDC & ECS Fargate sprint |
| **4. Snowflake** | 31 Dec – 13 Jan | **Planned** | `v0.5.0` | RBAC, external stages, `dbt-snowflake` `adapter.dispatch`, dynamic tables, masking policies |

### 7.1. Weekly plan revisions

| Date | Change | Reason |
| ---- | ------ | ------ |
| 18 Nov 2026 | Roadmap rewritten: Docker and Kubernetes moved first, AWS and Snowflake added, Postgres-only design superseded | Interview feedback: gaps in containers, AWS and production Snowflake |
---

## 8. Technology

| Concern | Phases 1-2 (local) | Target |
| ------- | ------------------ | ------ |
| **Language and packaging** | Python 3.11, uv | same |
| **Containers** | Docker Engine in WSL2, compose | same, images in ECR or GHCR |
| **Orchestration of containers** | kind (Kubernetes in Docker), Helm | EKS or ECS |
| **Workflow scheduling** | Kubernetes CronJob | Airflow 3.1.x on Kubernetes |
| **Warehouse** | PostgreSQL 16 | Snowflake |
| **Transformation** | dbt-core 1.11 and dbt-postgres | dbt-snowflake |
| **Infrastructure as code** | k8s manifests, Helm | Terraform |
| **CI/CD** | GitHub Actions | GitHub Actions plus Jenkins |
| **Observability** | `kubectl logs`, audit tables, `headlamp` | CloudWatch, Snowflake query history |
| **Dashboard** | Streamlit | Streamlit |

Exact versions are recorded in `uv.lock`, image tags, and `Chart.yaml`. Verify tool versions
against current release notes when you reach each phase.


---

## 9. dbt Design

### 9.1 `dbt_project.yml` (key parts)
```yaml
name: capmkt
version: "1.0.0"
profile: capmkt
model-paths: ["models"]
seed-paths: ["seeds"]
macro-paths: ["macros"]
snapshot-paths: ["snapshots"]

models:
  capmkt:
    staging:      {+materialized: view,  +schema: stg}
    intermediate: {+materialized: view,  +schema: int}
    marts:
      core:       {+materialized: table, +schema: core}
      recon:      {+materialized: table, +schema: recon}
      monitoring: {+materialized: table, +schema: monitoring}
seeds:
  capmkt:
    +schema: ref
```

### 9.2 `profiles.yml`
```yaml
capmkt:
  target: dev
  outputs:
    dev:
      type: postgres
      host: "{{ env_var('PGHOST', 'localhost') }}"
      port: "{{ env_var('PGPORT', '5432') | as_number }}"
      user: "{{ env_var('PGUSER') }}"
      password: "{{ env_var('PGPASSWORD') }}"
      dbname: "{{ env_var('PGDATABASE') }}"
      schema: public
      threads: 4
```

### 9.3 Model catalogue
| Model | Layer | Materialization | What it does |
|---|---|---|---|
| `stg_bhavcopy_cm` | staging | view | `{{ stg_select('bhavcopy_cm') }}` from `raw.bhavcopy_cm` |
| `stg_trading_calendar` | staging | view | typed calendar |
| `stg_sim_trades` | staging | view | typed trades |
| `int_security_latest` | intermediate | view | latest row per `isin + series` with surrogate `security_key` (dbt_utils) |
| `int_adjustment_factors` | intermediate | view | cumulative corporate-action factor per symbol and date |
| `snap_security_master` | snapshot | SCD2 | tracks symbol, series, name changes |
| `dim_security` | core | table | current and historical security attributes from the snapshot |
| `dim_date` | core | table | calendar attributes joined to trading calendar |
| `fct_daily_prices` | core | **incremental** | one row per `trade_date + security_key`, daily return, turnover |
| `fct_daily_prices_adj` | core | table | prices adjusted for splits and bonuses |
| `fct_positions` | core | table | cumulative quantity per account and ISIN from trades |
| `recon_trade_breaks` | recon | table | trades that fail checks against market data |
| `recon_summary` | recon | table | breaks by type and date |
| `mart_market_summary` | monitoring | table | advances, declines, turnover, top movers per day |
| `mart_ingestion_health` | monitoring | table | latest load status per date from `audit.ingestion_log` |

### 9.4 Key patterns

**Snapshot (SCD2), `snapshots/snap_security_master.yml`:**
```yaml
snapshots:
  - name: snap_security_master
    relation: ref('int_security_latest')
    config:
      schema: snapshots
      unique_key: security_key
      strategy: check
      check_cols: [symbol, series, instrument_name]
```

**Incremental fact with late-arrival lookback, `fct_daily_prices.sql`:**
```sql
{{ config(
    materialized='incremental',
    incremental_strategy='delete+insert',
    unique_key=['trade_date', 'security_key'],
    on_schema_change='append_new_columns'
) }}

select
    s.trade_date,
    {{ dbt_utils.generate_surrogate_key(['s.isin', 's.series']) }} as security_key,
    s.isin, s.symbol, s.series,
    s.open_price, s.high_price, s.low_price, s.close_price, s.prev_close_price,
    s.total_traded_qty, s.total_traded_value,
    case when s.prev_close_price > 0
         then round((s.close_price / s.prev_close_price - 1) * 100, 4) end as day_return_pct
from {{ ref('stg_bhavcopy_cm') }} s
{% if is_incremental() %}
where s.trade_date >= (select coalesce(max(trade_date), date '1900-01-01') - interval '3 days' from {{ this }})
{% endif %}
```
Use the same surrogate key expression in `int_security_latest`, so keys match.

**Corporate-action adjustment (`corporate_actions.csv` seed):** `symbol, ex_date, action_type, price_factor`
- Split, face value 10 to 5: factor `0.5`.
- Bonus x:y (x new for y held): factor `y / (x + y)`, for example 1:1 gives `0.5`.

```sql
-- int_adjustment_factors.sql (idea)
select p.symbol, p.trade_date,
       coalesce(exp(sum(ln(ca.price_factor))), 1) as cum_factor
from {{ ref('fct_daily_prices') }} p
left join {{ ref('corporate_actions') }} ca
       on ca.symbol = p.symbol and ca.ex_date > p.trade_date
group by 1, 2
```
`fct_daily_prices_adj.close_adj = close_price * cum_factor`. Prices **before** the ex-date are scaled down, so the series is continuous.

**Reconciliation (`recon_trade_breaks.sql`, idea):**
```sql
select t.*, p.low_price, p.high_price,
  case
    when p.isin is null                              then 'UNKNOWN_ISIN_OR_NO_PRICE'
    when t.quantity <= 0                             then 'INVALID_QUANTITY'
    when t.price < p.low_price or t.price > p.high_price then 'PRICE_OUTSIDE_DAY_RANGE'
    when c.is_trading_day is distinct from true      then 'NON_TRADING_DAY'
  end as break_type
from {{ ref('stg_sim_trades') }} t
left join {{ ref('fct_daily_prices') }} p
       on p.trade_date = t.trade_date and p.isin = t.isin and p.series = 'EQ'
left join {{ ref('stg_trading_calendar') }} c on c.cal_date = t.trade_date
where /* any break_type is not null */
```
`generate_trades.py` should deliberately inject about 2% bad trades (price outside range, wrong ISIN, zero quantity, holiday dates) so the recon has something to find.

**Standard tests:** `unique` and `not_null` on keys, `relationships` from facts to dims, `accepted_values` on `series`, `dbt_utils.expression_is_true` for price sanity, `dbt_utils.recency` on `fct_daily_prices`, plus the metadata-driven test above.

### 9.5 PySpark: is it required?
**No.** About 3,000 rows per day (a couple of million rows over two years) is trivial for Postgres plus dbt. Using Spark here would be tech for show. I include it as an **optional Day 18 exercise** so you can discuss when Spark starts to make sense:
- Export `fct_daily_prices` to Parquet (`pandas` + `pyarrow`).
- In PySpark (local mode), compute 20-day moving average and rolling volatility with window functions.
- Compare results to the same calculation in dbt SQL, and compare run times.
- Requires Java 17, `pyspark>=4.0,<5`. Keep it in `spark/`, not in the core pipeline.

---

## 10. Airflow on WSL (Day 11 to 13)
Airflow stops being where the work happens and becomes the scheduler and coordinator. Your image does the work, Kubernetes runs it, and Airflow decides when and in what order.

| Layer | Responsibility |
| ----- | -------------- |
| `capmkt` image and CLI | The business logic: ingest, parse, load, dbt, DQ |
| Kubernetes | Where and how each container runs, with resource limits and logs |
| Helm | Deploying versions of the image, the dashboard and the database |
| Airflow | When to run, in what order, retries, alerts, backfills, and a UI showing what ran |

**Mechanism.** Each DAG task launches your image as a Pod with the `KubernetesPodOperator`, passing a command such as `ingest --date 2026-12-04`. The task waits for the Pod, streams its logs into the Airflow UI, and marks the task success or failed from the exit code. The Pod is deleted afterwards. Airflow never needs your pipeline code installed, so your Airflow venv stays clean.

**The DAG replaces the CronJob.** Keep both and the pipeline runs twice. When the DAG works, set `spec.suspend: true` on the CronJob (`values.yaml` can switch it off through `ingest.enabled: false`).

A sketch of the DAG (Airflow 3 style; the CLI commands `is-trading-day` and `dq-check` are Phase 2 deliverables, and parameter names depend on your installed provider version, so check them against its docs):

### 10.1 Install (separate environment)
```bash
mkdir -p ~/airflow-env && cd ~/airflow-env
uv venv --python 3.11 && source .venv/bin/activate
export AIRFLOW_HOME=~/airflow
AIRFLOW_VERSION=3.1.X          # replace X with the newest 3.1 patch on PyPI
uv pip install "apache-airflow[postgres]==${AIRFLOW_VERSION}" \
  --constraint "https://raw.githubusercontent.com/apache/airflow/constraints-${AIRFLOW_VERSION}/constraints-3.11.txt"
airflow version
```
Add to `~/.bashrc` (adjust the user and path):
```bash
export AIRFLOW_HOME=~/airflow
export AIRFLOW__CORE__LOAD_EXAMPLES=False
export AIRFLOW__CORE__DAGS_FOLDER=$HOME/projects/capmkt-data-platform/airflow/dags
export AIRFLOW__DATABASE__SQL_ALCHEMY_CONN=postgresql+psycopg2://capmkt:change_me@localhost:5432/airflow_meta
```
Run: `airflow db migrate`, then `airflow standalone` (prints the admin password, UI on `http://localhost:8080`, reachable from Windows browser). Use a separate terminal tab for it.

### 10.2 DAG `airflow/dags/capmkt_daily.py` (starter, Airflow 3 style)
```python
from datetime import timedelta
import pendulum
from airflow.sdk import DAG
from airflow.providers.standard.operators.bash import BashOperator

PROJECT = "/home/<linux-user>/projects/capmkt-data-platform"
ENV = f"cd {PROJECT} && set -a && source .env && set +a && "
PY = f"{PROJECT}/.venv/bin/python"
DBT = f"{PROJECT}/.venv/bin/dbt"
DS = "{{ ds }}"

with DAG(
    dag_id="capmkt_daily",
    schedule="30 19 * * 1-5",
    start_date=pendulum.datetime(2026, 11, 9, tz="Asia/Kolkata"),
    catchup=False,
    max_active_runs=1,
    default_args={"retries": 3, "retry_delay": timedelta(minutes=15)},
    tags=["capmkt"],
) as dag:
    # exit code 99 = "not a trading day" → BashOperator marks the task skipped, downstream skipped
    is_trading_day = BashOperator(
        task_id="is_trading_day",
        bash_command=ENV + f"{PY} -m capmkt.cli is-trading-day --date {DS}",
    )
    ingest = BashOperator(
        task_id="ingest_bhavcopy",
        bash_command=ENV
        + f"{PY} -m capmkt.cli ingest --dataset bhavcopy_cm --date {DS}",
    )
    snapshot = BashOperator(
        task_id="dbt_snapshot", bash_command=ENV + f"{DBT} snapshot --project-dir dbt"
    )
    build = BashOperator(
        task_id="dbt_build", bash_command=ENV + f"{DBT} build --project-dir dbt"
    )
    dq = BashOperator(
        task_id="dq_summary",
        bash_command=ENV + f"{PY} -m capmkt.cli dq-summary --date {DS}",
    )

    is_trading_day >> ingest >> snapshot >> build >> dq
```
**Check on Day 12:** Airflow 3 changed date semantics for cron schedules. Confirm what `{{ ds }}` renders for a scheduled run and a manual run using `airflow dags test capmkt_daily 2026-11-09`, and adjust if needed.

---

## 11. Engineering workflow

Branch per day, pull request, squash merge, even working alone.

```bash
git switch main && git pull
git switch -c feature/lNN-short-topic          # lab days: l01, l02 ...
git add <files> && git commit -m "feat(docker): multi-stage image"   # feat fix docs test chore refactor
git push -u origin feature/lNN-short-topic     # open a PR, squash merge, delete the branch
git tag -a v0.N.0 -m "Phase N complete" && git push origin v0.N.0
```

A day is done when the deliverable works, tests pass, the daily log in `docs/daily_log/` is
written, the PR is merged, and `main` is pulled.

---

## 12. Security notes

- `.env`, `data/`, `logs/`, credentials, Terraform state and `*.tfvars` are never committed.
- Images run as a non-root numeric UID, with no secrets baked in; scanned with Trivy before push.
- Kubernetes Secrets are created from the environment, not from YAML in git.
  `k8s/base/secret.example.yaml` shows the shape only.
- AWS access from CI uses OIDC. Snowflake roles are least-privilege and separated by purpose.

---