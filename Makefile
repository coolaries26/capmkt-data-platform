SHELL := /bin/bash
IMAGE_TAG   ?= 0.3.2
KIND_CONFIG ?= kind-config.yaml
#for airflow
AIRFLOW_VENV ?= $(HOME)/airflow/.venv

#for headlamp
HEADLAMP_NS ?= kube-system
HEADLAMP_PORT ?= 30080
#HEADLAMP_URL := https://githubusercontent.com
HEADLAMP_URL := https://raw.githubusercontent.com/kubernetes-sigs/headlamp/main/kubernetes-headlamp.yaml
HEADLAMP_MANIFEST := ./k8s/addons/headlamp.yaml
.PHONY: db-up db-down db-reset db-restart psql build health test lint \
        kind-up kind-down kind-load helm-up helm-down ov-build ov-run psql-k8s pf-k8s seeds dbt-local ci ci-dbt release \
        pf-start pf-stop pf-status airflow-up airflow-down airflow-status airflow-logs airflow-password airflow-image \
		headlamp-install headlamp-url headlamp-token headlamp-stop headlamp-start headlamp-delete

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

# Send a test alert on the channel(s) configured in ~/airflow/alerts.env
alert-test:
	@source "$(HOME)/airflow/env.sh"; source "$(AIRFLOW_VENV)/bin/activate"; python airflow/dags/capmkt_alerts.py "capmkt test alert from $$(hostname)"

# Tell the DAG which image tag to run (stored in Airflow's database; `make release` does this for you)
airflow-image:
	@docker exec capmkt-control-plane crictl images 2>/dev/null | grep -qE "capmkt +$(IMAGE_TAG) " \
	  || echo "WARNING: capmkt:$(IMAGE_TAG) is not loaded in the kind cluster, so DAG pods cannot start. Run: make kind-load IMAGE_TAG=$(IMAGE_TAG)"
	@if [ -x "$(AIRFLOW_VENV)/bin/airflow" ]; then \
	  source "$(AIRFLOW_VENV)/bin/activate"; source "$(HOME)/airflow/env.sh"; \
	  airflow variables set capmkt_image "capmkt:$(IMAGE_TAG)" 2>&1 | tail -1; \
	else echo "Airflow venv not found at $(AIRFLOW_VENV); skipping"; fi

build:
	docker build --target runtime -t capmkt:dev -t capmkt:$(IMAGE_TAG) .

pg-build:
	docker build --target postgres -t capmkt-postgres:16 .

health:
	docker compose run --rm app healthcheck

test:
	uv run pytest -m "not integration"

lint:
	uv run ruff check . && uv run ruff format --check .

# --- CI, run locally BEFORE you push ---
# Same commands as the "checks" job in .github/workflows/ci.yml
ci:
	uv run ruff check .
	uv run ruff format --check .
	uv run pytest -q -m "not integration"
	uv run python scripts/sync_metadata_to_seeds.py --check
	PGHOST=localhost PGPORT=5432 PGUSER=ci PGPASSWORD=ci PGDATABASE=ci uv run dbt parse --project-dir dbt --profiles-dir dbt

# Same steps as the "dbt" job: throwaway Postgres in Docker, repo DDL, then dbt build on the empty database
ci-dbt:
	-@docker rm -f capmkt-ci-pg >/dev/null 2>&1
	docker run -d --name capmkt-ci-pg -e POSTGRES_USER=ci -e POSTGRES_PASSWORD=ci -e POSTGRES_DB=ci -p 55432:5432 postgres:16 >/dev/null
	@until docker exec capmkt-ci-pg pg_isready -h 127.0.0.1 -U ci -d ci >/dev/null 2>&1; do sleep 1; done
	@for f in docker/initdb/*.sql; do echo "applying $$f"; docker exec -i capmkt-ci-pg psql -U ci -d ci -v ON_ERROR_STOP=1 -q < "$$f" || { docker rm -f capmkt-ci-pg >/dev/null; exit 1; }; done
	PGHOST=127.0.0.1 PGPORT=55432 PGUSER=ci PGPASSWORD=ci PGDATABASE=ci uv run dbt build --project-dir dbt --profiles-dir dbt; rc=$$?; docker rm -f capmkt-ci-pg >/dev/null; exit $$rc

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
	kind load docker-image capmkt-postgres:16 --name capmkt

# Bootstraps everything the chart expects but does not own (namespace, Secret, init ConfigMap), then installs.
helm-up: kind-load
	kubectl create namespace capmkt --dry-run=client -o yaml | kubectl apply -f -
	set -a; source <(sed 's/\r$$//' .env); set +a; \
	kubectl -n capmkt create secret generic capmkt-db \
	  --from-literal=PGUSER="$$PGUSER" --from-literal=PGPASSWORD="$$PGPASSWORD" --from-literal=PGDATABASE="$$PGDATABASE" \
	  --dry-run=client -o yaml | kubectl apply -f -
# The Postgres chart expects the SSL certs to be in a Secret named `postgres-ssl` with keys `server.crt` and `server.key`. The chart will mount them into the Postgres pod at `/etc/postgresql/ssl`.
	@if [ -f certs/server.crt ] && [ -f certs/server.key ]; then \
	  kubectl -n capmkt create secret generic postgres-ssl \
	    --from-file=server.crt=certs/server.crt \
	    --from-file=server.key=certs/server.key \
	    --dry-run=client -o yaml | kubectl apply -f -; \
	else \
	  echo "ERROR: certs/server.crt or certs/server.key missing" >&2; exit 1; \
	fi
	kubectl -n capmkt create configmap postgres-initdb --from-file=docker/initdb/ --dry-run=client -o yaml | kubectl apply -f -
# The chart expects a ConfigMap named `capmkt-ca` with the CA bundle (if you have one) so that Postgres can verify client certs. If you don't have a CA bundle, skip this step.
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

ov-build:
	docker build -f docker/openvino/Dockerfile -t capmkt-openvino:dev .

ov-run:
	docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl -v ov-cache:/cache -e OV_CACHE_DIR=/cache capmkt-openvino:dev

# Headlamp is a web UI for Kubernetes. It is not part of the chart, but you can install it to explore the cluster.
## Deploy Headlamp, create admin account, and expose via NodePort
headlamp-install:
	kubectl create namespace $(HEADLAMP_NS) --dry-run=client -o yaml | kubectl apply -f -
	kubectl create serviceaccount headlamp-admin -n $(HEADLAMP_NS)
	kubectl create clusterrolebinding headlamp-admin --serviceaccount=$(HEADLAMP_NS):headlamp-admin --clusterrole=cluster-admin
#	kubectl apply -f $(HEADLAMP_MANIFEST)
	kubectl apply -f $(HEADLAMP_URL)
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

## Bootstrap host :
bootstrap-host:
	bash scripts/bootstrap_host.sh
