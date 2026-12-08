#!/usr/bin/env bash
# Run Airflow in the background (API server and web UI, scheduler, DAG processor, triggerer)
# using `airflow standalone`, with the environment from ~/airflow/env.sh.
#
#   scripts/airflow_ctl.sh start      # start in the background; UI at http://localhost:8080
#   scripts/airflow_ctl.sh stop
#   scripts/airflow_ctl.sh restart
#   scripts/airflow_ctl.sh status
#   scripts/airflow_ctl.sh logs       # follow the log (Ctrl+C leaves Airflow running)
#   scripts/airflow_ctl.sh password   # show the generated admin login from the log
#
# Scheduled DAG runs only happen while this is running (and while WSL is running).
#
# Files: ~/airflow/standalone.pid and ~/airflow/standalone.log

set -u

AIRFLOW_HOME_DIR="${AIRFLOW_HOME_DIR:-$HOME/airflow}"
AIRFLOW_VENV="${AIRFLOW_VENV:-$AIRFLOW_HOME_DIR/.venv}"
ENV_FILE="${AIRFLOW_ENV_FILE:-$AIRFLOW_HOME_DIR/env.sh}"
PID_FILE="$AIRFLOW_HOME_DIR/standalone.pid"
LOG_FILE="$AIRFLOW_HOME_DIR/standalone.log"
UI_PORT="${AIRFLOW_UI_PORT:-8080}"

is_running() {
  [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null
}

port_open() {
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

cmd_start() {
  if is_running; then
    echo "airflow: already running (pid $(cat "$PID_FILE")), UI http://localhost:$UI_PORT"
    return 0
  fi
  [[ -f "$AIRFLOW_VENV/bin/activate" ]] || { echo "Airflow venv not found: $AIRFLOW_VENV" >&2; exit 1; }
  [[ -f "$ENV_FILE" ]] || { echo "Airflow env file not found: $ENV_FILE" >&2; exit 1; }
  mkdir -p "$AIRFLOW_HOME_DIR"
  echo "===== $(date -Is) starting airflow standalone =====" >>"$LOG_FILE"
  # setsid gives Airflow its own process group, so `stop` can end it and all its child processes together.
  setsid nohup bash -c 'echo $$ > "$1"; source "$2"; source "$3"; exec airflow standalone' \
    _ "$PID_FILE" "$AIRFLOW_VENV/bin/activate" "$ENV_FILE" >>"$LOG_FILE" 2>&1 &
  sleep 1
  echo "airflow: starting (pid $(cat "$PID_FILE" 2>/dev/null || echo '?'))."
  echo "  first start takes about a minute; UI: http://localhost:$UI_PORT"
  echo "  login: scripts/airflow_ctl.sh password   |   logs: scripts/airflow_ctl.sh logs"
}

cmd_stop() {
  if ! is_running; then
    echo "airflow: not running"
    rm -f "$PID_FILE"
    return 0
  fi
  local pid i
  pid=$(cat "$PID_FILE")
  kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
  for i in $(seq 1 20); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  if kill -0 "$pid" 2>/dev/null; then
    echo "airflow: did not stop in 20s, forcing"
    kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
  fi
  rm -f "$PID_FILE"
  echo "airflow: stopped"
}

cmd_status() {
  if is_running; then
    local state="running (pid $(cat "$PID_FILE"))"
    if port_open "$UI_PORT"; then
      echo "airflow: $state, UI reachable at http://localhost:$UI_PORT"
    else
      echo "airflow: $state, UI not reachable yet (still starting?)"
    fi
  else
    echo "airflow: not running"
  fi
}

cmd_password() {
  [[ -f "$LOG_FILE" ]] || { echo "no log yet: $LOG_FILE" >&2; exit 1; }
  echo "Login lines found in the log (user is usually 'admin'):"
  grep -i -E "password|username|login" "$LOG_FILE" | tail -5 || echo "  none found yet"
  echo
  echo "Password files under $AIRFLOW_HOME_DIR (Airflow 3 may store the generated password here):"
  ls -1 "$AIRFLOW_HOME_DIR" 2>/dev/null | grep -i password || echo "  none"
}

case "${1:-}" in
  start)    cmd_start ;;
  stop)     cmd_stop ;;
  restart)  cmd_stop; cmd_start ;;
  status)   cmd_status ;;
  logs)     tail -n 60 -f "$LOG_FILE" ;;
  password) cmd_password ;;
  *)        echo "usage: $0 {start|stop|restart|status|logs|password}" >&2; exit 2 ;;
esac
