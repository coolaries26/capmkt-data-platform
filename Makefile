SHELL := /bin/bash
IMAGE_TAG   ?= 0.2.0
KIND_CONFIG ?= kind-config.yaml

.PHONY: db-up db-down db-reset db-restart psql build health test lint \
        kind-up kind-down kind-load helm-up helm-down ov-build ov-run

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

build:
	docker build -t capmkt:dev -t capmkt:$(IMAGE_TAG) .

health:
	docker compose run --rm app healthcheck

test:
	uv run pytest -m "not integration"

lint:
	uv run ruff check . && uv run ruff format --check .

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

helm-down:
	helm uninstall capmkt -n capmkt || true

ov-build:
	docker build -f docker/openvino/Dockerfile -t capmkt-openvino:dev .

ov-run:
	docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl -v ov-cache:/cache -e OV_CACHE_DIR=/cache capmkt-openvino:dev