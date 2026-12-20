#!/usr/bin/env bash
# Collect evidence of the project's real state into ONE text file you can review and share.
#
#   bash scripts/status_snapshot.sh                 # writes /tmp/capmkt_status_<date>_<time>.txt
#   bash scripts/status_snapshot.sh /tmp/mine.txt   # choose the output path
#
# Read-only: it never changes the repo, cluster, Airflow or databases. It does NOT print .env, kubeconfig,
# Kubernetes Secret contents, or tokens, and the whole report is passed through a redaction filter
# (passwords, secrets, tokens, JWTs, passwords inside connection URLs). Skim the file before you share it.
#
# Run from the repo root, ideally with Docker, the kind cluster and (optionally) Airflow running.

set -u

if [[ ! -f pyproject.toml ]]; then
  echo "Run this from the repository root (the folder that contains pyproject.toml)." >&2
  exit 1
fi

OUT="${1:-/tmp/capmkt_status_$(date +%Y%m%d_%H%M).txt}"
RAW="$(mktemp)"
SQLFILE="$(mktemp)"
SEDFILE="$(mktemp)"
trap 'rm -f "$RAW" "$SQLFILE" "$SEDFILE"' EXIT

have() { command -v "$1" >/dev/null 2>&1; }
say() { printf '%s\n' "$*" >>"$RAW"; }
section() { printf '\n==================== %s ====================\n' "$*" >>"$RAW"; }

# run "<label>" "<shell command>" [timeout seconds] [max lines]
run() {
  local label=$1 cmd=$2 t=${3:-40} n=${4:-60} out rc lines
  printf '\n--- %s\n$ %s\n' "$label" "$cmd" >>"$RAW"
  out=$(timeout "$t" bash -c "$cmd" 2>&1)
  rc=$?
  lines=$(printf '%s\n' "$out" | wc -l)
  printf '%s\n' "$out" | head -n "$n" >>"$RAW"
  [[ $lines -gt $n ]] && echo "... (truncated, $lines lines)" >>"$RAW"
  [[ $rc -ne 0 ]] && echo "[exit code $rc]" >>"$RAW"
  return 0
}

paths() { local p; for p in "$@"; do if [[ -e $p ]]; then echo "OK   $p"; else echo "NO   $p"; fi; done; }

K="kubectl --request-timeout=15s"

# ------------------------------------------------------------------------------------------ 0. meta
section "0. META"
say "generated: $(date -Is)"
run "operating system" "grep PRETTY_NAME /etc/os-release; uname -r; free -h | head -2"
run "tool versions" "
docker --version 2>&1 | head -1
kind version 2>&1 | head -1
kubectl version --client 2>&1 | head -1
helm version --short 2>&1 | head -1
uv --version 2>&1 | head -1
git --version 2>&1 | head -1
make --version 2>&1 | head -1
python3 --version 2>&1 | head -1
gh --version 2>&1 | head -1"
run "project python and dbt" "uv run python --version; uv run dbt --version 2>&1 | head -6"

# ------------------------------------------------------------------------------------------ 1. git
section "1. GIT"
run "branch, remote (credentials stripped), tags" "
git rev-parse --abbrev-ref HEAD
git remote -v | sed -E 's#(https?://)[^@/]+@#\1***@#' | head -2
git tag --list 'v*' | tr '\n' ' '; echo"
run "last 15 commits" "git log --oneline -15"
run "uncommitted changes" "git status --short | head -40"
run "commits not pushed" "git log --oneline @{upstream}..HEAD 2>&1 | head -20"
run "secret-looking files TRACKED by git (must be empty)" "git ls-files | grep -E '(^|/)(\\.env|values-local\\.yaml)\$|\\.pem\$|\\.key\$|ca-bundle|certs/' | grep -v '\\.env\\.example'"
run "build artifacts and logs TRACKED by git (must be empty; they belong in .gitignore)" "git ls-files | grep -E '^(dbt/(target|logs|dbt_packages)/|logs/|data/)|__pycache__|\\.pyc\$' | head -20"
run "chart files tracked by git (templates must live under charts/capmkt/templates/)" "git ls-files charts"
run "possible hard-coded secrets in tracked files (file:line only, values hidden)" "
git grep -n -I -i -E '(password|secret|token|api[_-]?key)[a-z_]*[ ]*[:=][ ]*[\"'\\'']?[A-Za-z0-9/+_.-]{6,}' -- . ':!*.lock' ':!*.md' ':!.env.example' ':!*.csv' | sed -E 's/([:=][ ]*).*/\\1<hidden>/' | head -20"

# ------------------------------------------------------------------------------------------ 2. files
section "2. REPOSITORY CONTENT BY PHASE (OK = exists, NO = missing)"
{
  echo "-- Phase 1: containers and Kubernetes"
  paths Dockerfile .dockerignore docker-compose.yml Makefile .env.example .gitattributes \
        charts/capmkt/Chart.yaml charts/capmkt/values.yaml k8s/base kind-config.yaml k8s/kind-config.yaml \
        docs/lab docs/lab/debug-log.md docs/architecture.md docs/interview_notes.md .github/workflows
  echo "-- Phase 2: core pipeline"
  paths src/capmkt_data_platform/cli.py src/capmkt_data_platform/dates.py config/datasets.yml \
        dbt/dbt_project.yml dbt/models/staging/stg_bhavcopy_cm.sql dbt/models/marts/core/fct_daily_prices.sql \
        dbt/seeds/meta_columns.csv dbt/seeds/meta_dq_rules.csv scripts/sync_metadata_to_seeds.py tests
  echo "-- Phase 5: orchestration and CI/CD"
  paths airflow/dags/capmkt_daily.py airflow/values.yaml airflow/helm Jenkinsfile \
        scripts/airflow_ctl.sh scripts/portforward.sh
  echo "-- Phase 6: capital-markets depth"
  paths dbt/snapshots/snap_security_master.yml dbt/models/intermediate/int_security_latest.sql \
        dbt/models/marts/monitoring/ingestion_health.sql dbt/models/marts/core/daily_market_summary.sql \
        dbt/models/marts/recon dashboards/streamlit_app.py
} >>"$RAW"
run "dbt model, snapshot, seed and test files" "find dbt/models dbt/snapshots dbt/seeds dbt/tests -type f 2>/dev/null | sort"
run "python modules" "find src scripts dashboards airflow -name '*.py' -o -name '*.sh' 2>/dev/null | sort"
run "Phase 6 keyword search: corporate actions" "grep -rIl -i -E 'corporate.?action|stock.?split|bonus|adjust' dbt src config db_design scripts dashboards 2>/dev/null | grep -v target | head -20"
run "Phase 6 keyword search: reconciliation and simulated trades" "grep -rIl -i -E 'reconcil|recon_|simulat|injected|trade_sim|sim_trade' dbt src config db_design scripts dashboards 2>/dev/null | grep -v target | head -20"
run "README checkboxes" "grep -n -E '^[[:space:]]*- \\[( |x)\\]' README.md | head -80"
run "README progress tracker rows" "grep -n -E '^\\| [0-9]' README.md | head -12"

# ------------------------------------------------------------------------------------------ 3. quality
section "3. CODE QUALITY (pytest, ruff, seeds in sync)"
run "pytest (unit tests only)" "uv run pytest -q -m 'not integration' -x -p no:cacheprovider 2>&1 | tail -8" 240
run "ruff" "uv run ruff check . 2>&1 | tail -4" 60
run "seeds in sync with datasets.yml" "uv run python scripts/sync_metadata_to_seeds.py --check" 60
run "CI workflows" "ls .github/workflows 2>&1; grep -h -E '^name:|^on:|runs-on|uses:' .github/workflows/*.yml 2>/dev/null | head -30"
run "last GitHub Actions runs (needs gh logged in)" "gh run list --limit 5 2>&1" 30

# ------------------------------------------------------------------------------------------ 4. docker
section "4. DOCKER"
run "containers" "docker ps -a --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}' | head -20"
run "capmkt images on this machine" "docker images capmkt --format 'table {{.Repository}}\t{{.Tag}}\t{{.Size}}\t{{.CreatedSince}}'"
run "compose services" "docker compose ps 2>&1 | head -10"
run "volumes" "docker volume ls --format '{{.Name}}' | grep -i -E 'capmkt|pgdata|landing|ov-cache'"

# ------------------------------------------------------------------------------------------ 5. kubernetes
section "5. KUBERNETES"
run "cluster" "kind get clusters; $K config current-context; $K get nodes -o wide | head -6"
run "namespaces" "$K get ns"
run "workloads in capmkt" "$K -n capmkt get deploy,sts,cronjob,job,pod,svc,pvc 2>&1 | head -40"
run "config objects (names only, no secret data)" "$K -n capmkt get cm,secret 2>&1 | head -15"
run "helm releases (all namespaces)" "helm list -A 2>&1"
run "helm values of the capmkt release" "helm get values capmkt -n capmkt 2>&1 | head -30"
run "images loaded into the cluster nodes" "docker exec capmkt-control-plane crictl images 2>&1 | grep -i -E 'capmkt|headlamp|airflow|IMAGE'"
run "recent events" "$K -n capmkt get events --sort-by=.lastTimestamp 2>&1 | tail -12"
run "failed or restarting pods anywhere" "$K get pods -A 2>&1 | grep -v -E 'Running|Completed' | head -12"

# ------------------------------------------------------------------------------------------ 6. airflow
section "6. AIRFLOW (is it on Kubernetes, or a local process?)"
run "airflow inside the cluster?" "$K get pods,deploy -A 2>&1 | grep -i airflow || echo 'no Airflow workloads in the cluster'; helm list -A 2>&1 | grep -i airflow || echo 'no Airflow helm release'"
run "local airflow process" "bash scripts/airflow_ctl.sh status 2>&1"
run "airflow CLI facts" "
source \$HOME/airflow/.venv/bin/activate && source \$HOME/airflow/env.sh
airflow version 2>&1 | tail -1
echo '-- dags'; airflow dags list 2>&1 | grep -i -E 'dag_id|capmkt'
echo '-- import errors'; airflow dags list-import-errors 2>&1 | tail -5
echo '-- tasks of capmkt_daily'; airflow tasks list capmkt_daily 2>&1 | tail -8
echo '-- variable capmkt_image'; airflow variables get capmkt_image 2>&1 | tail -1
echo '-- recent runs'; (airflow dags list-runs capmkt_daily 2>&1 || airflow dags list-runs -d capmkt_daily 2>&1) | tail -8
" 120 60
run "alerting and DAG definition facts" "grep -n -i -E 'on_failure_callback|email|slack|sla|retries|schedule|dag_id|task_id|catchup' airflow/dags/*.py 2>&1 | head -30"
run "DAG files" "ls -la airflow/dags 2>&1"

# ------------------------------------------------------------------------------------------ 7. databases
section "7. DATABASE CONTENT (read-only queries; compose Postgres and cluster Postgres)"
cat >"$SQLFILE" <<'SQL'
\set ON_ERROR_STOP off
DO $$
DECLARE
  r record;
  v text;
BEGIN
  RAISE NOTICE '-- relations (partitions hidden)';
  FOR r IN
    SELECT table_schema || '.' || table_name AS rel, table_type
    FROM information_schema.tables
    WHERE table_schema IN ('raw','audit','ref','stg','int','core','monitoring','recon','snapshots','dq')
      AND table_name !~ '^bhavcopy_cm_[0-9]{4}'
    ORDER BY 1
  LOOP
    RAISE NOTICE '%  (%)', r.rel, r.table_type;
  END LOOP;

  RAISE NOTICE '-- counts';
  FOR r IN SELECT * FROM (VALUES
    ('raw.bhavcopy_cm',
     $q$select count(*) || ' rows, ' || count(distinct trade_date) || ' days, ' || coalesce(min(trade_date)::text,'-') || ' .. ' || coalesce(max(trade_date)::text,'-') from raw.bhavcopy_cm$q$),
    ('audit.ingestion_log',
     $q$select string_agg(status || '=' || n, ', ' order by status) from (select status, count(*) n from audit.ingestion_log group by 1) s$q$),
    ('stg.stg_bhavcopy_cm',
     $q$select count(*) || ' rows, ' || count(distinct trade_date) || ' days' from stg.stg_bhavcopy_cm$q$),
    ('core.fct_daily_prices',
     $q$select count(*) || ' rows, ' || count(distinct trade_date) || ' days, ' || coalesce(min(trade_date)::text,'-') || ' .. ' || coalesce(max(trade_date)::text,'-') from core.fct_daily_prices$q$),
    ('core.dim_security',
     $q$select count(*) || ' securities' from core.dim_security$q$),
    ('core.daily_market_summary',
     $q$select count(*) || ' days' from core.daily_market_summary$q$),
    ('monitoring.ingestion_health',
     $q$select string_agg(health_status || '=' || n, ', ' order by health_status) || ' | out_of_sync=' || (select count(*) from monitoring.ingestion_health where fct_in_sync = false) from (select health_status, count(*) n from monitoring.ingestion_health group by 1) s$q$),
    ('snapshots.snap_security_master',
     $q$select count(*) || ' rows, ' || count(distinct security_key) || ' keys, ' || count(*) filter (where dbt_valid_to is null) || ' current' from snapshots.snap_security_master$q$),
    ('ref.meta_columns', $q$select count(*) || ' rows' from ref.meta_columns$q$),
    ('ref.meta_dq_rules', $q$select count(*) || ' rows' from ref.meta_dq_rules$q$)
  ) AS t(rel, q)
  LOOP
    BEGIN
      IF to_regclass(r.rel) IS NULL THEN
        RAISE NOTICE '%: (does not exist)', r.rel;
      ELSE
        EXECUTE r.q INTO v;
        RAISE NOTICE '%: %', r.rel, v;
      END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE NOTICE '%: query error: %', r.rel, SQLERRM;
    END;
  END LOOP;
END
$$;
SQL
FILTER="sed -E 's/^.*NOTICE:  //' | grep -v '^DO\$'"
run "COMPOSE Postgres (the dev database on this machine)" \
  "docker compose exec -T postgres sh -c 'psql -q -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\"' < $SQLFILE 2>&1 | $FILTER" 60 60
run "CLUSTER Postgres (postgres-0 in the capmkt namespace)" \
  "$K -n capmkt exec -i postgres-0 -- sh -c 'psql -q -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\"' < $SQLFILE 2>&1 | $FILTER" 60 60

# ------------------------------------------------------------------------------------------ 8. dbt artifacts
section "8. DBT ARTIFACTS (from runs on THIS machine; cluster runs leave nothing here)"
run "last local dbt run" "python3 - <<'PY'
import collections, json, os
p = 'dbt/target/run_results.json'
if not os.path.exists(p):
    print('no dbt/target/run_results.json (dbt has not run locally)')
else:
    d = json.load(open(p))
    c = collections.Counter(r['status'] for r in d['results'])
    print(d['metadata']['generated_at'], '| command:', d['args'].get('which'), '|', dict(c))
m = 'dbt/target/manifest.json'
if os.path.exists(m):
    n = collections.Counter(v['resource_type'] for v in json.load(open(m))['nodes'].values())
    print('manifest nodes:', dict(n))
PY"

# ------------------------------------------------------------------------------------------ 9. headlamp / port forwards
section "9. HEADLAMP AND PORT-FORWARDS"
run "headlamp objects" "$K get deploy,svc,sa,pod -A 2>&1 | grep -i headlamp || echo 'no headlamp objects found'"
run "headlamp service type and ports" "$K get svc -A -o wide 2>&1 | grep -i -E 'NAMESPACE|headlamp'"
run "headlamp admin binding (who gets cluster-admin)" "$K get clusterrolebinding headlamp-admin -o jsonpath='{.roleRef.name}{\"  subjects: \"}{.subjects}{\"\\n\"}' 2>&1"
run "serviceaccounts called headlamp-admin" "$K get sa -A 2>&1 | grep -i headlamp-admin || echo 'none'"
run "is headlamp kept in git (reproducible)?" "git ls-files | grep -i headlamp || echo 'no headlamp manifests tracked in git'"
run "port-forward script as it is now" "cat scripts/portforward.sh 2>&1" 10 120
run "port-forward status" "bash scripts/portforward.sh status 2>&1"

# ------------------------------------------------------------------------------------------ self-test of the redaction filter
if [[ -n "${SNAPSHOT_SELFTEST:-}" ]]; then
  section "REDACTION SELF-TEST (must show only masked values)"
  say "PGPASSWORD=hunter2  db_password: letmein  token=abcdef123456  api_key: XYZ987654"
  say "postgresql://capmkt:p4ssw0rd@127.0.0.1:5433/capmkt  Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dBjftJeZ4CVPmB92K27uhbUJU1p1r"
fi

# ------------------------------------------------------------------------------------------ redact and write
cat >"$SEDFILE" <<'SED'
s#(://[^:/@[:space:]]+):[^@[:space:]]+@#\1:***MASKED***@#g
s/eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]*/***JWT-MASKED***/g
s/([Bb]earer )[A-Za-z0-9._~+\/-]{12,}/\1***MASKED***/g
s/((password|passwd|secret|token|api[_-]?key)[A-Za-z_]*[[:space:]]*[=:][[:space:]]*)[^[:space:],;"']+/\1***MASKED***/Ig
SED
sed -E -f "$SEDFILE" "$RAW" >"$OUT"

echo
echo "Report written: $OUT  ($(wc -l <"$OUT") lines, $(du -h "$OUT" | cut -f1))"
echo "Lines still mentioning password/secret/token (check none shows a real value):"
grep -n -i -E 'password|secret|token' "$OUT" | grep -v -F '***' | grep -v -E '^[0-9]+:(---|\$ )' | head -8 || true
echo "Review the file, then upload it."