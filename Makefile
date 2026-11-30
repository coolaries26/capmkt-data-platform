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

