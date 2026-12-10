SHELL := /bin/bash
IMAGE_TAG   ?= 0.2.3
KIND_CONFIG ?= kind-config.yaml
#for airflow
AIRFLOW_VENV ?= $(HOME)/airflow/.venv

#for headlamp
HEADLAMP_NS ?= capmkt
HEADLAMP_PORT ?= 30080
HEADLAMP_URL := https://githubusercontent.com
HEADLAMP_MANIFEST := ./k8s/addons/headlamp.yaml
.PHONY: db-up db-down db-reset db-restart psql build health test lint \
        kind-up kind-down kind-load helm-up helm-down ov-build ov-run psql-k8s pf-k8s
#WSL postgres: docker compose up -d postgres
db-up:
	docker compose up -d postgres

db-down:
	docker compose down

db-reset:
	docker compose down -v && docker compose up -d

db-restart:
	docker compose down && docker compose up -d postgres

psql:
	docker compose exec -it postgres sh -c 'psql -U "$$POSTGRES_USER" -d "$$POSTGRES_DB"'

# The Postgres INSIDE the kind cluster (the compose one is `make psql`)
psql-k8s:
	kubectl -n capmkt exec -it postgres-0 -- sh -c 'psql -U "$$POSTGRES_USER" -d "$$POSTGRES_DB"'

# Reach the cluster Postgres from Windows tools such as DBeaver: connect to localhost:5434. Keep this running.
pf-k8s:
	kubectl -n capmkt port-forward --address 127.0.0.1 svc/postgres 5434:5432

# Background port-forwards that reconnect when pods restart: Postgres on 5434, Streamlit on 8502
pf-start:
	bash scripts/portforward.sh start

pf-stop:
	bash scripts/portforward.sh stop

pf-status:
	bash scripts/portforward.sh status

# Airflow in the background (UI on http://localhost:8080)
airflow-up:
	bash scripts/airflow_ctl.sh start

airflow-down:
	bash scripts/airflow_ctl.sh stop

airflow-status:
	bash scripts/airflow_ctl.sh status

airflow-logs:
	bash scripts/airflow_ctl.sh logs

airflow-password:
	bash scripts/airflow_ctl.sh password

# Tell the DAG which image tag to run (stored in Airflow's database; `make release` does this for you)
airflow-image:
	@if [ -x "$(AIRFLOW_VENV)/bin/airflow" ]; then \
	  source "$(AIRFLOW_VENV)/bin/activate"; source "$(HOME)/airflow/env.sh"; \
	  airflow variables set capmkt_image "capmkt:$(IMAGE_TAG)" 2>&1 | tail -1; \
	else echo "Airflow venv not found at $(AIRFLOW_VENV); skipping"; fi

build:
	docker build -t capmkt:dev -t capmkt:$(IMAGE_TAG) .

health:
	docker compose run --rm app healthcheck

test:
	uv run pytest -m "not integration"

lint:
	uv run ruff check . && uv run ruff format --check .

# --- dbt ---
# Regenerate the metadata seeds from config/datasets.yml (commit the CSVs)
seeds:
	uv run python scripts/sync_metadata_to_seeds.py

# Run dbt on your machine against the COMPOSE Postgres (published host port). The cluster uses a Job instead.
dbt-local: seeds
	set -a; source <(sed 's/\r$$//' .env); set +a; \
	PGHOST=127.0.0.1 PGPORT=$${PG_HOST_PORT:-5432} uv run dbt build --project-dir dbt --profiles-dir dbt

kind-up:
	kind create cluster --name capmkt --config $(KIND_CONFIG)

kind-down:
	kind delete cluster --name capmkt

kind-load:
	kind load docker-image capmkt:$(IMAGE_TAG) --name capmkt

# Bootstraps everything the chart expects but does not own (namespace, Secret, init ConfigMap), then installs.
helm-up: kind-load
	kubectl create namespace capmkt --dry-run=client -o yaml | kubectl apply -f -
	set -a; source <(sed 's/\r$$//' .env); set +a; \
	kubectl -n capmkt create secret generic capmkt-db \
	  --from-literal=PGUSER="$$PGUSER" --from-literal=PGPASSWORD="$$PGPASSWORD" --from-literal=PGDATABASE="$$PGDATABASE" \
	  --dry-run=client -o yaml | kubectl apply -f -
	kubectl -n capmkt create configmap postgres-initdb --from-file=docker/initdb/ --dry-run=client -o yaml | kubectl apply -f -
	@if [ -f certs/ca-bundle.pem ]; then kubectl -n capmkt create configmap capmkt-ca --from-file=ca-bundle.pem=certs/ca-bundle.pem --dry-run=client -o yaml | kubectl apply -f -; fi
	helm upgrade --install capmkt charts/capmkt -n capmkt --set image.tag=$(IMAGE_TAG) $(if $(wildcard values-local.yaml),-f values-local.yaml)
	-@bash scripts/portforward.sh start

# Build AND deploy the same tag in one step, so the cluster can never run a different image than you just built:
#   make release TAG=0.2.3
release:
	@test -n "$(TAG)" || (echo "usage: make release TAG=0.2.3"; exit 1)
	$(MAKE) build IMAGE_TAG=$(TAG)
	$(MAKE) helm-up IMAGE_TAG=$(TAG)
	$(MAKE) airflow-image IMAGE_TAG=$(TAG)

helm-down:
	helm uninstall capmkt -n capmkt || true

#use GPU experiments
ov-build:
	docker build -f docker/openvino/Dockerfile -t capmkt-openvino:dev .

ov-run:
	docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl -v ov-cache:/cache -e OV_CACHE_DIR=/cache capmkt-openvino:dev

# Headlamp is a web UI for Kubernetes. It is not part of the chart, but you can install it to explore the cluster.
## Deploy Headlamp, create admin account, and expose via NodePort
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