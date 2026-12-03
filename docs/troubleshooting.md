# sanity check

## Docker:
```
docker ps -a | docker logs -f <c> | docker exec -it <c> sh | docker inspect <c>
docker compose up -d | down | down -v | ps | logs -f <svc> | run --rm <svc> <args>
docker build -t name:tag . | docker history name:tag | docker system prune
```
## kubectl debugging flow:
```
kubectl get pods -o wide
kubectl describe pod <p>                        # Events at the bottom explain most failures
kubectl logs <p> [--previous] [-c <container>]
kubectl get events --sort-by=.lastTimestamp
kubectl get endpoints <svc>                     # empty means selector or readiness problem
kubectl exec -it <p> -- sh
kubectl rollout status|history|undo deployment/<d>
kubectl get <obj> -o yaml | kubectl explain <path>
```
Common states: Pending = cannot be scheduled (resources, PVC). ImagePullBackOff = bad image name, tag or registry access. CrashLoopBackOff = container starts then exits (read previous logs). CreateContainerConfigError = missing Secret or ConfigMap key. OOMKilled = hit memory limit. Running but not Ready = failing readiness probe.

### if kubectl not working make sure postgres settings are there
`kubectl -n capmkt get secret/capmkt-db configmap/capmkt-config|echo "both secreat and configmap available"`
### Recreate the two objects that live OUTSIDE the chart. Skipping this leaves pods stuck.
```
cd /home/alsriva/projects/capmkt_data_platform
set -a; source <(sed 's/\r$//' .env); set +a
kubectl -n capmkt create secret generic capmkt-db \
  --from-literal=PGUSER="$PGUSER" --from-literal=PGPASSWORD="$PGPASSWORD" --from-literal=PGDATABASE="$PGDATABASE" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n capmkt create configmap postgres-initdb --from-file=docker/initdb/ \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl -n capmkt get secret capmkt-db configmap/postgres-initdb      # both must exist before the next line
```
# Troubleshooting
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
| Pods stuck for hours: `postgres-0` in `ContainerCreating`, app pod in `CreateContainerConfigError` | A Secret or ConfigMap they reference does not exist (typically after `kubectl delete namespace capmkt`, which removes them). `kubectl -n capmkt describe pod <pod>` shows `secret "capmkt-db" not found` or `configmap "postgres-initdb" not found` in Events. Recreate both (L10 deploy block), then `kubectl -n capmkt delete pod postgres-0` and `kubectl -n capmkt rollout restart deployment/capmkt-streamlit` |
| Helm `invalid ownership metadata` on install | A resource with the same name exists from raw manifests: delete the namespace first |
