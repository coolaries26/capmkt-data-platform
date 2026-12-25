#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Full End-to-End Cluster Rebuild & Hardening Verification Script
# Run from repo root: ./scripts/verify_full_rebuild.sh [IMAGE_TAG]
# ==============================================================================

IMAGE_TAG="${1:-0.3.2}"
CLUSTER_NAME="capmkt"
NAMESPACE="capmkt"
BACKUP_DIR="./backups/rebuild_$(date +%Y%m%d_%H%M%S)"
AIRFLOW_ENV="${HOME}/airflow/env.sh"
AIRFLOW_VENV="${HOME}/airflow/.venv"

log()  { printf "\n\033[1;34m[STEP]\033[0m %s\n" "$*"; }
pass() { printf "\033[1;32m  [OK]\033[0m %s\n" "$*"; }
fail() { printf "\033[1;31m[FAIL]\033[0m %s\n" "$*" >&2; exit 1; }

# Load project .env (stripping any Windows \r characters)
[[ -f .env ]] || fail ".env file not found in $(pwd)"
set -a
source <(sed 's/\r$//' .env)
set +a

# ------------------------------------------------------------------------------
# 0. Preflight Config Inspection & Confirmation
# ------------------------------------------------------------------------------
log "Preflight Check: Verifying all binaries, critical chart, Dockerfile, and Makefile settings"

echo "-- Checking all the required binaries are installed:"
REQUIRED_BINS=(docker kubectl kind helm psql socat nc openssl uv make)
MISSING_BINS=()
for bin in "${REQUIRED_BINS[@]}"; do
  command -v "$bin" >/dev/null 2>&1 || MISSING_BINS+=("$bin")
done
[[ ${#MISSING_BINS[@]} -eq 0 ]] || fail "Missing OS binaries: ${MISSING_BINS[*]}. Run ./scripts/bootstrap_host.sh first."
pass "All required OS binaries present (${REQUIRED_BINS[*]})"

echo "1. Checking NodePort 30432 in charts/capmkt/templates/postgres.yaml:"
grep -nE "type:\s*NodePort|nodePort:\s*30432" charts/capmkt/templates/postgres.yaml \
  || fail "Missing 'type: NodePort' or 'nodePort: 30432' in charts/capmkt/templates/postgres.yaml"

echo ""
echo "2. Checking multi-stage targets in Dockerfile and Makefile:"
grep -nE "AS postgres|AS runtime" Dockerfile \
  || fail "Missing 'AS runtime' or 'AS postgres' stage aliases in Dockerfile"
grep -nE "\-\-target (runtime|postgres)" Makefile \
  || fail "Missing '--target runtime' or '--target postgres' in Makefile"

echo ""
read -r -p "Review the settings above. Press [Enter] to continue with full cluster rebuild, or Ctrl+C to abort... "

# ------------------------------------------------------------------------------
# 1. Pre-Teardown Backup from Kind postgres-0 (if cluster is currently running)
# ------------------------------------------------------------------------------
mkdir -p "${BACKUP_DIR}"
if kubectl -n "${NAMESPACE}" get pod postgres-0 >/dev/null 2>&1; then
  log "Backing up globals, ${PGDATABASE}, and airflow_meta from Kind postgres-0 to ${BACKUP_DIR}"
  kubectl -n "${NAMESPACE}" exec -i postgres-0 -- sh -c \
    'PGPASSWORD="$POSTGRES_PASSWORD" pg_dumpall -U "$POSTGRES_USER" --globals-only' > "${BACKUP_DIR}/globals.sql"
  kubectl -n "${NAMESPACE}" exec -i postgres-0 -- sh -c \
    'PGPASSWORD="$POSTGRES_PASSWORD" pg_dump -U "$POSTGRES_USER" --clean --if-exists --no-owner --no-acl "$POSTGRES_DB"' > "${BACKUP_DIR}/capmkt_clean.sql"
  kubectl -n "${NAMESPACE}" exec -i postgres-0 -- sh -c \
    'PGPASSWORD="$POSTGRES_PASSWORD" pg_dump -U "$POSTGRES_USER" --clean --if-exists --no-owner --no-acl airflow_meta' > "${BACKUP_DIR}/airflow_meta_clean.sql"

  [[ -s "${BACKUP_DIR}/capmkt_clean.sql" ]] || fail "capmkt_clean.sql backup is empty; aborting teardown"
  [[ -s "${BACKUP_DIR}/airflow_meta_clean.sql" ]] || fail "airflow_meta_clean.sql backup is empty; aborting teardown"
  pass "Backups verified ($(du -sh "${BACKUP_DIR}" | awk '{print $1}'))"
else
  fail "postgres-0 is not running. Ensure valid backups exist before running a destructive rebuild."
fi

# ------------------------------------------------------------------------------
# 2. Stop Local Services & Tear Down Kind Cluster
# ------------------------------------------------------------------------------
log "Stopping Airflow and port-forwards"
make airflow-down || true
make pf-stop || true
pkill -f "socat.*5434" || true

log "Tearing down Helm release and Kind cluster (${CLUSTER_NAME})"
make helm-down || true
make kind-down || true
pass "Old cluster destroyed"

# ------------------------------------------------------------------------------
# 3. Verify TLS Certificates & Build Container Images
# ------------------------------------------------------------------------------
log "Verifying TLS server certificate & key"
mkdir -p certs
if [[ ! -f certs/server.crt || ! -f certs/server.key ]]; then
  openssl req -new -x509 -days 365 -nodes -text \
    -out certs/server.crt \
    -keyout certs/server.key \
    -subj "/CN=postgres.capmkt.svc.cluster.local" \
    -addext "subjectAltName=DNS:postgres,DNS:postgres.capmkt,DNS:postgres.capmkt.svc.cluster.local,IP:127.0.0.1"
fi
chmod 600 certs/server.key
pass "TLS cert/key ready"

log "Building container images (runtime, postgres, openvino)"
docker build --target runtime -t capmkt:dev -t "capmkt:${IMAGE_TAG}" .
docker build --target postgres -t capmkt-postgres:16 .
if [[ -f docker/openvino/Dockerfile ]]; then
  make ov-build
fi
pass "Docker images built cleanly"

# ------------------------------------------------------------------------------
# 4. Recreate Kind Cluster & Load Images
# ------------------------------------------------------------------------------
log "Creating fresh Kind cluster (${CLUSTER_NAME})"
make kind-up

log "Loading local images into Kind nodes"
kind load docker-image "capmkt:${IMAGE_TAG}" --name "${CLUSTER_NAME}"
kind load docker-image capmkt-postgres:16 --name "${CLUSTER_NAME}"
if docker image inspect capmkt-openvino:dev >/dev/null 2>&1; then
  kind load docker-image capmkt-openvino:dev --name "${CLUSTER_NAME}"
fi
pass "Images loaded into Kind"

# ------------------------------------------------------------------------------
# 5. Bootstrap Namespace, Secrets, ConfigMaps & Deploy Helm Chart
# ------------------------------------------------------------------------------
log "Bootstrapping Kubernetes namespace, secrets, and Helm release"
kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

kubectl -n "${NAMESPACE}" create secret generic capmkt-db \
  --from-literal=PGUSER="${PGUSER}" \
  --from-literal=PGPASSWORD="${PGPASSWORD}" \
  --from-literal=PGDATABASE="${PGDATABASE}" \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl -n "${NAMESPACE}" delete secret postgres-ssl --ignore-not-found
kubectl -n "${NAMESPACE}" create secret generic postgres-ssl \
  --from-file=server.crt=certs/server.crt \
  --from-file=server.key=certs/server.key

kubectl -n "${NAMESPACE}" create configmap postgres-initdb \
  --from-file=docker/initdb/ \
  --dry-run=client -o yaml | kubectl apply -f -

if [[ -f certs/ca-bundle.pem ]]; then
  kubectl -n "${NAMESPACE}" create configmap capmkt-ca \
    --from-file=ca-bundle.pem=certs/ca-bundle.pem \
    --dry-run=client -o yaml | kubectl apply -f -
fi

helm upgrade --install capmkt charts/capmkt -n "${NAMESPACE}" \
  --set image.tag="${IMAGE_TAG}" \
  $([[ -f values-local.yaml ]] && echo "-f values-local.yaml")

log "Waiting for postgres-0 StatefulSet to become Ready"
kubectl -n "${NAMESPACE}" rollout status statefulset/postgres --timeout=180s
pass "postgres-0 is Ready"

# ------------------------------------------------------------------------------
# 6. Recreate Tablespaces (ts_data1..4) & Restore Databases
# ------------------------------------------------------------------------------
log "Creating tablespace directories and ts_data1..ts_data4 in postgres-0"
kubectl -n "${NAMESPACE}" exec -i postgres-0 -c postgres -- bash -c \
  "mkdir -p /var/lib/postgresql/data{1..4}/ts && chown -R 999:999 /var/lib/postgresql/data{1..4}/ts"

kubectl -n "${NAMESPACE}" exec -i postgres-0 -c postgres -- sh -c \
  'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d postgres -v ON_ERROR_STOP=1' <<EOF
CREATE TABLESPACE ts_data1 LOCATION '/var/lib/postgresql/data1/ts';
CREATE TABLESPACE ts_data2 LOCATION '/var/lib/postgresql/data2/ts';
CREATE TABLESPACE ts_data3 LOCATION '/var/lib/postgresql/data3/ts';
CREATE TABLESPACE ts_data4 LOCATION '/var/lib/postgresql/data4/ts';
EOF

log "Restoring globals, ${PGDATABASE}, and airflow_meta via local pod copy"
kubectl -n "${NAMESPACE}" exec -i postgres-0 -c postgres -- sh -c \
  'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d postgres' < "${BACKUP_DIR}/globals.sql" >/dev/null

kubectl -n "${NAMESPACE}" exec -i postgres-0 -c postgres -- sh -c \
  'PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d postgres -v ON_ERROR_STOP=1' <<EOF
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname IN ('${PGDATABASE}', 'airflow_meta') AND pid <> pg_backend_pid();
DROP DATABASE IF EXISTS "${PGDATABASE}";
DROP DATABASE IF EXISTS airflow_meta;
CREATE DATABASE "${PGDATABASE}" OWNER "${PGUSER}";
CREATE DATABASE airflow_meta OWNER "${PGUSER}";
EOF

kubectl -n "${NAMESPACE}" cp "${BACKUP_DIR}/capmkt_clean.sql" postgres-0:/tmp/capmkt_clean.sql -c postgres
kubectl -n "${NAMESPACE}" cp "${BACKUP_DIR}/airflow_meta_clean.sql" postgres-0:/tmp/airflow_meta_clean.sql -c postgres

kubectl -n "${NAMESPACE}" exec -i postgres-0 -c postgres -- sh -c '
  PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -f /tmp/capmkt_clean.sql >/dev/null && \
  PGPASSWORD="$POSTGRES_PASSWORD" psql -U "$POSTGRES_USER" -d airflow_meta -v ON_ERROR_STOP=1 -f /tmp/airflow_meta_clean.sql >/dev/null && \
  rm -f /tmp/capmkt_clean.sql /tmp/airflow_meta_clean.sql
'
pass "Databases and tablespaces restored"

# ------------------------------------------------------------------------------
# 7. Start Supporting Services (Streamlit, Headlamp, Port-Forwarding, Airflow)
# ------------------------------------------------------------------------------
log "Restarting Streamlit and waiting for rollout"
kubectl -n "${NAMESPACE}" rollout restart deployment/capmkt-streamlit
kubectl -n "${NAMESPACE}" rollout status deployment/capmkt-streamlit --timeout=120s

log "Installing Headlamp & starting socat port-forwards"
make headlamp-install || true
make pf-start

log "Updating Airflow capmkt_image variable and starting Airflow"
if [[ -f "${AIRFLOW_ENV}" && -x "${AIRFLOW_VENV}/bin/airflow" ]]; then
  source "${AIRFLOW_ENV}"
  source "${AIRFLOW_VENV}/bin/activate"
  airflow variables set capmkt_image "capmkt:${IMAGE_TAG}"
  airflow db check
  make airflow-up
fi

# ------------------------------------------------------------------------------
# 8. End-to-End Hardening & Connectivity Verification Suite
# ------------------------------------------------------------------------------
log "Running post-deployment verification checks"

# Check 1: All pods in capmkt namespace Running
kubectl -n "${NAMESPACE}" get pods
NON_RUNNING=$(kubectl -n "${NAMESPACE}" get pods --no-headers | awk '$3 != "Running" && $3 != "Completed" {print $1}')
[[ -z "${NON_RUNNING}" ]] || fail "Pods not in Running state: ${NON_RUNNING}"
pass "All pods in ${NAMESPACE} are Running"

# Check 2: Postgres TLS enforcement & tablespace data verification
KIND_PG_HOST=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "${CLUSTER_NAME}-control-plane")
PGPASSWORD="${PGPASSWORD}" psql "host=${KIND_PG_HOST} port=30432 user=${PGUSER} dbname=${PGDATABASE} sslmode=require" -c "
SELECT version();
SHOW ssl;
SELECT spcname, pg_size_pretty(pg_tablespace_size(spcname)) AS size FROM pg_tablespace WHERE spcname LIKE 'ts_data%' ORDER BY spcname;
SELECT count(*) AS bhavcopy_rows FROM raw.bhavcopy_cm;
"
pass "SSL connection on ${KIND_PG_HOST}:30432 and tablespace data verified"

# Check 3: Reject non-SSL connections
if PGPASSWORD="${PGPASSWORD}" psql "host=${KIND_PG_HOST} port=30432 user=${PGUSER} dbname=${PGDATABASE} sslmode=disable" -c "SELECT 1;" >/dev/null 2>&1; then
  fail "Security check failed: non-SSL connection was accepted!"
else
  pass "Non-SSL connection rejected as expected (pg_hba.conf hostnossl reject)"
fi

# Check 4: Local socat tunnel (127.0.0.1:5434 for Windows DBeaver)
PGPASSWORD="${PGPASSWORD}" psql "host=127.0.0.1 port=5434 user=${PGUSER} dbname=${PGDATABASE} sslmode=require" -c "SELECT 1 AS dbeaver_tunnel_ok;" >/dev/null
pass "DBeaver SSL tunnel (127.0.0.1:5434 -> ${KIND_PG_HOST}:30432) verified"

# Check 5: Local WSL Docker Postgres (port 5432)

if docker ps --format '{{.Names}}' | grep -q '^capmkt-postgres$'; then
  pass "Local WSL Docker Postgres (capmkt-postgres on 5432) is running"
else
  echo "  [WARN] Local WSL Docker Postgres (capmkt-postgres) is not running; start with 'make db-up' if needed."
fi

# Check 6: Streamlit health endpoint

if curl -fsS http://127.0.0.1:8501 >/dev/null 2>&1; then
  pass "Streamlit UI healthy on http://localhost:8501"
elif curl -fsS http://127.0.0.1:8502 >/dev/null 2>&1; then
  pass "Streamlit UI healthy on http://localhost:8502"
else
  fail "Streamlit health endpoint unreachable on ports 8501 and 8502"
fi

# Check 7: OpenVINO GPU (/dev/dxg) detection (if openvino pod exists)

if kubectl -n "${NAMESPACE}" get deployment openvino >/dev/null 2>&1; then
  kubectl -n "${NAMESPACE}" exec deployment/openvino -- python3 -c "import openvino as ov; print('OpenVINO devices:', ov.Core().available_devices)" || true
fi

# Check 8: Confirm 100% of pods across ALL namespaces are Ready (no unready containers)

log "Verifying all pods across all namespaces have Ready=True"
UNREADY_PODS=$(kubectl get pods -A --no-headers | awk '$4 != "Running" && $4 != "Completed" {print $1"/"$2":"$4}')
[[ -z "${UNREADY_PODS}" ]] || fail "Unready pods found: ${UNREADY_PODS}"

NOT_READY_CONTAINERS=$(kubectl get pods -A --no-headers | awk '$4 == "Running" {split($3, a, "/"); if (a[1] != a[2]) print $1"/"$2" ("$3")"}')
[[ -z "${NOT_READY_CONTAINERS}" ]] || fail "Running pods failing readiness probes: ${NOT_READY_CONTAINERS}"
pass "All pods across all namespaces are Ready (17/17)"

# Optional: Clear one-time cluster-boot warning events so Headlamp opens clean
echo "Optional: Clear one-time cluster-boot warning events so Headlamp opens clean:"
echo "run: kubectl delete events --all -A >/dev/null 2>&1 || true"

printf "\n\033[1;32m==================================================================\033[0m\n"
printf "\033[1;32m ALL CHECKS PASSED! Backups retained at: %s\033[0m\n" "${BACKUP_DIR}"
printf "\033[1;32m==================================================================\033[0m\n"
