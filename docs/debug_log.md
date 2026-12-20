# Debug log

Real failures hit while building and running this platform, in the order they happened.
Each entry: what I saw, how I narrowed it down, the cause, the fix, and what I would do differently.
Entries marked **(unconfirmed)** record the diagnosis I settled on, not a proven root cause.

How to read the commands: `docker compose ...` runs in WSL (Ubuntu), `kubectl ...` talks to the local kind cluster
`kind-capmkt`.

---

## 1. Compose refused to start: `services.volumes.pgdata false schema`

- **Saw:** `make db-up` failed with a schema validation error naming `services.volumes`.
- **Found by:** reading the error literally. It said `volumes` was being treated as a *service*.
- **Cause:** the top-level `volumes:` key was indented under `services:` (a copy-paste slip), so Compose read it as a service
  with an empty definition.
- **Fix:** dedent `volumes:` to column 0. Added `docker compose config --quiet` as a check before `up`.
- **Lesson:** validate configuration files before running them; YAML indentation errors are structural, not cosmetic.

## 2. `role "postgres" does not exist` from `psql` inside the container

- **Saw:** the container was healthy, but `psql` failed on login.
- **Cause:** the database was created with `POSTGRES_USER=capmkt`, so no `postgres` role exists. My command expanded
  `$PGUSER` in the *host* shell, where it was empty, so `psql` fell back to its default user.
- **Fix:** expand variables inside the container with single quotes:
  `docker compose exec postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"'` (now `make psql`).
- **Lesson:** know *which* shell expands a variable. Single quotes versus double quotes decide it.

## 3. Airflow `db migrate`: `No module named 'asyncpg'`

- **Cause:** Airflow 3 uses an async Postgres driver. I installed `apache-airflow` plus `psycopg2-binary` only.
- **Fix:** install `apache-airflow[postgres]` with the official constraints file for the exact Airflow version.
- **Lesson:** use extras and the constraints file; do not hand-pick Airflow's dependencies.

## 4. Airflow could not reach Postgres: `server closed the connection unexpectedly`

- **Saw:** a connection to `localhost:5433` was accepted and immediately dropped. The container looked healthy.
- **Found by:** `docker ps` showed the mapping `0.0.0.0:5433->5431/tcp`. Postgres listens on **5432** inside the container.
  My in-container `psql` had worked because it uses a local socket, which proves nothing about the published port.
- **Cause:** the container side of the port mapping was wrong (5431), and `.env` held `PGPORT=5433:5431` (a mapping, not a port).
- **Fix:** two separate settings: `PG_HOST_PORT` (published on the host, e.g. 5433) and `PGPORT=5432` (inside the Docker
  network). Compose publishes `${PG_HOST_PORT:-5432}:5432`.
- **Lesson:** test the real path (TCP from where the client runs), not a shortcut path.

## 5. `invalid hostPort: 5433` and `password authentication failed`, both from correct-looking values

- **Found by:** `echo` showed `5433` and the right password, yet both failed. `grep -c $'\r' .env` returned non-zero.
- **Cause:** `.env` was edited on Windows and had CRLF line endings. `source .env` loaded `5433\r` and `lab\r`. Variables in the
  shell override the `.env` file for Compose, so the invisible `\r` broke the port and the password.
- **Fix:** `sed -i 's/\r$//' .env`; scripts load it through `sed 's/\r$//'`; `.gitattributes` forces LF for tracked files.
- **Lesson:** a value that looks right but fails is often an invisible character. Check with `od -c` or `grep -c $'\r'`.

## 6. NSE downloads failed only inside pods: `CERTIFICATE_VERIFY_FAILED: self-signed certificate`

This was the hardest one.

- **Saw:** ingest worked from Docker Compose and the WSL host, but failed in Kubernetes with a certificate error.
- **Dead end:** I assumed something re-signed HTTPS traffic, exported a root certificate from Windows, and mounted a CA bundle
  into the pod. It did not help, and a control run showed Compose worked **without** any bundle. So the problem was specific to
  the pod network, not the certificate store.
- **Found by:** comparing the same lookup from a pod and from a plain container:
  - the pod's `/etc/resolv.conf` had `options ndots:5` and `search ... domain.name` (a search domain added by my ISP/router);
  - the pod resolved `nsearchives.nseindia.com` to `185.38.109.x`, the container resolved it to the real Akamai addresses;
  - a pod running `openssl s_client` showed the certificate was issued by `O=comhostnew-proxy, CN=localhost`.
- **Cause:** with `ndots:5` a name with fewer than five dots is first tried with each search domain appended. The lookup
  `nsearchives.nseindia.com.domain.name` matched a wildcard DNS record that pointed to a proxy with a self-signed
  certificate. Plain Docker uses `ndots:1`, so it never hit the wildcard.
- **Fix:** `dnsConfig: options: [{name: ndots, value: "1"}]` on the batch pods (Helm value `dns.ndots`, and `dns_config` on
  the Airflow pods). I removed the extra CA bundle.
- **Lesson:** do not disable certificate verification and do not add a root CA to make an error go away. Verification here
  stopped the pipeline from loading content served by an unknown host. Compare a working and a failing environment
  side by side, and run the control that rules out your first theory.

## 7. `FileNotFoundError` / permission denied for `/app/data/landing`

- **Cause:** the image runs as a non-root user (UID 10001). `.dockerignore` excludes `data/`, so the directory the pipeline
  writes to did not exist, and `/app` is owned by root.
- **Fix:** `RUN mkdir -p /app/data/landing && chown -R 10001:10001 /app/data` before `USER 10001`.
- **Lesson:** running as non-root is the right default, and it exposes assumptions about writable paths.

## 8. `kubectl` errors mentioning `localhost:8080`  **(unconfirmed)**

- **Saw:** `dial tcp 127.0.0.1:8080: i/o timeout` on a kubectl command that worked earlier.
- **Diagnosis:** when kubectl finds no cluster in its kubeconfig it falls back to `localhost:8080`. Typical causes: the kind node
  containers stopped after a WSL or Docker restart, or the context was missing. Checks:
  `kind get clusters`, `kubectl config get-contexts`, `docker ps -a --filter name=capmkt-`.
- **Fix:** `docker start` the node containers, or `kind export kubeconfig --name capmkt`.
- *Update this entry with what you actually found.*

## 9. Pods stuck in `ContainerCreating` / `CreateContainerConfigError`  **(unconfirmed)**

- **Diagnosis:** `kubectl describe pod` Events showed a missing Secret or ConfigMap. `kubectl delete namespace capmkt` removes
  them, and they are deliberately not part of the Helm chart (the Secret must never be in git).
- **Fix:** `make helm-up` now recreates the namespace, the Secret and the init ConfigMap before `helm upgrade --install`.
- **Lesson:** anything the chart expects but does not own must be created by a documented, repeatable step.

## 10. Airflow task pods: `ErrImagePull` for `capmkt:0.2.1`

- **Cause:** the Airflow Variable `capmkt_image` named a tag that was never loaded into kind. A kind node only has images you
  load, so it tried to pull from Docker Hub.
- **Fix:** `make release TAG=x.y.z` builds, loads the image into kind, deploys, and sets the Airflow variable in one step, and
  warns when the tag is not present in the cluster.
- **Lesson:** make the thing that must stay consistent (built tag, loaded tag, deployed tag, DAG tag) a single command.

## 11. Streamlit pod: `exec: "streamlit": executable file not found in $PATH`

- **Cause (two at once):** (1) the Dockerfile has two `uv sync` lines; only one had `--group dashboard`, and `uv sync`
  makes the environment match exactly, so the second line removed Streamlit again; (2) I ran `make helm-up` without
  `IMAGE_TAG`, so the cluster kept running an older image.
- **Fix:** the same flags on both `uv sync` lines; `make release TAG=...`.
- **Lesson:** after a fix, verify that the *deployed* artefact is the one you fixed (`kubectl get deploy -o jsonpath=...image`).

## 12. dbt in a pod: `Encountered an error: list index out of range` (intermittent)  **(unconfirmed)**

- **Saw:** the dbt task passed twice, failed once, then passed again. Locally it never failed.
- **What changed before it stopped:** I added `HOME=/tmp` and `DBT_SEND_ANONYMOUS_USAGE_STATS=False` to the dbt Job and the DAG.
- **Hypothesis:** dbt's usage tracking makes outbound HTTPS calls, which in these pods can reach the same hijacked DNS as entry 6.
  I have not proven this.
- **Next time:** run `dbt --debug build` (the chart has `dbt.debug=true`) to get the real traceback before guessing.
- **Lesson:** an error that comes and goes points at the network or the environment, and one clean run proves nothing.

## 13. The fact table was missing historical days after a backfill

- **Saw:** `raw.bhavcopy_cm` had every working day; `core.fct_daily_prices` had only four.
- **Cause:** the incremental model only reprocessed `trade_date >= newest date - 7 days`. A backfill adds dates far behind
  that watermark, so the model never looked at them.
- **Fix:** the watermark is now load time (`loaded_at`), the column the DDL already had an index for. I reproduced the failure
  and verified the fix in a sandbox first, with load timestamps separated by days. An earlier test used one timestamp for
  everything and could not have shown the bug.
- **Guard:** `monitoring.ingestion_health` compares rows loaded with rows in the fact table per day (`fct_in_sync`), and a warn-level
  test fires when they differ.
- **Lesson:** build the check that would have caught it, not only the fix.

## 14. dbt unit tests: numbers and mocked rows

- Expected `5.0000` was read by YAML as the number `5.0`, so the comparison failed on formatting. Quote numeric expectations:
  `'5.0000'`.
- A unit test on an incremental model must declare `is_incremental: false`.
- Every mocked row must list the same columns; use explicit `null`s.

## 15. Secrets and build hygiene

- No `.dockerignore` meant `COPY . /app` could put `.env` into an image. Added one; `.env` is untracked; the password was rotated.
- `dbt/target/` and `dbt/logs/` had been committed. Untracked and git-ignored.
- **Lesson:** a status script that lists tracked secret-looking files and build artefacts is cheaper than finding them later.

## 16. Port-forwards dying whenever a pod restarted

- **Fix:** `scripts/portforward.sh` keeps each forward in a reconnecting loop and retries until the cluster is up, with
  `start | stop | status`. Tested against a stand-in `kubectl` that dies on purpose.

## 17. "Restarting pods loses my data"

- A pod restart does not: the StatefulSet's volume claim outlives the pod (restart counts of 4 with data intact confirm it).
  Deleting the **namespace** or the **kind cluster** does destroy it.
- **Decision:** treat the cluster database as rebuildable. The pipeline is idempotent, so a backfill reloads history.

## 18. Helm settings disappearing on every deploy

- `helm upgrade` without `--reuse-values` resets `--set` values to the chart defaults. Local settings now live in
  `values-local.yaml` (git-ignored), which `make helm-up` always applies.