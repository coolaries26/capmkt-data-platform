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
