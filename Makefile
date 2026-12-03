.PHONY: db-up db-down db-reset db-restart build health

db-up:
	docker compose up -d postgres
db-down:
	docker compose down
db-reset:
	docker compose down -v && docker compose up -d
db-restart:
	docker compose down && docker compose up -d postgres

build:
	docker build -t capmkt:dev .

health:
	docker compose run --rm app healthcheck

kind-up:
	kind create cluster --name capmkt --config kind-config.yaml
kind-down:
	kind delete cluster --name capmkt

ov-build:
	docker build -f docker/openvino/Dockerfile -t capmkt-openvino:dev .
ov-run:
	docker run --rm --device /dev/dxg -v /usr/lib/wsl:/usr/lib/wsl -v ov-cache:/cache -e OV_CACHE_DIR=/cache capmkt-openvino:dev


SHELL := /bin/bash
IMAGE_TAG ?= 0.1.0

helm-up:
	kubectl create namespace capmkt --dry-run=client -o yaml | kubectl apply -f -
	set -a; source <(sed 's/\r$$//' .env); set +a; \
	kubectl -n capmkt create secret generic capmkt-db \
	  --from-literal=PGUSER="$$PGUSER" --from-literal=PGPASSWORD="$$PGPASSWORD" --from-literal=PGDATABASE="$$PGDATABASE" \
	  --dry-run=client -o yaml | kubectl apply -f -
	kubectl -n capmkt create configmap postgres-initdb --from-file=docker/initdb/ --dry-run=client -o yaml | kubectl apply -f -
	kind load docker-image capmkt:$(IMAGE_TAG) --name capmkt
	helm upgrade --install capmkt charts/capmkt -n capmkt --set image.tag=$(IMAGE_TAG)

helm-down:
	helm uninstall capmkt -n capmkt || true
helm-lint:
	helm lint charts/capmkt

