# Containerization  (container-first)
 It is how real data platforms are usually run. The pipeline stops being scripts on one laptop and becomes versioned, repeatable jobs.

**What it looks like.** Keep one image, `capmkt`, and one CLI with several commands. Each unit of work is a Kubernetes workload that starts, does one thing and exits(kind of microservices):

| Step | Runs as | Command |
| ---- | ------- | ------- |
| Download, parse, load one trade date | CronJob (daily) | `ingest` |
| Load many past dates | one-off Job, started by you | `backfill --from ... --to ...` |
| Transform | Job after ingest | `dbt build` |
| Data-quality checks | Job after dbt | `dq-check` |
| Dashboard | Deployment | `streamlit run ...` |

Helm packages all of that, and `helm upgrade --set image.tag=...` ships a new version of every step at once.

**What is the gain:**
- **Reproducibility:** the same image runs on your laptop, kind, and later AWS (ECS or EKS) with no changes.
- **Built-in operations:** retries (`backoffLimit`), timeouts, memory limits, `kubectl logs`, rollbacks (`helm rollback`) and versioned releases.
- **Interview value:** this is the "data ops" skill set the feedback asked for.

**What changes, and what to design for:**

1. **Containers are disposable.** A downloaded zip or CSV vanishes when the Job ends. For now, download, parse and load in one process and keep only the audit row (checksum, row count). In Phase 3 the raw file goes to S3, which is the right permanent home. A PVC is the local stopgap if you want raw files now.
2. **Jobs get retried, so every step must be safe to run twice.** Your delete-and-insert-per-date load and the unique "one SUCCESS per date" audit index already do this. Keep `concurrencyPolicy: Forbid` so two runs never overlap.
3. **CronJobs can't express "run B after A".** Phase 2 approach: one `run-daily` command calls ingest, then dbt, then DQ in order. In Phase 5, Airflow takes over with one task per step.
4. **Treat "no file yet" as normal.** NSE publishes after market close, and a 404 on a holiday is expected. The Job should exit 0 with status `NO_FILE`, and non-zero only for real failures. Otherwise Kubernetes retries a day that has no data.
5. **dbt in a container** needs its settings from environment variables, writable folders on an emptyDir, and `dbt deps` run at image build time, not at run time.
6. **Schema changes.** Today the DDL only runs when the volume is first created. A Helm `pre-upgrade` hook Job, or a migration tool such as Alembic, is the proper way to apply later changes.
7. **Slower dev loop.** Each change means rebuild, `kind load` and redeploy. Keep unit tests and quick checks running locally with `uv run pytest`, and use compose or kind at checkpoints, not on every edit.
8. **Memory.** A large CSV loaded with pandas can hit your memory limit and get `OOMKilled`. Stream the load with Postgres `COPY` in chunks.
9. **Network risk for AWS.** NSE is known to block some datacentre IP ranges. Make sure to test one download from a cloud instance early in Phase 3 rather than assuming it works.

**What not to containerise forever.** The Postgres StatefulSet is a learning exercise. In AWS or Snowflake the database becomes managed, so don't spend much more time polishing it.

**One image or several?** One image is fine now. Later, split a lean `pipeline` image from a `dashboard` image, since Streamlit pulls in dependencies the batch jobs don't need.
# Interview notes

Private preparation notes. Keep them honest: every claim here should survive a follow-up question.
Re-run `bash scripts/status_snapshot.sh` before an interview so the numbers below are current.

## 30-second version

> I built a small data platform for NSE end-of-day equity data to close the gaps an interviewer pointed out: containers,
> Kubernetes and a production-style setup. Python ingest and dbt run as pods from one non-root image on a local kind cluster, Airflow
> schedules them, and Postgres holds raw, audited and modelled data. It is idempotent, it records every load, and it tells me when a
> day is missing or the fact table is behind. I am now adding AWS and Snowflake.

## How it maps to the role

| The role asks for | Evidence in this project | Honest gap |
| ----------------- | ------------------------ | ---------- |
| SQL, Python, Linux | dbt models, partitioned tables, `DISTINCT ON`, incremental SQL, a typed CLI, shell scripts, WSL2 Ubuntu | none worth mentioning |
| Docker | multi-stage, non-root image; Compose stack; layer caching; CI build and publish to GHCR | no image scanning in CI yet; image is 1.15 GB |
| Kubernetes | StatefulSet with a PVC, Jobs, CronJob, Deployment, Secrets, ConfigMaps, probes, limits, Helm chart (25 releases) | local kind cluster, not EKS or AKS |
| Airflow | DAG with retries and skip semantics, backfills through Airflow, tasks as pods (`KubernetesPodOperator`) | Airflow itself runs locally, not on Kubernetes; no alerts yet |
| CI/CD (Jenkins) | GitHub Actions: lint, tests, dbt parse and build on Postgres, image publish | no Jenkins |
| AWS | not yet | planned: S3 landing zone, IAM, ECR, ECS or EKS |
| Snowflake in production | earlier dbt-on-Snowflake proof of concept (separate repo) | no production-style setup yet |
| Capital markets | NSE bhavcopy, ISIN and series handling, SCD2 security master, data-quality rules on prices | no corporate-action adjustment or reconciliation yet |
| Web scraping, onboarding providers | HTTP download with retries and metadata-driven dataset config | no scraping of HTML sources yet |

## Four stories (situation, action, result, lesson)

### 1. Certificate error that only happened inside Kubernetes
- **Situation:** the download worked from Docker and from my laptop, but failed in pods with `self-signed certificate`.
- **Action:** my first theory (a re-signing proxy) was wrong; a control run showed Docker worked with no extra certificates. I compared the
  pod and a plain container side by side and found the pod's `ndots:5` plus a search domain from my ISP. The name
  `nsearchives.nseindia.com.domain.name` matched a wildcard DNS record that pointed to a proxy with a self-signed certificate.
- **Result:** setting `ndots: 1` on the batch pods fixed it, in the Helm chart and in the Airflow pods.
- **Lesson:** verification protected me from loading content from an unknown host, so I kept it on. Change one variable at a time and
  run the control that could disprove your theory.

### 2. A backfill that "worked" but did not reach the marts
- **Situation:** raw had every working day; the fact table had four.
- **Action:** reproduced it in a sandbox, found that the incremental filter looked at a trade-date window and ignored backfilled
  dates, and changed the watermark to load time. I then added a per-day check comparing rows loaded with rows in the fact table.
- **Result:** the next backfill flowed through; the check reports `fct_in_sync` for every day (0 out of sync on 107 loaded days).
- **Lesson:** build the check that would have caught the bug, and test with realistic timestamps (my first test used one timestamp for everything).

### 3. Keeping image, tag and DAG consistent
- **Situation:** Airflow pods failed with `ErrImagePull`; later the dashboard pod could not find its executable.
- **Action:** traced both to a mismatch between the tag built, the tag loaded into the cluster, and the tag deployed; and to a Dockerfile
  where one of two `uv sync` lines missed a dependency group.
- **Result:** `make release TAG=x.y.z` builds, loads, deploys and updates the DAG's image variable together, and warns if the tag
  is missing from the cluster.
- **Lesson:** when several values must agree, make them one command.

### 4. Loads I can repeat safely
- **Situation:** the daily job, retries and a backfill can all touch the same date.
- **Action:** each date is replaced in one transaction, with a unique "one SUCCESS per date" audit row; raw rows are immutable; "no file"
  is a distinct exit code that Airflow turns into a skip.
- **Result:** I could rerun any range without duplicates (337,168 rows over 107 trading days between Jan 2025 and Dec 2026).
- **Lesson:** design the failure path first; the happy path is easy.

## Questions to expect, and short answers

- **Image versus container?** An image is the read-only recipe and layers; a container is a running instance with a writable layer.
- **Why multi-stage and non-root?** The final image carries no build tools and runs with least privilege. The cost I met: writable
  paths must be created and owned explicitly.
- **StatefulSet versus Deployment?** Stable identity and per-pod storage. My Postgres keeps its data across pod restarts because the
  volume claim outlives the pod; deleting the namespace or the cluster deletes it.
- **A pod is `CrashLoopBackOff`. What do you do?** `describe pod` for Events and last state, `logs --previous`, check Secrets and ConfigMaps exist, check the image
  tag is loaded in the cluster, check resource limits for OOMKilled.
- **Readiness versus liveness?** Readiness gates traffic; liveness restarts a stuck container. An aggressive liveness probe can kill a slow starter.
- **How do you make a pipeline safe to retry?** Idempotent writes keyed by the natural key or date, an audit trail, and distinct exit codes for "nothing to do" and "failed".
- **Why dbt incremental, and what can go wrong?** It avoids rebuilding history, but a watermark that does not match how data arrives silently drops rows. Mine
  used trade date; backfills exposed it, and now it uses load time with a health check.
- **How do you know data is complete?** `ingestion_health` lists every expected weekday as loaded, holiday, failed or missing, and compares row counts with the fact table.
- **Airflow: why `KubernetesPodOperator`?** The tasks need the project's dependencies, which would otherwise have to be installed in Airflow's environment and would clash
  with it. The pod carries them.

## What I say about the gaps

- "The cluster is a local kind cluster. I know the differences with a managed one: a managed control plane, IAM-based access, cloud storage
  classes and load balancers. AWS is the phase I am doing next."
- "Airflow runs locally for development; the tasks run as pods. Moving Airflow itself onto Kubernetes with the official Helm chart is planned."
- "I have not used Snowflake in production. I built a dbt proof of concept earlier and I am extending this platform onto it with roles,
  warehouses and cost controls."

## Before an interview

1. `bash scripts/status_snapshot.sh` and re-read the numbers.
2. Be able to explain, without notes, entries 6, 13 and 11 of `docs/lab/debug-log.md`.
3. Delete from this page anything that is no longer true, and add what is newly done.