# Docker and Kubernetes Lab (10 working days)

**Window:** Thu 19 Nov to Wed 2 Dec 2026 | **Effort:** about 3 hours/day | **Repo:** `capmkt-data-platform`

By Day 10 you will have containerised the pipeline, run it in a local Kubernetes cluster
(Postgres, a scheduled ingest job, a dashboard), debugged real failures, and packaged
everything as a Helm chart. Every day ends with a deliverable in git and a "break it" drill,
because breaking things on purpose is what turns "I followed a tutorial" into "I can run this".

| Days | Part | Theme |
| ---- | ---- | ----- |
| L0 | Setup | WSL and Windows layout, Python 3.11 with modules, Airflow environment (do once, reference) |
| L1 to L5 | A: Docker | Fundamentals, compose, Dockerfile, pipeline in compose, dashboard, scan, CI, registry |
| L6 to L10 | B: Kubernetes | Cluster basics, Postgres StatefulSet, Job and CronJob, dbt and Streamlit with a debugging drill, Helm |

---

## 0. Ground rules

**Daily rhythm (about 3 hours):**
30 min read the docs for the day, 100 min build, 30 min "break it", 20 min daily log, PR and merge.

**Daily git flow:** branch `feature/lNN-topic`, small commits, PR, squash merge. Tag `v0.1.0`
at the end of L5 and `v0.2.0` at the end of L10.

**Daily log** (`docs/daily_log/YYYY-MM-DD.md`):

```
# Day LNN: <topic>
Done:
Blocked / not done:
Commands worth remembering:
What broke and how I found out:
One thing I can now explain:
Tomorrow:
```

**Assumptions:** Windows 10/11 with WSL2 Ubuntu 24.04 (user `alsriva`), systemd enabled
(`/etc/wsl.conf` has `[boot] systemd=true`), 16 GB RAM (set `memory=6GB` in `.wslconfig`; kind plus
Docker is hungrier than the earlier plan). Docker, kind, kubectl, helm, make and Airflow run in WSL;
the repo working copy used by Docker lives at `/home/alsriva/projects/capmkt_data_platform`
(never under `/mnt/c`). Section L0 explains the layout and how Windows fits in.

**Do not get blocked by Phase 2 code.** The real ingest and dbt models are Phase 2 work.
This lab uses two stand-in commands (`healthcheck` and `load-sample`, defined on Day 4) and a
stand-in dashboard (Day 5). When your real `ingest` command works later, swap it in; the
container and Kubernetes parts do not change.

**Module name:** your repo shows `src/capmkt_data_platform`, so commands use
`capmkt_data_platform`. If your package folder is named differently, adjust the Dockerfile
entrypoint and imports.

---

## L0: Environment and directory layout (do once, about 90 minutes)

You already started L1 and L2, so use this section to **align** what you have, not to redo it.

### 0.1 Where each thing lives

| Component | Lives in | Why |
| --------- | -------- | --- |
| Docker Engine, compose, kind, kubectl, helm, make | WSL Ubuntu | Linux-native and fast on the Linux filesystem |
| Docker build context, `.env`, `docker-compose.yml`, Makefile | WSL, inside the repo clone | A build context on `/mnt/c` is very slow and breaks file permissions |
| Airflow | WSL, its own venv and its own `AIRFLOW_HOME` | Linux-supported, and its dependencies conflict with dbt's |
| Project Python env (uv, Python 3.11, dbt, pytest) | WSL **and** Windows, each with its own `.venv` | A venv is tied to its OS and cannot be shared |
| Editor and Windows tools (VS Code, DBeaver, Power BI, browser) | Windows | Reach WSL services on `localhost` |
| Source of truth | GitHub | The bridge between the two copies |

### 0.2 The three rules

1. **Never run `docker build`, `docker compose`, `kind` or `make` from `/mnt/c/...`.** Run them from `/home/alsriva/projects/...`.
2. **Never share a `.venv` between Windows and WSL.** Windows creates `.venv\Scripts\`, Linux creates `.venv/bin/`. Both are git-ignored.
3. **Git is the only sync mechanism.** Do not copy files by hand between the two copies.

### 0.3 Target layout in WSL

```
/home/alsriva/
├── projects/
│   └── capmkt_data_platform/          # git clone: the only place Docker, compose, kind and make run from
│       ├── .gitignore  .gitattributes  .editorconfig  .dockerignore
│       ├── .env                       # real values, git-ignored
│       ├── .env.example               # placeholders, committed
│       ├── .python-version            # 3.11
│       ├── pyproject.toml  uv.lock
│       ├── .venv/                     # Linux project env, git-ignored
│       ├── Dockerfile  docker-compose.yml  Makefile
│       ├── docker/initdb/             # DDL copied from db_design/, plus 00_airflow_meta.sql
│       ├── config/datasets.yml
│       ├── db_design/
│       ├── src/capmkt_data_platform/
│       ├── dbt/
│       ├── dashboards/
│       ├── airflow/dags/              # DAG source lives in the repo
│       ├── k8s/  charts/  test/  scripts/  docs/
│       └── data/  logs/               # git-ignored
└── airflow/                           # Airflow runtime state lives OUTSIDE the repo
    ├── .venv/                         # Airflow's own env, never shared with dbt
    ├── env.sh                         # exports AIRFLOW_HOME and settings
    └── airflow.cfg  logs/             # generated
```

Windows side: `capmkt_data_platform` (wherever you keep it, for example under `C:\Users\<you>\...`)
holds the same repo, with its own git-ignored `.venv\`. You said the Windows folder is already named
`capmkt_data_platform`; check it as shown in 0.4. I use that name in WSL as well, so both sides match.

### 0.4 Get the code into WSL

**Step 1: on Windows (PowerShell), check what the folder is and push everything:**

```powershell
cd <your windows capmkt_data_platform folder>
git remote -v                 # expect github.com/coolaries26/capmkt-data-platform
git status                    # commit and push anything you want in WSL
dir                           # expect: config, db_design, dbt, src, test, pyproject.toml, uv.lock ...
git push
```

If `git remote -v` prints nothing, this folder is not the repo root (it may be the package folder
inside `src\`). Go up until `dir` shows `pyproject.toml`, `config` and `db_design` together.

**Step 2: in WSL, clone and move the loose Docker files in.** Your compose file currently sits one level
too high, in `/home/alsriva/projects/`:

```bash
cd /home/alsriva/projects
docker compose down 2>/dev/null || true      # stop the old stack; the named volume (your data) is kept
git clone https://github.com/coolaries26/capmkt-data-platform.git capmkt_data_platform
ls                                           # see what is loose in projects/
[ -f docker-compose.yml ] && mv docker-compose.yml capmkt_data_platform/
[ -f Makefile ]           && mv Makefile           capmkt_data_platform/
[ -f .env ]               && mv .env               capmkt_data_platform/
[ -d docker ]             && mv docker             capmkt_data_platform/
cd capmkt_data_platform && git status        # review: .env must NOT be listed as tracked
docker compose config --quiet && echo OK
```

The folder name after `git clone ... ` (here `capmkt_data_platform`) is what makes the WSL copy match
the Windows folder name. Compose uses `name: capmkt` from the file, so the project name stays the same either way.

### 0.5 Two ways to work: choose one

**Option A (recommended): one working copy, in WSL.** Edit the WSL files from Windows with
VS Code's WSL extension (`code .` from inside WSL) or via `\\wsl.localhost\Ubuntu\home\alsriva\projects\capmkt_data_platform`.
There is nothing to sync, and the Windows copy becomes a spare you can retire once everything is pushed.

**Option B: two clones, synced by git.** Edit on Windows, `git push`; in WSL `git pull`, then build and run.
The reverse direction works the same. This is fine, but forgetting to commit or pull is the most common failure,
so make it a habit: `git status` before switching sides, and never edit the same file on both sides between pushes.

### 0.6 Line endings and editor settings (prevents Windows/Linux breakage)

Windows editors can write CRLF line endings. A shell script, Makefile or Dockerfile with CRLF fails in Linux with errors
such as `bash\r: No such file or directory`. Add these to the repo root (commit from either side), then run
`git add --renormalize .`:

`.gitattributes`:

```
* text=auto eol=lf
*.bat text eol=crlf
*.ps1 text eol=crlf
```

`.editorconfig`:

```
root = true

[*]
end_of_line = lf
insert_final_newline = true
indent_style = space
indent_size = 2

[*.py]
indent_size = 4

[Makefile]
indent_style = tab
```

On Windows run `git config --global core.autocrlf false` so Git does not fight `.gitattributes`.

**`.env` is not protected by `.gitattributes`**, because it is untracked. If you ever edit it with a Windows editor
(Notepad, or VS Code set to CRLF), every line ends in a hidden `\r`. Check and fix it in WSL:

```bash
cd /home/alsriva/projects/capmkt_data_platform
grep -c $'\r' .env                 # anything other than 0 means Windows line endings
sed -i 's/\r$//' .env              # remove them
```

In VS Code, set the status-bar line ending to `LF` for `.env`, and keep `files.eol` as `\n` in settings.

### 0.7 Python 3.11 and the project modules in WSL

Ubuntu 24.04 ships Python 3.12. We want 3.11 (it matches the Docker base image), and uv installs it
without touching the system Python.

```bash
sudo apt update
sudo apt install -y build-essential git curl make ca-certificates
curl -LsSf https://astral.sh/uv/install.sh | sh
exec $SHELL -l                         # reload the shell so uv is on PATH
uv --version                           # note this; it goes into the Dockerfile (L3)
uv python install 3.11

cd /home/alsriva/projects/capmkt_data_platform
uv python pin 3.11                     # writes .python-version
uv sync                                # creates .venv from pyproject.toml and uv.lock
```

If `pyproject.toml` has no dependencies yet, add them (run once, then commit `pyproject.toml` and `uv.lock`):

```bash
uv add requests tenacity pandas "psycopg[binary]" typer pyyaml streamlit dbt-core dbt-postgres
uv add --dev pytest ruff sqlfluff
```

| Module | Used for |
| ------ | -------- |
| `requests`, `tenacity` | NSE download client with retries |
| `pandas` | parsing and light transformation |
| `psycopg[binary]` | Postgres driver for the CLI and dashboard (binary wheels, no system libraries needed) |
| `typer` | the `capmkt_data_platform.cli` commands |
| `pyyaml` | reading `config/datasets.yml` |
| `streamlit` | dashboard |
| `dbt-core`, `dbt-postgres` | transformations |
| `pytest`, `ruff`, `sqlfluff` (dev) | tests, lint, SQL lint |

Verify:

```bash
uv run python --version                # Python 3.11.x
uv run python -c "import psycopg, pandas, typer, yaml, streamlit; print('modules ok')"
uv run dbt --version
uv run ruff --version && uv run pytest --version
```

Airflow is deliberately **not** in this list. It has its own environment (next section).

### 0.8 Airflow in WSL (separate environment)

If Airflow is already installed and working, **keep it** and only check the three rules below.

1. **Own virtualenv**, outside the repo: `/home/alsriva/airflow/.venv` (Airflow pins many libraries that clash with dbt).
2. **`AIRFLOW_HOME` outside the repo:** `/home/alsriva/airflow`, so logs and config never get committed.
3. **DAG folder points into the repo:** `/home/alsriva/projects/capmkt_data_platform/airflow/dags`.

Fresh install, using the constraint file Airflow publishes for each release so dependency versions are known-good:

```bash
mkdir -p ~/airflow /home/alsriva/projects/capmkt_data_platform/airflow/dags
uv venv ~/airflow/.venv --python 3.11
source ~/airflow/.venv/bin/activate

AIRFLOW_VERSION=<the version you want, e.g. the one `airflow version` already shows>
PYTHON_VERSION="$(python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
uv pip install "apache-airflow[postgres]==${AIRFLOW_VERSION}" \
  --constraint "https://raw.githubusercontent.com/apache/airflow/constraints-${AIRFLOW_VERSION}/constraints-${PYTHON_VERSION}.txt"
airflow version
```

The `[postgres]` extra is required when the metadata database is Postgres: it installs both Postgres drivers
(`psycopg2` and `asyncpg`) at versions tested together. Installing `apache-airflow` alone plus `psycopg2-binary`
fails on `airflow db migrate` with `ModuleNotFoundError: No module named 'asyncpg'`.

**Already installed without the extra?** Fix the existing venv in place (same variables as above, same constraint file):

```bash
source ~/airflow/.venv/bin/activate
AIRFLOW_VERSION=$(airflow version)          # or set it by hand
PYTHON_VERSION="$(python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')"
uv pip install "apache-airflow[postgres]==${AIRFLOW_VERSION}" \
  --constraint "https://raw.githubusercontent.com/apache/airflow/constraints-${AIRFLOW_VERSION}/constraints-${PYTHON_VERSION}.txt"
python -c "import asyncpg, psycopg2; print('drivers ok')"
```

`~/airflow/env.sh` (outside the repo, never committed; it reads passwords from your `.env`):

```bash
set -a; source <(sed 's/\r$//' /home/alsriva/projects/capmkt_data_platform/.env); set +a   # strips Windows \r characters
export AIRFLOW_HOME=/home/alsriva/airflow
export AIRFLOW__CORE__DAGS_FOLDER=/home/alsriva/projects/capmkt_data_platform/airflow/dags
export AIRFLOW__CORE__LOAD_EXAMPLES=False
unset AIRFLOW__CORE__SQL_ALCHEMY_CONN          # old setting name; it can silently override the one below
# 127.0.0.1 (not localhost) avoids IPv6 resolution surprises; the port is the PUBLISHED host port
# URL-encode the password so characters such as @ : / # % cannot break the connection URL
PGPASSWORD_URL="$(python3 -c 'import os, urllib.parse as u; print(u.quote(os.environ["PGPASSWORD"], safe=""))')"
export AIRFLOW__DATABASE__SQL_ALCHEMY_CONN="postgresql+psycopg2://${PGUSER}:${PGPASSWORD_URL}@127.0.0.1:${PG_HOST_PORT:-5432}/airflow_meta"
```

```bash
source ~/airflow/.venv/bin/activate && source ~/airflow/env.sh
airflow db migrate
airflow standalone                    # UI on http://localhost:8080; the admin password is printed once
```
## 2. The Airflow image variable: set once, then automatic

The variable is stored in Airflow's database and persists, so you don't set it before each `dags test`. It only needs to change when you deploy a new image tag. `make release TAG=0.2.3` now builds, deploys and updates the variable in one go. To set it by hand: `make airflow-image IMAGE_TAG=0.2.2`.

## 3. Airflow web UI

```bash
make airflow-up          # start in the background
make airflow-password    # shows the generated admin login
make airflow-status
make airflow-logs        # follow the log
make airflow-down
```

Open **http://localhost:8080** in your Windows browser. The first start takes about a minute, and the user is usually `admin`. I can't confirm exactly where Airflow 3 prints the password. The `password` command greps the log and lists any password files under `~/airflow`.

In the UI:
1. Find `capmkt_daily`. New DAGs start **paused**, so flip the toggle on.
2. Press the ▶ **Trigger** button to run it now.
3. Open the Grid or Graph view, and click a task, then **Logs**, to see the pod's output.
4. The schedule (`30 19 * * 1-5`, India time) and the next run time are shown on the DAG page.

The command-line equivalents are `airflow dags unpause capmkt_daily` and `airflow dags trigger capmkt_daily`.

**Things to know:**
- **When it runs:** scheduled runs only happen while `make airflow-up` is running and WSL is up.
- **No double runs:** once Airflow owns the schedule, turn off the Kubernetes CronJob with `--set ingest.enabled=false`.
- **Date edge case:** the DAG uses `{{ ds }}`, a UTC date. A manual trigger between midnight and about 05:30 India time can therefore pick the previous day. For that window, trigger with an explicit date, or tell me and I'll add a date parameter.

## Setup

```bash
# from the repo root
check portforward for db is setup by `ls -l scripts/portforward.sh        # and entries for the same in Makefile into the repo root`
make pf-start && make airflow-up
make airflow-image IMAGE_TAG=<the tag deployed in the cluster>
```

The Makefile calls the scripts through `bash`, so no need to set an executable bit. Then open the UI and trigger the DAG. If the first run fails, the task log in the UI shows why.

**If `airflow db migrate` reports `server closed the connection unexpectedly` or `connection refused`**, run these
in order. A `psql` inside the container does not prove this path: it uses the container's Unix socket, not TCP from WSL.

```bash
# 1. What URL does Airflow really use, and where does it come from?
env | grep -i -E 'AIRFLOW__|PG_HOST_PORT|PGPORT'
airflow config get-value database sql_alchemy_conn        # shows the password: do not paste it anywhere public
grep -n sql_alchemy_conn ~/airflow/airflow.cfg
grep -n -i -E 'airflow|PGPORT' ~/.bashrc ~/.profile       # any old exports?

# 2. What port does Docker actually publish?
docker port capmkt-postgres                               # e.g. 5432/tcp -> 0.0.0.0:5433

# 3. Does something else own that port?
ss -ltnp | grep -E ':5432|:5433'                          # expect docker-proxy, nothing else

# 4. Test the exact path Airflow uses: TCP from WSL with the password
cd /home/alsriva/projects/capmkt_data_platform && set -a && source .env && set +a
export PORT=${PG_HOST_PORT:-5432}
uv run python -c "import os, psycopg; c = psycopg.connect(host='127.0.0.1', port=int(os.environ['PORT']), dbname='airflow_meta', user=os.environ['PGUSER'], password=os.environ['PGPASSWORD'], connect_timeout=5); print(c.execute('select 1').fetchone())"
```

| What you see | Cause and fix |
| ------------ | ------------- |
| `docker port` and the URL's port differ | They must match: set `PG_HOST_PORT` once in `.env`, then `docker compose up -d postgres` (recreates the port mapping), and `source ~/airflow/env.sh` again |
| `ss` shows a process other than `docker-proxy` on that port | Another Postgres (native WSL service, an old container) owns it: stop it (`sudo systemctl disable --now postgresql`, `docker ps -a`) or pick another `PG_HOST_PORT` |
| Step 4 works but Airflow still fails | A stale `sql_alchemy_conn` in `airflow.cfg`, `~/.bashrc` or an old `AIRFLOW__CORE__...` variable overrides your URL: remove it, open a new shell, source `env.sh` |
| Step 4 also fails with the same message | The published port is not reaching this container: `docker compose down && docker compose up -d postgres`, confirm step 2 and 3 again, and check `docker compose logs postgres \| tail -20` |
| `docker ps` shows `0.0.0.0:5433->5431/tcp` (container side is not 5432), or `.env` has `PGPORT=5433:5431` | The container-side port must be **5432**, where Postgres listens. Docker accepts the connection on 5433, forwards it to 5431 where nothing listens, and drops it: that is exactly `server closed the connection unexpectedly`. Fix `.env` to `PGPORT=5432` (a plain number, never `host:container`) and `PG_HOST_PORT=5433`; compose must say `"${PG_HOST_PORT:-5432}:5432"`; run `docker compose up -d postgres` and confirm `docker port capmkt-postgres` prints `5432/tcp -> 0.0.0.0:5433` |
| `.env` has `PGPORT=5433` | Change it back to `PGPORT=5432` and put 5433 in `PG_HOST_PORT`; containers must use 5432 |
| `invalid hostPort: 5433` from any `docker compose` command, or `password authentication failed` although the password looks right | Hidden Windows carriage returns (`\r`) in `.env`. `source .env` loads `5433\r` and `lab\r` into your shell, and shell variables override the `.env` file for compose, so the port and password are subtly wrong while `echo` looks normal. Check with `grep -c $'\r' .env`, fix with `sed -i 's/\r$//' .env`, then open a **new** shell (or `unset PG_HOST_PORT PGPORT PGUSER PGPASSWORD PGDATABASE`) and use the `env.sh` above, which strips `\r` |
| `password authentication failed for user "capmkt"` | If the `.env` line endings are clean (previous row) and it still fails: the connection now reaches Postgres, so the port is fixed. The role's password is stored in the data volume when it is first created; changing `POSTGRES_PASSWORD` or `.env` later does **not** change it. Reset the role to match `.env` (command below), or wipe the volume with `make db-reset` if the data is disposable. Passwords containing `@ : / # %` also break URLs unless encoded (the `env.sh` above encodes them) |

Reset the role password to the current `.env` value without typing it (run from the repo folder; `\set pw` reads the container's own `POSTGRES_PASSWORD`):

```bash
docker compose exec -T postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1' <<'SQL'
\set u `echo "$POSTGRES_USER"`
\set pw `echo "$POSTGRES_PASSWORD"`
ALTER ROLE :"u" PASSWORD :'pw';
SQL
```

It prints `ALTER ROLE`. This works without a password because the container's local socket is trusted, which is also why
the earlier in-container `psql` worked while TCP from WSL failed.

The metadata database `airflow_meta` is created by `docker/initdb/00_airflow_meta.sql` (L2), so it only exists on a
**fresh** Postgres volume. If you set up Postgres before adding that file, create it once:
`docker compose exec postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "CREATE DATABASE airflow_meta;"'`.

Until Phase 5, DAG tasks can call the project environment from a `BashOperator`, for example
`cd /home/alsriva/projects/capmkt_data_platform && uv run python -m capmkt_data_platform.cli healthcheck`.
In Phase 5 these become containers.

### 0.9 Windows side

```powershell
uv python install 3.11
cd <your windows capmkt_data_platform folder>
uv sync                                # creates the Windows .venv; git-ignored
```

- **Windows tools reach WSL services on `localhost`.** WSL2 forwards published ports, so DBeaver or a Windows dbt
  can use `localhost:5432` for the Postgres container, and a browser can use `localhost:8501` (Streamlit) and `localhost:8080` (Airflow).
- **Port conflict:** if a native Windows PostgreSQL service owns 5432, Docker's publish fails or you connect to the wrong
  database. Stop the Windows service, or set `PG_HOST_PORT=5433` in `.env` (the container still listens on 5432 inside; keep `PGPORT=5432`) and use port 5433 from Windows tools and from WSL host tools such as Airflow.
- Use the same `.env` values on both sides, but keep each side's `.env` file uncommitted.

### 0.10 L0 verification checklist

```bash
pwd                                            # /home/alsriva/projects/capmkt_data_platform
git remote -v && git status                    # tracked, clean, .env not listed
docker compose config --quiet && echo "compose OK"
uv run python --version                        # 3.11.x
uv run dbt --version
docker compose ps                              # postgres healthy
(source ~/airflow/.venv/bin/activate && airflow version)
```

- [ ] Repo clone is at `/home/alsriva/projects/capmkt_data_platform`, with compose, Makefile and `docker/` inside it
- [ ] `.gitattributes` and `.editorconfig` committed
- [ ] Python 3.11 and project modules work in WSL; `uv.lock` committed
- [ ] Airflow has its own venv, `AIRFLOW_HOME` outside the repo, and DAG folder inside the repo
- [ ] You know which working copy you edit (Option A or B) and `git status` is clean on both sides

---

## Part A: Docker

### L1 (Thu 19 Nov): Hygiene and Docker fundamentals

**Goal:** a clean repo and a working mental model of images, containers and volumes.

**1. Repo hygiene (30 min).** `.env` is tracked in your repo and `logs/` is committed.

```bash
git switch main && git pull && git switch -c feature/l01-docker-basics
git rm --cached .env && git rm -r --cached logs
printf '.env\nlogs/\ndata/\n' >> .gitignore
cp .env .env.example        # then edit .env.example: replace real values with placeholders
git add .gitignore .env.example && git commit -m "chore(security): stop tracking .env and logs"
```

Rotate the database password you used. The old value stays in git history; for a throwaway local
password that is acceptable, but note it in your daily log as a lesson.

**2. Install Docker Engine in WSL (30 min).**

```bash
sudo systemctl disable --now postgresql 2>/dev/null || true   # free port 5432 if native Postgres exists
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker $USER && newgrp docker
docker run --rm hello-world
docker version && docker info | head -20
```

(Docker Desktop with WSL integration also works. Use one or the other, not both.)

**3. Core command drill (60 min).** Use port 5433 so nothing collides later.

```bash
docker run -d --name pg-lab -e POSTGRES_PASSWORD=lab -p 5433:5432 \
  -v pg-lab-data:/var/lib/postgresql/data postgres:16
docker ps && docker logs -f pg-lab            # Ctrl+C to stop following
docker exec -it pg-lab psql -U postgres -c "create table t(i int); insert into t values (1);"
docker rm -f pg-lab                           # remove the container...
docker run -d --name pg-lab -e POSTGRES_PASSWORD=lab -p 5433:5432 \
  -v pg-lab-data:/var/lib/postgresql/data postgres:16
docker exec -it pg-lab psql -U postgres -c "select * from t;"   # ...the data survived
docker rm -f pg-lab && docker volume rm pg-lab-data             # now it is really gone
docker inspect <container>; docker stats --no-stream; docker system df
```

**4. Write in your own words (30 min, in `docs/lab/L01.md`):** image vs container, what a layer
is, volume vs bind mount, what `-p 5433:5432` means, why `:latest` is a bad production tag.

**Break it:** run the Postgres container without `-v`, insert a row, `docker rm -f`, start again.
The data is gone. Write down why.

**Deliverable:** `.env` untracked, `.env.example` committed, `docs/lab/L01.md`.
**Interview check:** What is the difference between an image and a container? Where does container data live and when is it lost?

---

### L2 (Fri 20 Nov): Postgres in Docker Compose

**Goal:** the database from the design plan, reproducible with one command.

**1. Prepare the DDL.** Copy your DDL files into `docker/initdb/`, **except** the script that
creates the role and databases (the `POSTGRES_*` variables do that). Add one extra file now so
Airflow can reuse the server later:

```bash
mkdir -p docker/initdb
cp db_design/01_schemas.sql db_design/02_audit_tables.sql db_design/03_raw_tables.sql \
   db_design/04_ref_tables.sql db_design/05_triggers.sql docker/initdb/   # adjust to your real file names
echo "CREATE DATABASE airflow_meta;" > docker/initdb/00_airflow_meta.sql
```

Scripts in `/docker-entrypoint-initdb.d` run in name order, once, when the data directory is empty.

**2. `docker-compose.yml`:**

```yaml
name: capmkt

services:
  postgres:
    image: postgres:16
    container_name: capmkt-postgres
    environment:
      POSTGRES_USER: ${PGUSER}
      POSTGRES_PASSWORD: ${PGPASSWORD}
      POSTGRES_DB: ${PGDATABASE}
    ports:
      - "${PG_HOST_PORT:-5432}:5432"    # host side is configurable; the container side stays 5432
    volumes:
      - pgdata:/var/lib/postgresql/data
      - ./docker/initdb:/docker-entrypoint-initdb.d:ro
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER} -d $${POSTGRES_DB}"]
      interval: 5s
      timeout: 3s
      retries: 10
      start_period: 10s
    restart: unless-stopped

volumes:
  pgdata: {}
```

**Two different ports, two different variables.** `PG_HOST_PORT` is the port published on your machine
(for WSL host tools, Airflow, DBeaver); leave it unset to use 5432, or set `PG_HOST_PORT=5433` in `.env`
if 5432 is taken. `PGPORT` is the port **inside** the Docker network and must stay `5432` in `.env`:
containers reach `postgres:5432` directly and never use the published port. Mixing them up is the
most common cause of "connection refused" between containers or from the host.

**Indentation matters.** `name:`, `services:` and `volumes:` are three top-level keys and must start in
column 0. `postgres:` is indented 2 spaces under `services:`, and `pgdata:` is indented 2 spaces under `volumes:`.
If `volumes:` is indented, Compose reads it as a service and fails with
`services.volumes.pgdata false schema`. Use spaces, never tabs. Always validate before running:

```bash
docker compose config --quiet && echo "compose file OK"     # prints nothing but OK when valid
```

Run it from the folder that contains `docker-compose.yml` (the repo root). If you see a path such as
`~/projects/docker-compose.yml` in an error, you are in the parent folder or the file was saved one level
too high: it must sit next to the `Makefile`, `Dockerfile` and `.env`.

**3. `Makefile`** (recipes must be indented with a TAB):

```make
.PHONY: db-up db-down db-reset build health

db-up:
	docker compose up -d postgres

db-down:
	docker compose down

db-reset:
	docker compose down -v && docker compose up -d postgres

build:
	docker build -t capmkt:dev .

health:
	docker compose run --rm app healthcheck
```

**4. Verify.**

```bash
make db-up && docker compose ps               # wait for "healthy"
# Single quotes: the variables are expanded INSIDE the container, where POSTGRES_USER/DB are always set
docker compose exec postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "\dn"'
# Interactive session:
docker compose exec -it postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"'
```

If you see `role "postgres" does not exist`, `psql` was run without the right user. The container
only has the role named by `POSTGRES_USER` (from your `.env`), so never rely on the default.
Add a shortcut to the Makefile (TAB-indented) so you do not retype it:

```make
psql:
	docker compose exec -it postgres sh -c 'psql -U "$$POSTGRES_USER" -d "$$POSTGRES_DB"'
```

(`$$` is how a Makefile passes a literal `$` to the shell.)

Test your three triggers by hand (future trade date rejected, UPDATE blocked, symbol upper-cased).

**Break it:** edit a file in `docker/initdb/`, then `docker compose down && docker compose up -d`.
Nothing changes, because init scripts only run on an empty volume. Fix it with `make db-reset`
and explain the difference between `down` and `down -v`.

**Deliverable:** compose file, Makefile, `docker/initdb/`, trigger test output in the daily log.
**Interview check:** Why a healthcheck, and why a named volume instead of a bind mount for database files?

---

### L3 (Mon 23 Nov): The pipeline image

**Goal:** a small, cached, non-root image built with uv.

**1. Stand-in CLI.** Put this in `src/capmkt_data_platform/cli.py` (merge with your existing CLI if one exists):

```python
"""Minimal CLI used by the container lab."""

import os
from datetime import date

import psycopg
import typer

app = typer.Typer(no_args_is_help=True)


def _dsn() -> str:
    return (
        f"host={os.environ.get('PGHOST', 'localhost')} "
        f"port={os.environ.get('PGPORT', '5432')} "
        f"dbname={os.environ['PGDATABASE']} "
        f"user={os.environ['PGUSER']} "
        f"password={os.environ['PGPASSWORD']}"
    )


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
    except Exception as exc:  # noqa: BLE001
        typer.echo(f"UNHEALTHY: {exc}", err=True)
        raise typer.Exit(code=1)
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


if __name__ == "__main__":
    app()
```

**2. `.dockerignore`** (what must never enter the build context):

```
.git
.venv
.env
.env.*
!.env.example
data/
logs/
**/__pycache__
*.pyc
*.zip
*.parquet
.pytest_cache
.ruff_cache
dbt/target
dbt/dbt_packages
dbt/logs
docs/
k8s/
charts/
```

**3. `Dockerfile`:**

```dockerfile
# syntax=docker/dockerfile:1

FROM python:3.11-slim-bookworm AS builder
# Pin to the version printed by `uv --version` on your machine
COPY --from=ghcr.io/astral-sh/uv:0.X.Y /uv /uvx /bin/
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy
WORKDIR /app

# Dependency layer: rebuilt only when pyproject.toml or uv.lock change
RUN --mount=type=cache,target=/root/.cache/uv \
    --mount=type=bind,source=uv.lock,target=uv.lock \
    --mount=type=bind,source=pyproject.toml,target=pyproject.toml \
    uv sync --locked --no-install-project --no-dev

# Project layer: rebuilt on every source change
COPY . /app
RUN --mount=type=cache,target=/root/.cache/uv \
    uv sync --locked --no-dev


FROM python:3.11-slim-bookworm AS runtime
RUN groupadd --system --gid 10001 app \
 && useradd  --system --uid 10001 --gid app --no-create-home app
WORKDIR /app
COPY --from=builder --chown=app:app /app /app
ENV PATH="/app/.venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    DBT_PROFILES_DIR=/app/dbt
# data/ is excluded by .dockerignore, so the folder the pipeline writes downloads to must be created here.
# (COPY --chown fixes the files it copies, not directories that do not exist yet.)
RUN mkdir -p /app/data/landing && chown -R 10001:10001 /app/data
USER 10001
ENTRYPOINT ["python", "-m", "capmkt_data_platform.cli"]
CMD ["--help"]
```

The numeric `USER 10001` matters: Kubernetes can only verify `runAsNonRoot` against a numeric UID.

**4. Build and inspect.**

```bash
make build
docker run --rm capmkt:dev                    # prints CLI help
docker images capmkt; docker history capmkt:dev
docker run --rm --entrypoint id capmkt:dev    # uid=10001, not root
```

**5. Cache experiment.** Rebuild after (a) editing a `.py` file and (b) adding a dependency
with `uv add`. Record which layers were reused each time and how long each build took.

**Break it (security):** temporarily delete `.env` from `.dockerignore`, rebuild, then run
`docker run --rm --entrypoint ls capmkt:dev -la /app` and see the secrets file inside the image.
Restore the ignore rule. Also write `Dockerfile.naive` (single stage, `python:3.11`, plain `pip install`)
and compare image sizes in your notes.

**Deliverable:** `Dockerfile`, `.dockerignore`, `cli.py`, size and cache notes in `docs/lab/L03.md`.
**Interview check:** Why multi-stage? Why order `COPY` of lock files before source? Why a non-root user?

---

### L4 (Tue 24 Nov): The pipeline inside Compose

**Goal:** run the pipeline as a container that talks to the database container.

Add this under `services:` in `docker-compose.yml`, directly after the `postgres:` block and
**above** the top-level `volumes:` block, indented 2 spaces like `postgres:`. Then run
`docker compose config --quiet`.

```yaml
  app:
    build: .
    image: capmkt:dev
    profiles: ["tools"]
    env_file: .env
    environment:
      PGHOST: postgres          # the service name, not localhost
      PGPORT: "5432"            # container-side port; forced here so a host-side value in .env cannot leak in
    depends_on:
      postgres:
        condition: service_healthy
```

(`environment` overrides `PGHOST=localhost` and any `PGPORT` in `.env`. Containers always talk to
`postgres:5432` on the Docker network; the published host port, such as 5433, is only for tools on your machine.)

```bash
make db-up
docker compose run --rm app healthcheck           # OK schemas=5 raw.bhavcopy_cm rows=0
docker compose run --rm app load-sample
docker compose run --rm app load-sample           # run twice: still 3 rows (idempotent)
docker compose run --rm app healthcheck           # rows=3
docker compose run --rm --entrypoint dbt app debug   # "All checks passed" proves dbt can reach the DB
```

If `dbt debug` fails on the profile, check that `dbt/profiles.yml` reads the `PG*` environment variables.

**Break it:**
1. `docker compose run --rm -e PGHOST=localhost app healthcheck` fails: inside a container,
   `localhost` is the container itself. Explain the Docker network and service DNS.
2. `docker compose stop postgres && docker compose run --rm --no-deps app healthcheck` fails fast.
   Note the difference between `depends_on` (start order and health) and retry logic in your code.

**Deliverable:** working `app` service, `make health`, and a short note on container networking in `docs/lab/L04.md`.
**Interview check:** How do containers find each other in compose? What does `depends_on: service_healthy` guarantee, and what does it not?

---

### L5 (Wed 25 Nov): Dashboard, image security, CI and registry

**Goal:** a second service from the same image, a scanned image, and an automated build.

**1. Stand-in dashboard**, `dashboards/streamlit_app.py`:

```python
import os

import pandas as pd
import psycopg
import streamlit as st

st.set_page_config(page_title="capmkt", layout="wide")
st.title("Capital Markets Data Platform")


@st.cache_data(ttl=30)
def query(sql: str) -> pd.DataFrame:
    dsn = (
        f"host={os.environ.get('PGHOST', 'localhost')} port={os.environ.get('PGPORT', '5432')} "
        f"dbname={os.environ['PGDATABASE']} user={os.environ['PGUSER']} password={os.environ['PGPASSWORD']}"
    )
    with psycopg.connect(dsn, connect_timeout=5) as conn, conn.cursor() as cur:
        cur.execute(sql)
        cols = [d.name for d in cur.description]
        return pd.DataFrame(cur.fetchall(), columns=cols)


st.subheader("Ingestion log")
st.dataframe(
    query(
        "select load_id, dataset, trade_date, status, rows_loaded, finished_at "
        "from audit.ingestion_log order by load_id desc limit 20"
    )
)
st.subheader("Rows per trade date")
st.bar_chart(
    query(
        "select trade_date, count(*) as rows from raw.bhavcopy_cm group by 1 order by 1"
    ),
    x="trade_date",
    y="rows",
)
```

**2. Compose service.** Same rule as L4: add it under `services:`, above the top-level `volumes:` block, and run `docker compose config --quiet`.

```yaml
  streamlit:
    image: capmkt:dev
    depends_on:
      postgres:
        condition: service_healthy
    env_file: .env
    environment:
      PGHOST: postgres
      PGPORT: "5432"            # container-side port, same as the app service
    entrypoint: ["streamlit", "run", "dashboards/streamlit_app.py",
                 "--server.port=8501", "--server.address=0.0.0.0", "--server.headless=true"]
    ports:
      - "8501:8501"
    mem_limit: 512m
    healthcheck:
      test: ["CMD", "python", "-c", "import urllib.request; urllib.request.urlopen('http://localhost:8501/_stcore/health')"]
      interval: 10s
      timeout: 3s
      retries: 5
    restart: unless-stopped
```

`docker compose up -d streamlit` then open `http://localhost:8501` from Windows.
The slim image has no `curl`, which is why the healthcheck uses Python.

**If `http://localhost:8501` does not load,** "Started" only means the container was created. Check, in order:

```bash
docker compose ps -a                                 # running, exited or restarting? health?
docker compose logs --tail 50 streamlit              # the real reason is almost always here
docker inspect capmkt-streamlit-1 --format '{{.State.Status}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}}'
docker port capmkt-streamlit-1                       # expect: 8501/tcp -> 0.0.0.0:8501
curl -sS -o /dev/null -w "%{http_code}\n" http://127.0.0.1:8501/_stcore/health    # from WSL; expect 200
```

| What you see | Cause and fix |
| ------------ | ------------- |
| Status `exited` or `restarting`, logs say `File does not exist: dashboards/streamlit_app.py` | The service uses `image: capmkt:dev`, which was built **before** you added the dashboard file. Rebuild and recreate: `make build && docker compose up -d --force-recreate streamlit` |
| Logs say `No module named streamlit` (or pandas) | Dependency missing from `pyproject.toml`/`uv.lock`: `uv add streamlit pandas`, commit, then rebuild as above |
| Page loads but shows `connection to server at "172.18.0.2", port 5433 failed: Connection refused` | The container is using the **host** port (5433) as the database port. Containers must use `postgres:5432`. Add `PGPORT: "5432"` under `environment:` of the service, then `docker compose up -d --force-recreate streamlit`. Check with `docker compose exec streamlit env \| grep ^PGPORT` |
| `oom=true` | Memory limit too low (left over from the "break it" drill?): set `mem_limit: 512m` |
| No `ports:` line, or `docker port` prints nothing | The service lacks `ports: ["8501:8501"]`: add it and run `docker compose up -d streamlit` |
| `curl` from WSL prints 200 but the Windows browser fails | WSL-to-Windows port forwarding: try `http://127.0.0.1:8501`, check `.wslconfig` has no `localhostForwarding=false`, check whether another Windows program uses 8501 (`netstat -ano \| findstr 8501` in PowerShell), then `wsl --shutdown` and restart |
| `curl` from WSL fails but the container is running | Streamlit is not listening on all interfaces: confirm `--server.address=0.0.0.0` is in the `entrypoint` |

**3. Scan the image** (run the scanner as a container, no install):

```bash
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock aquasec/trivy:latest \
  image --severity HIGH,CRITICAL capmkt:dev
```

Record what it finds. Fix what a base-image bump or dependency update fixes; for the rest, write
down why it is not exploitable here or what you would do in a real team.

**4. Tag and publish via CI.** Create the file `.github/workflows/ci.yml` in your repo (in WSL:
`mkdir -p .github/workflows`, then create the file with VS Code), commit it, and push. GitHub runs the workflow on its own
servers, so nothing here runs on your machine. Each `uses:` line names a ready-made action and its version
(for example `@v4`); see "Checking action versions" right after the workflow.

```yaml
name: ci
on:
  push:
    branches: [main]
    tags: ["v*"]
  pull_request:

permissions:
  contents: read
  packages: write

jobs:
  image:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: docker/setup-buildx-action@v3
      - uses: docker/login-action@v3
        if: startsWith(github.ref, 'refs/tags/v')
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - id: meta
        uses: docker/metadata-action@v5
        with:
          images: ghcr.io/${{ github.repository }}
          tags: |
            type=semver,pattern={{version}}
            type=sha
      - uses: docker/build-push-action@v6
        with:
          context: .
          push: ${{ startsWith(github.ref, 'refs/tags/v') }}
          tags: ${{ steps.meta.outputs.tags }}
          cache-from: type=gha
          cache-to: type=gha,mode=max
```

Pull requests build only; tags push `0.1.0` and a SHA tag to GHCR. Tag `v0.1.0` at the end of the day.

**Checking action versions.** A line such as `uses: actions/checkout@v4` means "run the `checkout` action from the GitHub
repository `actions/checkout`, at the release tagged `v4`". Action authors publish new major versions over time (v5, v6, and so on),
and very old ones can stop working when GitHub retires the runtime they depend on. My versions were current when I wrote this, but
I cannot see today's releases, so check each one once:

| Line in the workflow | Open this page |
| -------------------- | -------------- |
| `actions/checkout@v4` | `https://github.com/actions/checkout` |
| `docker/setup-buildx-action@v3` | `https://github.com/docker/setup-buildx-action` |
| `docker/login-action@v3` | `https://github.com/docker/login-action` |
| `docker/metadata-action@v5` | `https://github.com/docker/metadata-action` |
| `docker/build-push-action@v6` | `https://github.com/docker/build-push-action` |

On each page, look at the **Releases** link (right-hand side) or the usage example at the top of the README. If the newest
major version is higher than the one in the file, change the number (for example `@v4` to `@v5`), unless the release notes mention a
breaking change you have not read. Note the pattern `@v4` follows the major version, so you get fixes within v4 automatically.

**Running and verifying it.**

```bash
git add .github/workflows/ci.yml && git commit -m "ci: build and publish image"
git push -u origin feature/l05-docker-ci          # opens a PR: this run only builds, it does not push an image
```

1. On GitHub, open the **Actions** tab, select the run, and read each step. Red means a step failed; the log shows why.
2. After the PR is merged, publish the image: `git tag -a v0.1.0 -m "Docker complete" && git push origin v0.1.0`. This second run pushes to GHCR.
3. On your profile or the repo page, open **Packages** to see `ghcr.io/coolaries26/capmkt-data-platform`. It starts **private**; leave it private unless you
   want others to pull it.
4. If the push step fails with a permissions error, open the repo **Settings**, then **Actions**, then **General**, and under
   **Workflow permissions** choose **Read and write permissions**. The `permissions: packages: write` block in the file also needs to be present.

**If the build step fails with `uv sync --locked ... did not complete successfully: exit code: 1`.** That line only names the failing
step. The real reason is a few lines **above** it in the log (expand the "Build" step on GitHub and scroll up to the lines that start
with `#NN` and mention `uv`). CI builds from a fresh `git clone`, not from your working folder, so it fails when your local folder has
something the pushed commit does not. Check:

```bash
git ls-files uv.lock pyproject.toml .python-version      # all three must be listed, i.e. committed
git status --short                                       # uv.lock or pyproject.toml shown here = not committed yet
uv lock --check && echo "lock is up to date"             # fails if pyproject.toml changed since the last uv lock
rm -rf /tmp/ci-check && git clone --branch <your-branch> https://github.com/coolaries26/capmkt-data-platform.git /tmp/ci-check
(cd /tmp/ci-check && docker build -t capmkt:ci-check .)  # reproduces the CI build exactly
```

| Message above the error | Cause and fix |
| ----------------------- | ------------- |
| `The lockfile at uv.lock needs to be updated, but --locked was provided` | You added or changed dependencies (`uv add streamlit pandas ...`) but did not commit the updated lock file: `uv lock`, then `git add uv.lock pyproject.toml`, commit, push |
| `uv.lock: not found` or `failed to compute cache key` | `uv.lock` is not in the repository (not committed, or listed in `.gitignore`): remove it from `.gitignore`, `git add uv.lock`, commit, push |
| `No interpreter found for Python >=3.12` (or similar) | `requires-python` in `pyproject.toml` is higher than the image's Python 3.11: set `requires-python = ">=3.11"`, run `uv lock`, commit both files |
| `Failed to build <package>` or a compiler error | A dependency has no pre-built wheel for this platform and tries to compile: use the `psycopg[binary]` form, or add `build-essential libpq-dev` to the builder stage |
| `Failed to download` or a timeout | Network blip on the runner: re-run the job |
| `pull access denied` / `manifest unknown` for `ghcr.io/astral-sh/uv:0.X.Y` | The `0.X.Y` placeholder in the Dockerfile was never replaced with a real version (the output of `uv --version`) |

**Break it:** set `mem_limit: 50m`, recreate the service, and watch it die.
`docker inspect capmkt-streamlit-1 --format '{{.State.OOMKilled}}'` prints `true`. Restore 512m.

## helper scripts to do port forward for postgresql and streamlit

### 1. Port-forwards: start automatically and reconnect

`kubectl port-forward` stops when its pod restarts, so a one-off command isn't enough. `scripts/portforward.sh` runs both forwards in a background loop that reconnects whenever a pod restarts, and keeps retrying until the cluster is up.

| Service | Local address |
| ------- | ------------- |
| Postgres (DBeaver, psql) | `localhost:5434` |
| Streamlit (browser) | `http://localhost:8502` |

```bash
make pf-start      # start both (safe to repeat)
make pf-status     # shows "CONNECTED" when a forward works
make pf-stop
```

`make helm-up` (and so `make release`) now starts them automatically at the end. Logs are in `~/.local/state/capmkt-pf/`.

To come it up when open any WSL terminal, add this line to `~/.bashrc`. Starting is idempotent, so it won't create duplicates:

```bash
bash ~/projects/capmkt-data-platform/scripts/portforward.sh start >/dev/null 2>&1
```

**Week 1 checkpoint (Fri 27 Nov is on the Kubernetes side; take 15 minutes now):** with only
`make db-up && docker compose run --rm app load-sample && docker compose up -d streamlit`,
can someone else run your stack? If not, fix the README quick start before moving on.

---

## Part B: Kubernetes

### L6 (Thu 26 Nov): Cluster basics with kind

**Goal:** comfortable with the cluster, pods, Deployments and `kubectl`.

> **GPU note:** a kind cluster runs its nodes as Docker containers inside WSL2, so it cannot schedule your Intel UHD 620.
> GPU and OpenVINO work is kept out of the core lab and lives in **Appendix D** as a time-boxed optional experiment.

**1. Install the tools (30 min).**

```bash
# kubectl
curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
# kind (check `uname -m` first: x86_64 uses kind-linux-amd64, aarch64 uses kind-linux-arm64)
curl -Lo ./kind https://github.com/kubernetes-sigs/kind/releases/latest/download/kind-linux-amd64
sudo install -m 0755 kind /usr/local/bin/kind
rm kind
# helm (v3 or v4: everything in this lab works with both)
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
# convenience
echo 'alias k=kubectl; source <(kubectl completion bash); complete -F __start_kubectl k' >> ~/.bashrc
```

**2. `k8s/kind-config.yaml` and cluster:**

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: capmkt
nodes:
  - role: control-plane
  - role: worker
  - role: worker
```

```bash
kind create cluster --config k8s/kind-config.yaml
kubectl cluster-info --context kind-capmkt
kubectl get nodes -o wide && kubectl -n kube-system get pods
```

Add `kind-up` and `kind-down` targets to the Makefile (`kind create cluster --config ...` / `kind delete cluster --name capmkt`).

**3. Object drill (90 min).**

```bash
kubectl create namespace scratch
kubectl -n scratch create deployment web --image=nginx:1.27 --replicas=2
kubectl -n scratch get pods -o wide
kubectl -n scratch expose deployment web --port=80
kubectl -n scratch port-forward svc/web 8080:80          # http://localhost:8080
kubectl -n scratch scale deployment web --replicas=4
kubectl -n scratch set image deployment/web nginx=nginx:1.27-alpine
kubectl -n scratch rollout status deployment/web
kubectl -n scratch rollout history deployment/web
kubectl -n scratch get deployment web -o yaml            # read it
kubectl explain deployment.spec.strategy                 # built-in docs
kubectl -n scratch create deployment x --image=nginx --dry-run=client -o yaml   # generate manifests
```

Draw, from memory, the control plane (API server, etcd, scheduler, controller manager) and
node components (kubelet, container runtime, kube-proxy, CNI). Then verify against
`kubectl -n kube-system get pods`.

**Break it:**
1. `kubectl -n scratch delete pod <one-pod>`: it comes back. Say which controller did that.
2. `kubectl -n scratch set image deployment/web nginx=nginx:does-not-exist`: watch
   `ImagePullBackOff`, read `kubectl -n scratch describe pod <pod>` (Events), then
   `kubectl -n scratch rollout undo deployment/web`.

Clean up: `kubectl delete namespace scratch`.

**Deliverable:** `k8s/kind-config.yaml`, `kind-up/down`, `docs/lab/L06.md` (diagram plus the two failures explained).
**Interview check:** What happens, step by step, when you run `kubectl apply` on a Deployment? Pod vs ReplicaSet vs Deployment?

---

### L7 (Fri 27 Nov): Postgres on Kubernetes (StatefulSet, Secret, ConfigMap, PVC)

**Goal:** stateful workload done properly, with configuration kept out of images.

**1. Files under `k8s/base/`.**

`00-namespace.yaml`:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: capmkt
```

`10-config.yaml` (non-secret settings):

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: capmkt-config
  namespace: capmkt
data:
  PGHOST: postgres
  PGPORT: "5432"
```

`20-postgres.yaml`:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: postgres-headless
  namespace: capmkt
spec:
  clusterIP: None
  selector: {app: postgres}
  ports:
    - {name: pg, port: 5432}
---
apiVersion: v1
kind: Service
metadata:
  name: postgres
  namespace: capmkt
spec:
  selector: {app: postgres}
  ports:
    - {name: pg, port: 5432, targetPort: pg}
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: postgres
  namespace: capmkt
spec:
  serviceName: postgres-headless
  replicas: 1
  selector:
    matchLabels: {app: postgres}
  template:
    metadata:
      labels: {app: postgres}
    spec:
      containers:
        - name: postgres
          image: postgres:16
          ports:
            - {name: pg, containerPort: 5432}
          env:
            - name: POSTGRES_USER
              valueFrom: {secretKeyRef: {name: capmkt-db, key: PGUSER}}
            - name: POSTGRES_PASSWORD
              valueFrom: {secretKeyRef: {name: capmkt-db, key: PGPASSWORD}}
            - name: POSTGRES_DB
              valueFrom: {secretKeyRef: {name: capmkt-db, key: PGDATABASE}}
            - name: PGDATA
              value: /var/lib/postgresql/data/pgdata
          readinessProbe:
            exec:
              command: ["sh", "-c", "pg_isready -U $POSTGRES_USER -d $POSTGRES_DB"]
            initialDelaySeconds: 5
            periodSeconds: 5
          livenessProbe:
            exec:
              command: ["sh", "-c", "pg_isready -U $POSTGRES_USER -d $POSTGRES_DB"]
            initialDelaySeconds: 30
            periodSeconds: 10
          resources:
            requests: {cpu: 100m, memory: 256Mi}
            limits: {memory: 512Mi}
          volumeMounts:
            - {name: data, mountPath: /var/lib/postgresql/data}
            - {name: initdb, mountPath: /docker-entrypoint-initdb.d, readOnly: true}
      volumes:
        - name: initdb
          configMap:
            name: postgres-initdb
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 2Gi
```

`secret.example.yaml` (shape only, placeholder values, safe to commit):

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: capmkt-db
  namespace: capmkt
type: Opaque
stringData:
  PGUSER: capmkt
  PGPASSWORD: change_me
  PGDATABASE: capmkt
```

**2. Apply.** The real Secret and the init ConfigMap are created from existing files, so
`docker/initdb/` stays the single source of truth for the DDL:

```bash
kubectl apply -f k8s/base/00-namespace.yaml
set -a; source .env; set +a
kubectl -n capmkt create secret generic capmkt-db \
  --from-literal=PGUSER="$PGUSER" --from-literal=PGPASSWORD="$PGPASSWORD" --from-literal=PGDATABASE="$PGDATABASE"
kubectl -n capmkt create configmap postgres-initdb --from-file=docker/initdb/
kubectl apply -f k8s/base/10-config.yaml -f k8s/base/20-postgres.yaml
kubectl -n capmkt get pods -w
kubectl -n capmkt exec -it postgres-0 -- psql -U "$PGUSER" -d "$PGDATABASE" -c '\dn'
kubectl -n capmkt get pvc,svc,sts
```

Note that a Secret is base64-encoded, not encrypted: `kubectl -n capmkt get secret capmkt-db -o jsonpath='{.data.PGPASSWORD}' | base64 -d`.
Write down what that means for how you treat Secrets in git and in a real cluster.

**Break it:**
1. Create a marker table, then `kubectl -n capmkt delete pod postgres-0`. The pod returns and the table is still there. Why?
2. `kubectl -n capmkt scale sts postgres --replicas=0`, then `kubectl -n capmkt delete pvc data-postgres-0`, then scale back to 1.
   The database is empty. Explain what a PVC is and how StatefulSet differs from Deployment for storage.
3. Edit the init ConfigMap and delete the pod: the new script is **not** re-run. Compare with L2.

**Deliverable:** `k8s/base/*`, Makefile target `k8s-apply`, `docs/lab/L07.md`.
**Interview check:** StatefulSet vs Deployment? What is a headless service for? Why are probes separate for readiness and liveness?

---

### L8 (Mon 30 Nov): Job and CronJob for the pipeline

**Goal:** run the pipeline image as a batch workload, on a schedule, with sane limits.

**0. Prerequisite check (from L6).** The tools and the cluster must exist before anything below works:

```bash
kind version && kubectl version --client && helm version --short
kind get clusters                    # must list: capmkt
kubectl get nodes                    # 3 nodes, all Ready
```

If `kind: command not found`, do L6 step 1 (install) and step 2 (create the cluster) first.

**1. Get the image into kind.** kind nodes cannot see your local Docker images until you load them.
Use a fixed tag, never `latest`:

```bash
docker build -t capmkt:0.1.0 .
kind load docker-image capmkt:0.1.0 --name capmkt
```

**2. One-off Job**, `k8s/base/30-job-load-sample.yaml`:

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: load-sample
  namespace: capmkt
spec:
  backoffLimit: 2
  activeDeadlineSeconds: 300
  template:
    spec:
      restartPolicy: Never
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
      containers:
        - name: ingest
          image: capmkt:0.1.0
          imagePullPolicy: IfNotPresent
          args: ["load-sample"]
          envFrom:
            - configMapRef: {name: capmkt-config}
            - secretRef: {name: capmkt-db}
          resources:
            requests: {cpu: 100m, memory: 128Mi}
            limits: {memory: 256Mi}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
          volumeMounts:
            - {name: tmp, mountPath: /tmp}
      volumes:
        - name: tmp
          emptyDir: {}
```

```bash
kubectl apply -f k8s/base/30-job-load-sample.yaml
kubectl -n capmkt get jobs,pods
kubectl -n capmkt logs job/load-sample
```

Note how `command` and `args` map to Docker: `command` replaces `ENTRYPOINT`, `args` replaces `CMD`.
Here we only set `args`, so the image's Python entrypoint stays and runs `load-sample`.

**3. CronJob**, `k8s/base/31-cronjob-ingest.yaml`: same pod template, wrapped:

```yaml
apiVersion: batch/v1
kind: CronJob
metadata:
  name: capmkt-ingest
  namespace: capmkt
spec:
  schedule: "30 19 * * 1-5"
  timeZone: "Asia/Kolkata"
  concurrencyPolicy: Forbid
  startingDeadlineSeconds: 3600
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 2
      activeDeadlineSeconds: 900
      ttlSecondsAfterFinished: 86400
      template:
        spec:
          # copy the pod spec from the Job above (restartPolicy, securityContext, containers, volumes)
```

```bash
kubectl apply -f k8s/base/31-cronjob-ingest.yaml
kubectl -n capmkt get cronjob                      # shows schedule and timezone
kubectl -n capmkt create job --from=cronjob/capmkt-ingest manual-1    # trigger without waiting
kubectl -n capmkt logs job/manual-1
# to run for a specific date
helm upgrade --install capmkt charts/capmkt -n capmkt --set image.tag=0.2.0 -f values-local.yaml --set ingest.date=2026-12-05
# to run for specific range backfill
helm upgrade --install capmkt charts/capmkt -n capmkt --set image.tag=0.2.0 -f values-local.yaml \
  --set backfill.enabled=true --set backfill.start=2026-11-30 --set backfill.end=2026-12-04
kubectl -m capmke get jobs
kubectl -n capmkt create job --from=cronjob/capmkt-ingest manual-holiday
kubectl -n capmkt logs -f job/manual-holiday
kubectl -n capmkt get job manual-holiday          # expect Complete 1/1, not Failed
```

Write a sentence for each field: `concurrencyPolicy`, `startingDeadlineSeconds`, `backoffLimit`,
`activeDeadlineSeconds`, `ttlSecondsAfterFinished`. When your real ingest exists, the args become
`["ingest", "--dataset", "bhavcopy_cm", "--date", "today"]` (support `today` in the CLI).

**Break it (three drills, one at a time):**
1. **Wrong credentials:** recreate the Secret with a wrong `PGPASSWORD`, run a Job, and find the
   error with `kubectl logs`. Restore it.
2. **OOMKilled:** set `limits.memory: 20Mi` and run again. `kubectl -n capmkt describe pod <pod>`
   shows `Reason: OOMKilled` and `Exit Code: 137`. Explain requests vs limits.
3. **Image pull failure:** change the tag to `capmkt:latest` or a tag you did not load.
   Observe `ErrImagePull`/`ImagePullBackOff`, and explain `imagePullPolicy` and why kind needs `kind load`.

**Deliverable:** Job and CronJob manifests, three drills written up in `docs/lab/debug-log.md` (start this file today).
**Interview check:** Job vs CronJob vs Deployment? What does exit code 137 mean? Why `concurrencyPolicy: Forbid` for an ingest?

---

### L9 (Tue 1 Dec): dbt Job, Streamlit Deployment, and the debugging drill

**Goal:** a multi-component app on Kubernetes and the confidence to diagnose it when it breaks.

**1. dbt as a Job**, `k8s/base/32-job-dbt-debug.yaml`: copy the L8 Job, set
`command: ["dbt"]` and `args: ["debug", "--project-dir", "dbt"]`, add a `/tmp` emptyDir and
`env: [{name: DBT_LOG_PATH, value: /tmp/dbt-logs}, {name: DBT_TARGET_PATH, value: /tmp/dbt-target}]`
(dbt writes logs and artifacts, and the root filesystem is read-only). Run it and read the logs.
Once Phase 2 models exist, switch the args to `["build", "--project-dir", "dbt"]`.

**2. Streamlit Deployment and Service**, `k8s/base/40-streamlit.yaml`.

You are **not** writing a new dashboard. `dashboards/streamlit_app.py` (L5) is the source code, and it is already baked into the
`capmkt` image. In L5 you ran that image under Docker Compose; here you run the **same image** a second way, as a Kubernetes Deployment
inside the kind cluster. The manifest only says which image to run, which command to start, which ports and probes to use,
and where the database settings come from. Two things to keep in mind:

- **Two separate copies run side by side:** the compose one (`localhost:8501`, compose Postgres) and the Kubernetes one (its own
  Postgres StatefulSet in the `capmkt` namespace). They do not share data, so the Kubernetes dashboard stays empty until you run the
  `load-sample` Job there (L8). Use a different local port for it (8502 below), or stop the compose one with `docker compose stop streamlit`.
- **The image must be in the cluster:** `kind load docker-image capmkt:0.1.0 --name capmkt` (L8). Rebuild, bump the tag and reload
  whenever `streamlit_app.py` changes, because the cluster runs the image, not your working folder.

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: streamlit
  namespace: capmkt
spec:
  replicas: 1
  selector:
    matchLabels: {app: streamlit}
  template:
    metadata:
      labels: {app: streamlit}
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
      containers:
        - name: streamlit
          image: capmkt:0.1.0
          imagePullPolicy: IfNotPresent
          command: ["streamlit"]
          args: ["run", "dashboards/streamlit_app.py", "--server.port=8501", "--server.address=0.0.0.0", "--server.headless=true"]
          ports:
            - {name: http, containerPort: 8501}
          envFrom:
            - configMapRef: {name: capmkt-config}
            - secretRef: {name: capmkt-db}
          readinessProbe:
            httpGet: {path: /_stcore/health, port: http}
            initialDelaySeconds: 5
            periodSeconds: 5
          livenessProbe:
            httpGet: {path: /_stcore/health, port: http}
            initialDelaySeconds: 20
            periodSeconds: 10
          resources:
            requests: {cpu: 100m, memory: 256Mi}
            limits: {memory: 512Mi}
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
---
apiVersion: v1
kind: Service
metadata:
  name: streamlit
  namespace: capmkt
spec:
  selector: {app: streamlit}
  ports:
    - {name: http, port: 80, targetPort: http}
```

```bash
kubectl apply -f k8s/base/40-streamlit.yaml
kubectl -n capmkt port-forward svc/streamlit 8502:80       # http://localhost:8502 (8501 stays with the compose copy)
```

(Streamlit writes small files under the home directory. If it complains about a read-only
filesystem, leave `readOnlyRootFilesystem` off for this Deployment and note why.)

**3. The debugging drill (the most valuable 90 minutes of the lab).** Inject each fault, then
diagnose it **before** looking at the table's last column. For each, record in
`docs/lab/debug-log.md`: symptom, commands you ran, root cause, fix.

| # | Inject | What you should see | Where to look |
| - | ------ | ------------------- | ------------- |
| 1 | `kubectl -n capmkt set image deploy/streamlit streamlit=capmkt:9.9.9` | `ImagePullBackOff` | `describe pod` Events |
| 2 | Patch the Deployment so `secretRef.name` is `missing-secret` | `CreateContainerConfigError` | `describe pod` Events |
| 3 | `kubectl -n capmkt patch cm capmkt-config --type merge -p '{"data":{"PGHOST":"postgress"}}'` then `rollout restart` | App errors on DNS lookup | `kubectl logs`, `kubectl exec ... getent hosts postgress` |
| 4 | Change the readiness probe port to 9999 | Pod `Running` but `0/1` Ready, Service has no endpoints | `kubectl get endpoints streamlit`, `describe pod` |
| 5 | Set `requests.cpu: "64"` | Pod stays `Pending` | `describe pod`: `Insufficient cpu` |
| 6 | `kubectl -n capmkt scale sts postgres --replicas=0` | Dashboard errors, healthy-looking pods | `kubectl logs`, `get sts`, ordering of dependencies |

Always start with: `kubectl get pods`, `kubectl describe pod`, `kubectl logs --previous`,
`kubectl get events --sort-by=.lastTimestamp`, `kubectl get endpoints`. Restore each fault with
`kubectl apply -f` of the original manifest before starting the next.

**Stretch:** install `ingress-nginx` in kind (needs `extraPortMappings` in the kind config) and
expose Streamlit through an Ingress instead of port-forward.

**Deliverable:** dbt Job, Streamlit manifests, six fault write-ups in `docs/lab/debug-log.md`.
**Interview check:** A pod is `Running` but gets no traffic. Walk me through diagnosing it. What is the difference between a Service and an Endpoint?

---

### L10 (Wed 2 Dec): Helm chart and wrap-up

**Goal:** package it, deploy it from nothing, and be able to explain all of it.

**1. Chart skeleton** under `charts/capmkt/`:

`Chart.yaml`:

```yaml
apiVersion: v2
name: capmkt
description: Capital markets data platform
type: application
version: 0.1.0
appVersion: "0.1.0"
```

`values.yaml`:

```yaml
image:
  repository: capmkt
  tag: "0.1.0"
  pullPolicy: IfNotPresent

existingSecret: capmkt-db     # created out of band, never in values or git

config:
  PGHOST: postgres
  PGPORT: "5432"

postgres:
  enabled: true
  storage: 2Gi

ingest:
  enabled: true
  schedule: "30 19 * * 1-5"
  timeZone: Asia/Kolkata
  args: ["load-sample"]
  resources:
    requests: {cpu: 100m, memory: 128Mi}
    limits: {memory: 256Mi}

streamlit:
  enabled: true
  replicas: 1
```

`templates/cronjob-ingest.yaml` (one worked example):

```yaml
{{- if .Values.ingest.enabled }}
apiVersion: batch/v1
kind: CronJob
metadata:
  name: {{ .Release.Name }}-ingest
  namespace: {{ .Release.Namespace }}
spec:
  schedule: {{ .Values.ingest.schedule | quote }}
  timeZone: {{ .Values.ingest.timeZone | quote }}
  concurrencyPolicy: Forbid
  jobTemplate:
    spec:
      backoffLimit: 2
      activeDeadlineSeconds: 900
      template:
        spec:
          restartPolicy: Never
          securityContext:
            runAsNonRoot: true
            runAsUser: 10001
          containers:
            - name: ingest
              image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
              imagePullPolicy: {{ .Values.image.pullPolicy }}
              args: {{ toJson .Values.ingest.args }}
              envFrom:
                - configMapRef:
                    name: {{ .Release.Name }}-config
                - secretRef:
                    name: {{ .Values.existingSecret }}
              resources:
                {{- toYaml .Values.ingest.resources | nindent 16 }}
{{- end }}
```

**Yes: create three more template files, in the chart folder, not under `k8s/`.** The chart lives at the repo root, and its files go here:

```
charts/capmkt/
├── Chart.yaml
├── values.yaml
└── templates/
    ├── cronjob-ingest.yaml     # shown above
    ├── configmap.yaml          # new
    ├── postgres.yaml           # new
    └── streamlit.yaml          # new
```

`k8s/base/` stays as it is: it is the "raw manifests" version you built in L7 to L9. The chart is the **same
resources written as templates**, so one `helm install` replaces many `kubectl apply` commands and values such as the image tag, schedule and storage size
become settings. Copy a raw manifest, then replace the hard-coded values with `{{ .Values... }}`. To save you the typing, here are the three files.

`templates/configmap.yaml` (turns `config:` in `values.yaml` into environment variables; the name must match what the CronJob references):

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ .Release.Name }}-config
  namespace: {{ .Release.Namespace }}
data:
  {{- range $key, $value := .Values.config }}
  {{ $key }}: {{ $value | quote }}
  {{- end }}
```

`templates/postgres.yaml` (the Service is deliberately named `postgres`, not prefixed with the release name, so `PGHOST: postgres` still resolves):

```yaml
{{- if .Values.postgres.enabled }}
apiVersion: v1
kind: Service
metadata:
  name: postgres-headless
  namespace: {{ .Release.Namespace }}
spec:
  clusterIP: None
  selector:
    app: postgres
  ports:
    - name: pg
      port: 5432
---
apiVersion: v1
kind: Service
metadata:
  name: postgres
  namespace: {{ .Release.Namespace }}
spec:
  selector:
    app: postgres
  ports:
    - name: pg
      port: 5432
      targetPort: pg
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: postgres
  namespace: {{ .Release.Namespace }}
spec:
  serviceName: postgres-headless
  replicas: 1
  selector:
    matchLabels:
      app: postgres
  template:
    metadata:
      labels:
        app: postgres
    spec:
      containers:
        - name: postgres
          image: postgres:16
          ports:
            - name: pg
              containerPort: 5432
          env:
            - name: POSTGRES_USER
              valueFrom:
                secretKeyRef:
                  name: {{ .Values.existingSecret }}
                  key: PGUSER
            - name: POSTGRES_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: {{ .Values.existingSecret }}
                  key: PGPASSWORD
            - name: POSTGRES_DB
              valueFrom:
                secretKeyRef:
                  name: {{ .Values.existingSecret }}
                  key: PGDATABASE
            - name: PGDATA
              value: /var/lib/postgresql/data/pgdata
          readinessProbe:
            exec:
              command: ["sh", "-c", "pg_isready -U $POSTGRES_USER -d $POSTGRES_DB"]
            initialDelaySeconds: 5
            periodSeconds: 5
          livenessProbe:
            exec:
              command: ["sh", "-c", "pg_isready -U $POSTGRES_USER -d $POSTGRES_DB"]
            initialDelaySeconds: 30
            periodSeconds: 10
          resources:
            requests:
              cpu: 100m
              memory: 256Mi
            limits:
              memory: 512Mi
          volumeMounts:
            - name: data
              mountPath: /var/lib/postgresql/data
            - name: initdb
              mountPath: /docker-entrypoint-initdb.d
              readOnly: true
      volumes:
        - name: initdb
          configMap:
            name: postgres-initdb
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: {{ .Values.postgres.storage }}
{{- end }}
```

`templates/streamlit.yaml`:

```yaml
{{- if .Values.streamlit.enabled }}
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .Release.Name }}-streamlit
  namespace: {{ .Release.Namespace }}
spec:
  replicas: {{ .Values.streamlit.replicas }}
  selector:
    matchLabels:
      app: streamlit
  template:
    metadata:
      labels:
        app: streamlit
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
      containers:
        - name: streamlit
          image: "{{ .Values.image.repository }}:{{ .Values.image.tag }}"
          imagePullPolicy: {{ .Values.image.pullPolicy }}
          command: ["streamlit"]
          args: ["run", "dashboards/streamlit_app.py", "--server.port=8501", "--server.address=0.0.0.0", "--server.headless=true"]
          ports:
            - name: http
              containerPort: 8501
          envFrom:
            - configMapRef:
                name: {{ .Release.Name }}-config
            - secretRef:
                name: {{ .Values.existingSecret }}
          readinessProbe:
            httpGet:
              path: /_stcore/health
              port: http
            initialDelaySeconds: 5
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /_stcore/health
              port: http
            initialDelaySeconds: 20
            periodSeconds: 10
          resources:
            requests:
              cpu: 100m
              memory: 256Mi
            limits:
              memory: 512Mi
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop: ["ALL"]
---
apiVersion: v1
kind: Service
metadata:
  name: {{ .Release.Name }}-streamlit
  namespace: {{ .Release.Namespace }}
spec:
  selector:
    app: streamlit
  ports:
    - name: http
      port: 80
      targetPort: http
{{- end }}
```

The **Secret** (`capmkt-db`) and the **init ConfigMap** (`postgres-initdb`) are deliberately *not* chart templates: the Secret must never be stored in
git or in `values.yaml`, and the DDL ConfigMap is generated from the files in `docker/initdb/`. Create both exactly as in L7 before `helm install`. Check the chart with
`helm lint charts/capmkt` and `helm template capmkt charts/capmkt -n capmkt | less`.

**2. Deploy from scratch and exercise the lifecycle:**

```bash
helm lint charts/capmkt
helm template capmkt charts/capmkt -n capmkt | kubectl apply --dry-run=client -f -
kubectl delete namespace capmkt                    # remove the raw-manifest version (this deletes the Secret and ConfigMap too!)
kubectl create namespace capmkt

# Recreate the two objects that live OUTSIDE the chart. Skipping this leaves pods stuck (see Appendix B).
cd /home/alsriva/projects/capmkt_data_platform
set -a; source <(sed 's/\r$//' .env); set +a
kubectl -n capmkt create secret generic capmkt-db \
  --from-literal=PGUSER="$PGUSER" --from-literal=PGPASSWORD="$PGPASSWORD" --from-literal=PGDATABASE="$PGDATABASE" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n capmkt create configmap postgres-initdb --from-file=docker/initdb/ \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n capmkt get secret capmkt-db configmap/postgres-initdb      # both must exist before the next line

helm install capmkt charts/capmkt -n capmkt
helm list -n capmkt
docker build -t capmkt:0.1.1 . && kind load docker-image capmkt:0.1.1 --name capmkt
helm upgrade capmkt charts/capmkt -n capmkt --set image.tag=0.1.1
helm history capmkt -n capmkt
helm rollback capmkt 1 -n capmkt
```

Add `values-dev.yaml` that lowers resource requests and sets a different schedule, and deploy with `-f values-dev.yaml`.
Add `helm-up` and `helm-down` targets to the Makefile.

**3. Wrap-up (45 min):**
- Tick the Phase 1 boxes in the README and fill in the progress tracker.
- Add `docs/architecture.md` with the local architecture diagram and a paragraph on each design choice.
- Rehearse Appendix C aloud, once.
- Tag `v0.2.0`.
- Optional: send a short progress update to the recruiter with the repo link, once the README quick start
  works from a clean clone (test it on a fresh WSL distro or a second machine if you can).

**Deliverable:** `charts/capmkt/`, tag `v0.2.0`, updated README and architecture doc.
**Interview check:** Why Helm over raw manifests? What do `helm template` and `helm upgrade --install` do? How would you manage secrets in a real cluster (external secrets, sealed secrets, cloud secret managers)?

---

## Lab completion checklist

You are done when you can do each of these without notes:

- [ ] Explain image, container, layer, volume, network, and why the Dockerfile is ordered the way it is
- [ ] Show that your image is non-root, small, and free of secrets, and explain the scan results
- [ ] Bring up the stack with compose from a clean clone
- [ ] Draw the Kubernetes control plane and trace what happens on `kubectl apply`
- [ ] Explain StatefulSet, PVC, Service, ConfigMap, Secret, probes, requests and limits
- [ ] Diagnose `ImagePullBackOff`, `CrashLoopBackOff`, `CreateContainerConfigError`, `Pending`, and a not-ready pod
- [ ] Explain CronJob fields and why the ingest uses `concurrencyPolicy: Forbid`
- [ ] Deploy, upgrade and roll back with Helm
- [ ] State honestly what is local-only here and what AWS adds in Phase 3 (managed control plane, IAM, ECR, real storage classes, ingress and load balancers)

---

## Appendix A: Cheat sheet

**Docker:**

```bash
docker ps -a | docker logs -f <c> | docker exec -it <c> sh | docker inspect <c>
docker compose up -d | down | down -v | ps | logs -f <svc> | run --rm <svc> <args>
docker build -t name:tag . | docker history name:tag | docker system prune
```

**kubectl debugging flow:**

```bash
kubectl get pods -o wide
kubectl describe pod <p>                        # Events at the bottom explain most failures
kubectl logs <p> [--previous] [-c <container>]
kubectl get events --sort-by=.lastTimestamp
kubectl get endpoints <svc>                     # empty means selector or readiness problem
kubectl exec -it <p> -- sh
kubectl rollout status|history|undo deployment/<d>
kubectl get <obj> -o yaml | kubectl explain <path>
```

**Common states:** `Pending` = cannot be scheduled (resources, PVC). `ImagePullBackOff` = bad image
name, tag or registry access. `CrashLoopBackOff` = container starts then exits (read previous logs).
`CreateContainerConfigError` = missing Secret or ConfigMap key. `OOMKilled` = hit memory limit.
Running but not Ready = failing readiness probe.

---

## Appendix B: Troubleshooting

| Symptom | Likely cause and fix |
| ------- | -------------------- |
| `port is already allocated` on 5432 | Native Postgres still running in WSL: `sudo systemctl disable --now postgresql` |
| `permission denied` on `/var/run/docker.sock` | Not in the docker group: `sudo usermod -aG docker $USER`, then `newgrp docker` or re-login |
| Init SQL changes ignored | Volume already initialised: `make db-reset` (compose) or recreate the PVC (Kubernetes) |
| `healthcheck` cannot connect from a container | `PGHOST` is `localhost` instead of the service name |
| kind pod stuck in `ErrImageNeverPull` or `ImagePullBackOff` | Image not loaded: `kind load docker-image <tag> --name capmkt`; avoid `:latest` |
| WSL feels slow or runs out of memory | Raise `memory` in `.wslconfig`, `wsl --shutdown`; delete unused images with `docker system prune` |
| `dbt` fails writing logs in a pod | Read-only root filesystem: point `DBT_LOG_PATH` and `DBT_TARGET_PATH` at an emptyDir |
| `airflow db migrate`: `server closed the connection unexpectedly` on port 5433 or 5432 | Airflow's URL port differs from the published Docker port, or another process owns the port: use the 4-step diagnosis in L0.8 and keep `PG_HOST_PORT` as the single source of truth |
| `airflow db migrate`: `No module named 'asyncpg'` | Airflow installed without the Postgres extra: `uv pip install "apache-airflow[postgres]==<version>" --constraint <constraints URL>` (see L0.8) |
| `Permission denied` or `FileNotFoundError` for `/app/data` or `/app/data/landing` when ingesting in a container | The image runs as UID 10001 and `/app` is owned by root, and `data/` is not copied (`.dockerignore`). Add `RUN mkdir -p /app/data/landing && chown -R 10001:10001 /app/data` before `USER 10001` in the Dockerfile and rebuild (L3) |
| `CERTIFICATE_VERIFY_FAILED ... self-signed certificate` for a public site, **only inside pods** (Docker and the WSL host work) | Pods use `ndots:5`, so `site.example.com` is first tried as `site.example.com.<search-domain>`. If your network adds a search domain (see `search ...` in the pod's `/etc/resolv.conf`) with a wildcard DNS record, the lookup is answered by the wrong host, which serves its own certificate. Compare `getaddrinfo('host')` with `getaddrinfo('host.')` in a pod. Fix: `dnsConfig: options: [{name: ndots, value: "1"}]` on the pod (chart value `dns.ndots: "1"`, Airflow `dns_config=`). Do not disable certificate verification, and do not add a root CA to work around it |
| `dbt build` fails **only in a pod** with a bare `Encountered an error: list index out of range` right after `Found N models...` | Not reproducible on the host. Passing `DBT_SEND_ANONYMOUS_USAGE_STATS=False` and `HOME=/tmp` made it go away (dbt's usage tracking makes outbound calls, and a non-root user has no home directory). Set both in the image/chart/DAG, and use `dbt --debug` to see the real traceback of any dbt error |
| `kubectl` errors mention `localhost:8080` (`i/o timeout` or `connection refused`) | kubectl found no usable cluster in its kubeconfig and fell back to its built-in default. Typical causes: the kind containers are stopped after a WSL or Docker restart (`docker start $(docker ps -a --filter name=capmkt- -q)`), the cluster was deleted (`make kind-up`), or the kubeconfig lost the entry (`kind export kubeconfig --name capmkt`). Check `kubectl config get-contexts` and `kind get clusters` |
| Pods stuck for hours: `postgres-0` in `ContainerCreating`, app pod in `CreateContainerConfigError` | A Secret or ConfigMap they reference does not exist (typically after `kubectl delete namespace capmkt`, which removes them). `kubectl -n capmkt describe pod <pod>` shows `secret "capmkt-db" not found` or `configmap "postgres-initdb" not found` in Events. Recreate both (L10 deploy block), then `kubectl -n capmkt delete pod postgres-0` and `kubectl -n capmkt rollout restart deployment/capmkt-streamlit` |
| Helm `invalid ownership metadata` on install | A resource with the same name exists from raw manifests: delete the namespace first |

---

## Appendix C: Interview questions to rehearse

**Docker**
1. Image vs container? What is a layer and how does caching work?
2. Why multi-stage builds? Why a non-root numeric user?
3. How do two containers on one host communicate? What does `-p` do?
4. `CMD` vs `ENTRYPOINT`, and how do Kubernetes `command` and `args` relate to them?
5. How do you keep secrets out of images?

**Kubernetes**
6. What happens when you run `kubectl apply -f deployment.yaml`?
7. Deployment vs StatefulSet vs Job vs CronJob: when do you use each?
8. Readiness vs liveness probes. What goes wrong if a liveness probe is too aggressive?
9. Requests vs limits. What happens at the memory limit? At the CPU limit?
10. A pod is `CrashLoopBackOff`. Walk me through what you do.
11. A pod is `Running` but the Service returns errors. What do you check?
12. How does a pod find the database? What is a Service, and what is a headless Service?
13. How would you run a nightly ingest reliably? (CronJob fields, idempotent loads, alerting on failure)
14. ConfigMap vs Secret. Are Secrets encrypted? What would you use in production?
15. Helm vs Kustomize vs raw manifests?

**Be ready to say honestly:** "I ran this on kind and compose, with my own project. The AWS side
(ECS or EKS, IAM, ECR) is the next phase, and I know the differences are managed control plane,
IAM-based access, cloud storage classes and load balancers."

---

## Appendix D: Optional experiment: OpenVINO on the Intel UHD 620 (time-box: 2 hours, after L10)

**Read this first.** This is a side-quest, not part of the data-ops skill set the interview feedback asked for (Docker, Kubernetes, AWS,
Snowflake). Do it only after L10, and stop at the gate below if it does not work. Reasons to be realistic:

- **The UHD 620 is an older integrated GPU (Intel Gen9.5).** GPU access inside WSL2 goes through the `/dev/dxg` device, and Intel's compute drivers
  mainly target newer graphics (Arc, Xe, recent Core generations) there. As far as I know, Gen9 support in WSL2 is not guaranteed and
  Intel's current compute runtime has moved older generations to a legacy branch. I cannot test your machine, so treat support as unknown until
  the gate passes.
- **Gains would be small anyway.** The pipeline you are building is I/O and SQL bound. An 8th-gen laptop CPU runs OpenVINO well on its own.
- **A kind cluster cannot use it.** Kubernetes GPU scheduling needs a device plugin and a real device node; kind nodes are containers inside
  WSL2, and the Intel plugin expects `/dev/dri` while WSL2 exposes `/dev/dxg`.

### D.1 Feasibility gate (15 minutes). If it fails, stop.

```bash
ls -l /dev/dxg                              # must exist (GPU paravirtualisation is on)
ls /usr/lib/wsl/lib | head                  # WSL GPU user-space libraries
sudo apt install -y clinfo && clinfo -l     # any OpenCL platform with an Intel device?

uv venv /tmp/ov --python 3.11 && source /tmp/ov/bin/activate
uv pip install openvino
python -c "from openvino import Core; print(Core().available_devices)"
deactivate
```

| Result | Meaning |
| ------ | ------- |
| `['CPU']` only | The GPU plugin cannot see your iGPU in WSL2. **Stop.** Use the CPU device, which is fully supported and fine for this project |
| `['CPU', 'GPU']` | Continue to D.2 |

Keep your Windows Intel graphics driver up to date before concluding it does not work, then rerun the gate once.

### D.2 If the gate passes: run it in plain Docker (not kind)

The container needs three things: the Intel OpenCL runtime installed inside it, the WSL GPU device `/dev/dxg`, and the WSL GPU
libraries from `/usr/lib/wsl`. This image is **separate from the pipeline image**, so it may use a different Python version.

**Step 0: record what works on the host** (so the container can match it):

```bash
ls -l /dev/dxg /dev/dri 2>&1 | head                        # /dev/dxg must exist
ls /usr/lib/wsl/lib | head                                 # WSL GPU libraries
dpkg -l | grep -i -E 'intel-opencl|libigc|intel-igc|libigdgmm|level-zero|ocl-icd' | awk '{print $2, $3}'
cat /etc/OpenCL/vendors/*.icd                              # which OpenCL driver is registered
```

Save the package list in `docs/lab/openvino.md`. If the container later shows no GPU, these versions and their source (Ubuntu archive or Intel's apt repository) are what
to match.

**Step 1: create the files.**

`scripts/ov_bench.py` (builds a small model in memory, so nothing needs to be downloaded):

```python
"""Compare OpenVINO CPU vs GPU on a small MLP built in memory."""

import os
import time

import numpy as np
import openvino as ov

try:
    from openvino import opset13 as ops
except ImportError:  # older OpenVINO releases
    from openvino.runtime import opset13 as ops

BATCH, WIDTH, LAYERS, ITERS = 64, 1024, 4, 100


def build_model() -> ov.Model:
    rng = np.random.default_rng(0)
    x = ops.parameter([BATCH, WIDTH], dtype=np.float32, name="x")
    y = x
    for _ in range(LAYERS):
        w = ops.constant(
            (rng.standard_normal((WIDTH, WIDTH)) * 0.03).astype(np.float32)
        )
        y = ops.relu(ops.matmul(y, w, False, False))
    return ov.Model([y], [x], "mlp")


def bench(core: ov.Core, model: ov.Model, device: str, data: np.ndarray):
    t0 = time.perf_counter()
    compiled = core.compile_model(model, device, {"PERFORMANCE_HINT": "LATENCY"})
    compile_s = time.perf_counter() - t0
    req = compiled.create_infer_request()
    for _ in range(10):  # warm-up
        req.infer(data)
    times = []
    for _ in range(ITERS):
        t = time.perf_counter()
        req.infer(data)
        times.append((time.perf_counter() - t) * 1000)
    out = req.get_output_tensor(0).data.copy()
    return compile_s, float(np.median(times)), float(np.percentile(times, 95)), out


def main() -> None:
    core = ov.Core()
    cache = os.environ.get("OV_CACHE_DIR")
    if cache:
        core.set_property(
            {"CACHE_DIR": cache}
        )  # GPU kernels compile once, then load from cache
    print("OpenVINO", ov.get_version())
    print("devices:", core.available_devices)
    model = build_model()
    data = np.random.default_rng(1).standard_normal((BATCH, WIDTH)).astype(np.float32)
    results = {}
    for device in ("CPU", "GPU"):
        if device not in core.available_devices:
            print(f"{device}: not available")
            continue
        name = core.get_property(device, "FULL_DEVICE_NAME")
        compile_s, p50, p95, out = bench(core, model, device, data)
        results[device] = out
        print(
            f"{device:3} | {name} | compile {compile_s:6.2f}s | p50 {p50:7.2f} ms | p95 {p95:7.2f} ms"
        )
    if len(results) == 2:
        diff = float(
            np.max(np.abs(results["CPU"] - results["GPU"]))
            / (np.max(np.abs(results["CPU"])) + 1e-9)
        )
        print(
            f"max relative difference CPU vs GPU: {diff:.4f} (GPU may compute in FP16, so a few 1e-3 to 1e-2 is normal)"
        )


if __name__ == "__main__":
    main()
```

`docker/openvino/Dockerfile`:

```dockerfile
# syntax=docker/dockerfile:1
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates python3 python3-venv clinfo ocl-icd-libopencl1 intel-opencl-icd \
 && rm -rf /var/lib/apt/lists/*

RUN python3 -m venv /opt/venv && /opt/venv/bin/pip install --no-cache-dir openvino numpy

# WSL exposes the GPU user-space libraries here; they are mounted at run time, not baked in
ENV PATH="/opt/venv/bin:$PATH" \
    LD_LIBRARY_PATH="/usr/lib/wsl/lib" \
    PYTHONUNBUFFERED=1
WORKDIR /app
COPY scripts/ov_bench.py /app/ov_bench.py
CMD ["python", "ov_bench.py"]
```

**Step 2: build** (from the repo root, so the build context contains `scripts/`):

```bash
docker build -f docker/openvino/Dockerfile -t capmkt-openvino:dev .
docker images capmkt-openvino
```

**Step 3: test in four steps.** Each step proves one more layer; stop at the first failure and use the table below.

```bash
RUN="docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl capmkt-openvino:dev"

$RUN ls -l /dev/dxg                                  # 1. the device is visible inside the container
$RUN clinfo -l                                       # 2. OpenCL sees "Intel(R) Graphics [0x3ea0]"
$RUN python -c "from openvino import Core; print(Core().available_devices)"    # 3. ['CPU', 'GPU']
$RUN                                                 # 4. the benchmark (default command)
```

The first GPU run can take a while, because OpenVINO compiles GPU kernels. To make later runs fast, keep a cache in a volume:

```bash
docker volume create ov-cache
docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl -v ov-cache:/cache -e OV_CACHE_DIR=/cache capmkt-openvino:dev
```

Expect output like `CPU | Intel(R) Core(TM) ... | compile ... | p50 ... ms` and the same for `GPU | Intel(R) UHD Graphics ...`. Do not
assume the GPU wins: for small models on a UHD 620 the CPU is often as fast or faster. Record whichever you measure.

| Symptom in the container | Cause and fix |
| ------------------------ | ------------- |
| Step 1: `No such file or directory` | The `--device /dev/dxg` flag is missing, or `/dev/dxg` is absent on the host (update WSL: `wsl --update`, then `wsl --shutdown`) |
| Step 2: `clinfo` lists no platforms | The Intel OpenCL runtime inside the image does not match what works on the host. Compare `dpkg -l` output from Step 0 with `docker run --rm capmkt-openvino:dev dpkg -l \| grep -i intel`, and install the same package source and versions in the Dockerfile |
| Step 2 works, step 3 shows only `['CPU']` | `LD_LIBRARY_PATH` or the `/usr/lib/wsl` mount is missing: confirm both are in the command. Try `-e OCL_ICD_VENDORS=/etc/OpenCL/vendors` |
| Permission errors opening `/dev/dxg` | Check `ls -l /dev/dxg` on the host. As a test only, add `--privileged` to confirm it is a permissions issue, then remove it |
| Benchmark crashes or hangs on first GPU run | Kernel compilation is slow, not stuck: wait a few minutes once, then use the cache volume. If it still fails, rerun with only `CPU` to confirm the rest works |
| GPU result differs from CPU by more than about `0.05` | Check the difference is not in the first iteration only; the GPU runs in lower precision by default, so small differences are normal, large ones are not |

**Step 4: add shortcuts and record results.**

Makefile (TAB-indented):

```make
ov-build:
	docker build -f docker/openvino/Dockerfile -t capmkt-openvino:dev .

ov-run:
	docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl -v ov-cache:/cache -e OV_CACHE_DIR=/cache capmkt-openvino:dev
```

The same thing as an optional compose service, in the `services:` section (and `ov-cache: {}` under the top-level `volumes:`), so it never starts with the main stack:

```yaml
  openvino:
    image: capmkt-openvino:dev
    profiles: ["gpu"]
    devices:
      - /dev/dxg:/dev/dxg
    volumes:
      - /usr/lib/wsl:/usr/lib/wsl:ro
      - ov-cache:/cache
    environment:
      OV_CACHE_DIR: /cache
```

Run it with `docker compose --profile gpu run --rm openvino`. Then write `docs/lab/openvino.md` with: the Step 0 package list, the output of Step 3,
the benchmark table (CPU vs GPU: compile time, p50, p95, relative difference), and two sentences on what you conclude. A measured result,
including "the CPU was faster", is more credible in an interview than a claim that the GPU is better.

### D.3 What is worth showing in a data-ops portfolio

- **CPU inference as a Kubernetes batch job.** Package a small OpenVINO model (for example sentiment or embeddings over corporate-announcement text)
  as an image, and run it as a Job or CronJob in your kind cluster exactly like the ingest job. It demonstrates containerised ML batch work without any GPU dependency.
- **The GPU request as a documented design note.** On a real cluster, a pod asks for a GPU through a device-plugin resource
  (for example `gpu.intel.com/i915: 1` with the Intel GPU device plugin, or `nvidia.com/gpu: 1` with NVIDIA's). Write that as a short section in
  `docs/architecture.md` and say plainly that you did not run it on kind, which is the honest and interview-safe way to present it.
## Appendix E: Install headlamp for managing deployment from web gui

### create ./headlamp.yaml with capmkt and Hardcoded Integer Port 30080

Create `./headlamp.yaml` with this exact YAML (make sure capmkt exists first via kubectl create namespace capmkt --dry-run=client -o yaml | kubectl apply -f -):
```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: headlamp-admin
  namespace: capmkt
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: headlamp-admin
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: headlamp-admin
    namespace: capmkt
---
apiVersion: v1
kind: Service
metadata:
  name: headlamp
  namespace: capmkt
  labels:
    k8s-app: headlamp
spec:
  type: NodePort
  ports:
    - port: 80
      targetPort: 4466
      nodePort: 30080
  selector:
    k8s-app: headlamp
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: headlamp
  namespace: capmkt
  labels:
    k8s-app: headlamp
spec:
  replicas: 1
  selector:
    matchLabels:
      k8s-app: headlamp
  template:
    metadata:
      labels:
        k8s-app: headlamp
    spec:
      serviceAccountName: headlamp-admin
      containers:
        - name: headlamp
          image: ghcr.io/headlamp-k8s/headlamp:latest
          args:
            - "-in-cluster"
            - "-plugins-dir=/headlamp/plugins"
          ports:
            - containerPort: 4466
          livenessProbe:
            httpGet:
              path: /
              port: 4466
            initialDelaySeconds: 30
            timeoutSeconds: 30
          readinessProbe:
            httpGet:
              path: /
              port: 4466
            initialDelaySeconds: 30
            timeoutSeconds: 30
```

### Update Makefile

Point `HEADLAMP_NS` to capmkt and update headlamp-url to use port 30080 (instead of :80):
```makefile
HEADLAMP_NS ?= capmkt
HEADLAMP_PORT ?= 30080
HEADLAMP_MANIFEST ?= ./headlamp.yaml

.PHONY: headlamp-install headlamp-url headlamp-token headlamp-stop headlamp-start headlamp-delete

## Deploy Headlamp into capmkt namespace and expose via NodePort
headlamp-install:
	kubectl create namespace $(HEADLAMP_NS) --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f $(HEADLAMP_MANIFEST)
	kubectl rollout status deployment/headlamp -n $(HEADLAMP_NS)
	@$(MAKE) headlamp-url
	@$(MAKE) headlamp-token

## Print the persistent Headlamp access URL
headlamp-url:
	@echo "Headlamp URL: http://$$(hostname -I | awk '{print $$1}'):$(HEADLAMP_PORT)"

## Generate a login token
headlamp-token:
	@echo "Headlamp Login Token:"
	@kubectl create token headlamp-admin -n $(HEADLAMP_NS)

## Pause Headlamp (stops the pod, keeps config & NodePort)
headlamp-stop:
	kubectl scale deployment headlamp -n $(HEADLAMP_NS) --replicas=0

## Resume paused Headlamp pod
headlamp-start:
	kubectl scale deployment headlamp -n $(HEADLAMP_NS) --replicas=1
	kubectl rollout status deployment/headlamp -n $(HEADLAMP_NS)
	@$(MAKE) headlamp-url

## Completely remove Headlamp and RBAC resources
headlamp-delete:
	kubectl delete -f $(HEADLAMP_MANIFEST) --ignore-not-found
```

Summary of Ports

- Container port: 4466 (internal to the pod)
- Service ClusterIP port: 80 (forwards to 4466)
- NodePort (persistent browser port): 30080 (forwards to 80 -> 4466)
Once make headlamp-install completes, open http://<WSL-IP>:30080 directly in your Windows browser—no kubectl port-forward needed.
If you want to restrict Headlamp so it only has permissions inside capmkt (instead of full cluster-admin across all namespaces), let me know and I can swap the ClusterRoleBinding for a namespace-scoped RoleBinding.

How to Clean Up kube-system and Move Everything to capmkt


### Clean up the old resources in kube-system

Remove both the leftover my-headlamp release and the partial headlamp resources from kube-system:
```bash
helm uninstall my-headlamp -n kube-system 2>/dev/null || true
kubectl delete deployment headlamp -n kube-system --ignore-not-found
kubectl delete svc headlamp my-headlamp -n kube-system --ignore-not-found
kubectl delete serviceaccount headlamp-admin -n kube-system --ignore-not-found
kubectl delete clusterrolebinding headlamp-admin --ignore-not-found
```
