#!/usr/bin/env bash
# Keep kubectl port-forwards and TCP socat tunnels to the cluster running in the background.
#
#   scripts/portforward.sh start     # start (safe to run again: already-running forwards are left alone)
#   scripts/portforward.sh stop
#   scripts/portforward.sh status
#   scripts/portforward.sh restart
#
#   Postgres  -> localhost:5434   (DBeaver, psql via socat -> Kind NodePort 30432)
#   Streamlit -> localhost:8502   (browser)
#   Headlamp  -> localhost:8085   (browser)
#
# Logs and PID files: ~/.local/state/capmkt-pf/

set -u

NS="${NAMESPACE:-capmkt}"
STATE_DIR="${CAPMKT_PF_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/capmkt-pf}"
RETRY_SECONDS="${CAPMKT_PF_RETRY_SECONDS:-3}"
KIND_CLUSTER="${KIND_CLUSTER_NAME:-capmkt}"

# Dynamically resolve the Kind control-plane container IP
KIND_PG_HOST="${KIND_PG_HOST:-$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "${KIND_CLUSTER}-control-plane" 2>/dev/null || echo "127.0.0.1")}"

# Format: name:target:local_port:remote_port:namespace
FORWARDS=(
  "postgres:socat/${KIND_PG_HOST}:5434:30432:capmkt"
  "streamlit:svc/capmkt-streamlit:8502:80:capmkt"
  "headlamp:svc/headlamp:8085:80:kube-system"
)

mkdir -p "$STATE_DIR"

is_running() {            # is the loop process for <name> alive?
  local pidfile="$STATE_DIR/$1.pid"
  [[ -f "$pidfile" ]] && kill -0 "$(cat "$pidfile")" 2>/dev/null
}

port_open() {             # is something accepting connections on localhost:<port>?
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

run_loop() {              # runs inside the background process
  local name=$1 target=$2 lport=$3 rport=$4 ns=$5 child=""
  echo $$ >"$STATE_DIR/$name.pid"
  trap '[[ -n "$child" ]] && kill "$child" 2>/dev/null; rm -f "$STATE_DIR/$name.pid"; exit 0' TERM INT
  while true; do
    if [[ "$target" == socat/* ]]; then
      local remote_ip="${target#socat/}"
      echo "$(date -Is) starting socat 127.0.0.1:${lport} -> ${remote_ip}:${rport}" >>"$STATE_DIR/$name.log"
      socat "TCP-LISTEN:${lport},bind=127.0.0.1,fork,reuseaddr" "TCP:${remote_ip}:${rport}" \
        >>"$STATE_DIR/$name.log" 2>&1 &
    else
      echo "$(date -Is) starting kubectl port-forward -n $ns $target ${lport}:${rport}" >>"$STATE_DIR/$name.log"
      kubectl -n "$ns" port-forward --address 127.0.0.1 "$target" "${lport}:${rport}" \
        >>"$STATE_DIR/$name.log" 2>&1 &
    fi
    child=$!
    wait "$child"
    echo "$(date -Is) forward $name exited; retrying in ${RETRY_SECONDS}s" >>"$STATE_DIR/$name.log"
    child=""
    sleep "$RETRY_SECONDS" &
    wait $!
  done
}

cmd_start() {
  command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }
  local spec name target lport rport ns
  for spec in "${FORWARDS[@]}"; do
    IFS=: read -r name target lport rport ns <<<"$spec"
    if [[ "$target" == socat/* ]] && ! command -v socat >/dev/null; then
      echo "socat not found (install via: sudo apt-get install -y socat)" >&2
      continue
    fi
    if is_running "$name"; then
      echo "$name: already running (localhost:$lport)"
      continue
    fi
    setsid nohup "$0" _loop "$name" "$target" "$lport" "$rport" "$ns" >>"$STATE_DIR/$name.log" 2>&1 &
    echo "$name: started (localhost:$lport -> $target:$rport), log: $STATE_DIR/$name.log"
  done
}

cmd_stop() {
  local spec name pid
  for spec in "${FORWARDS[@]}"; do
    name=${spec%%:*}
    if is_running "$name"; then
      pid=$(cat "$STATE_DIR/$name.pid")
      # Kill child processes (kubectl / socat) as well as the loop wrapper
      pkill -P "$pid" 2>/dev/null || true
      kill "$pid" 2>/dev/null || true
      echo "$name: stopped"
    else
      echo "$name: not running"
    fi
    rm -f "$STATE_DIR/$name.pid"
  done
}

cmd_status() {
  local spec name target lport rport ns state
  for spec in "${FORWARDS[@]}"; do
    IFS=: read -r name target lport rport ns <<<"$spec"
    if is_running "$name"; then state="loop running"; else state="not running"; fi
    if port_open "$lport"; then state="$state, localhost:$lport CONNECTED"; else state="$state, localhost:$lport not reachable yet"; fi
    printf '%-10s %s\n' "$name" "$state"
  done
}

case "${1:-}" in
  start)   cmd_start ;;
  stop)    cmd_stop ;;
  status)  cmd_status ;;
  restart) cmd_stop; sleep 1; cmd_start ;;
  _loop)   shift; run_loop "$@" ;;
  *)       echo "usage: $0 {start|stop|status|restart}" >&2; exit 2 ;;
esac