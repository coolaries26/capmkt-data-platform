#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Greenfield OS, CLI & Airflow Prerequisites Bootstrapper (Ubuntu / WSL2)
# Run once on a fresh machine: ./scripts/bootstrap_host.sh
# ==============================================================================

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AIRFLOW_HOME="${HOME}/airflow"
AIRFLOW_VENV="${AIRFLOW_HOME}/.venv"
AIRFLOW_VERSION="3.1.8"
PYTHON_VERSION="3.11"
CONSTRAINTS_URL="https://githubusercontent.com{AIRFLOW_VERSION}/constraints-${PYTHON_VERSION}.txt"

log()  { printf "\n\033[1;34m[BOOTSTRAP]\033[0m %s\n" "$*"; }
pass() { printf "\033[1;32m       [OK]\033[0m %s\n" "$*"; }

# ------------------------------------------------------------------------------
# 1. OS Packages via apt (socat, psql client, openssl, netcat, build tools)
# ------------------------------------------------------------------------------
log "Installing required OS packages via apt"
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  ca-certificates \
  curl \
  gnupg \
  lsb-release \
  git \
  make \
  jq \
  openssl \
  socat \
  netcat-openbsd \
  postgresql-client \
  libpq-dev \
  build-essential
pass "OS packages installed (socat, psql, openssl, nc, make)"

# ------------------------------------------------------------------------------
# 2. Install uv (Python & virtual environment manager)
# ------------------------------------------------------------------------------
if ! command -v uv >/dev/null 2>&1; then
  log "Installing uv"
  curl -LsSf https://astral.sh | sh
  export PATH="${HOME}/.local/bin:${PATH}"
fi
pass "uv ready ($(uv --version))"

# ------------------------------------------------------------------------------
# 3. Install kubectl, kind, and helm
# ------------------------------------------------------------------------------
ARCH=$(dpkg --print-architecture) # amd64 or arm64

if ! command -v kubectl >/dev/null 2>&1; then
  log "Installing kubectl"
  KUBECTL_VER=$(curl -L -s https://k8s.io)
  curl -LO "https://k8s.io{KUBECTL_VER}/bin/linux/${ARCH}/kubectl"
  sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
  rm -f kubectl
fi
pass "kubectl ready ($(kubectl version --client | head -n1))"

if ! command -v kind >/dev/null 2>&1; then
  log "Installing kind"
  KIND_VER="v0.27.0"
  curl -Lo ./kind "https://k8s.io{KIND_VER}/kind-linux-${ARCH}"
  sudo install -o root -g root -m 0755 kind /usr/local/bin/kind
  rm -f kind
fi
pass "kind ready ($(kind version))"

if ! command -v helm >/dev/null 2>&1; then
  log "Installing helm"
  curl -fsSL https://githubusercontent.com | bash
fi
pass "helm ready ($(helm version --short))"

# ------------------------------------------------------------------------------
# 4. Verify Docker Daemon Access (Docker Desktop WSL integration or Docker Engine)
# ------------------------------------------------------------------------------
log "Checking Docker access"
if docker info >/dev/null 2>&1; then
  pass "Docker daemon reachable"
else
  echo "  [WARN] Docker is not reachable. Enable Docker Desktop WSL integration or start dockerd."
fi

# ------------------------------------------------------------------------------
# 5. Sync Project Python Environment (.venv via uv)
# ------------------------------------------------------------------------------
if [[ -f "${REPO_DIR}/pyproject.toml" ]]; then
  log "Syncing project Python dependencies via uv"
  (cd "${REPO_DIR}" && uv sync --locked --group dashboard && uv venv --seed)
  pass "Project .venv synced (with pip seeded for VS Code)"
fi

# ------------------------------------------------------------------------------
# 6. Provision Isolated Airflow Virtual Environment & env.sh
# ------------------------------------------------------------------------------
log "Setting up Airflow ${AIRFLOW_VERSION} virtual environment at ${AIRFLOW_VENV}"
mkdir -p "${AIRFLOW_HOME}"

if [[ ! -x "${AIRFLOW_VENV}/bin/airflow" ]]; then
  uv venv "${AIRFLOW_VENV}" --python "${PYTHON_VERSION}" --seed
  uv pip install --python "${AIRFLOW_VENV}/bin/python" \
    "apache-airflow[postgres]==${AIRFLOW_VERSION}" \
    "apache-airflow-providers-cncf-kubernetes" \
    "psycopg2-binary" \
    --constraint "${CONSTRAINTS_URL}"
  pass "Airflow ${AIRFLOW_VERSION} + CNCF Kubernetes provider installed"
else
  pass "Airflow venv already exists at ${AIRFLOW_VENV}"
fi

# Generate ~/airflow/env.sh if missing (dynamically resolves Kind control-plane IP)
if [[ ! -f "${AIRFLOW_HOME}/env.sh" ]]; then
  log "Creating ${AIRFLOW_HOME}/env.sh"
  cat > "${AIRFLOW_HOME}/env.sh" <<EOF
set -a; source <(sed 's/\r\$//' "${REPO_DIR}/.env"); set +a
export AIRFLOW_HOME="${AIRFLOW_HOME}"
export AIRFLOW__CORE__DAGS_FOLDER="${REPO_DIR}/airflow/dags"
export AIRFLOW__CORE__LOAD_EXAMPLES=False
unset AIRFLOW__CORE__SQL_ALCHEMY_CONN

KIND_PG_HOST=\$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' capmkt-control-plane 2>/dev/null || echo "127.0.0.1")
KIND_PG_PORT=30432
PGPASSWORD_URL="\$(python3 -c 'import os, urllib.parse as u; print(u.quote(os.environ["PGPASSWORD"], safe=""))')"

export AIRFLOW__DATABASE__SQL_ALCHEMY_CONN="postgresql+psycopg2://\${PGUSER}:\${PGPASSWORD_URL}@\${KIND_PG_HOST}:\${KIND_PG_PORT}/airflow_meta?sslmode=require&keepalives=1&keepalives_idle=30&keepalives_interval=10&keepalives_count=5"
export AIRFLOW__DATABASE__SQL_ALCHEMY_POOL_PRE_PING=True
export AIRFLOW__DATABASE__SQL_ALCHEMY_POOL_RECYCLE=60

# Point Airflow tasks / dbt to the same Kind Postgres
export PGHOST="\${KIND_PG_HOST}"
export PGPORT="\${KIND_PG_PORT}"
export PGSSLMODE="require"
EOF
  chmod 600 "${AIRFLOW_HOME}/env.sh"
  pass "Generated ${AIRFLOW_HOME}/env.sh"
else
  pass "Existing ${AIRFLOW_HOME}/env.sh preserved"
fi

# Copy alerts.env.example if alerts.env is not yet configured
if [[ ! -f "${AIRFLOW_HOME}/alerts.env" && -f "${REPO_DIR}/airflow/alerts.env.example" ]]; then
  cp "${REPO_DIR}/airflow/alerts.env.example" "${AIRFLOW_HOME}/alerts.env"
  chmod 600 "${AIRFLOW_HOME}/alerts.env"
  pass "Copied alerts.env template to ${AIRFLOW_HOME}/alerts.env"
fi

printf "\n\033[1;32mHost & Airflow bootstrap complete! Next steps:\033[0m\n"
printf "  1. Ensure .env is populated in %s\n" "${REPO_DIR}"
printf "  2. Run ./scripts/verify_full_rebuild.sh 0.3.2\n"
