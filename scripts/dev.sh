#!/usr/bin/env bash
# Run FinSight's local processes: API, Celery worker, Celery beat, Nginx.
# PostgreSQL and Redis are system services (systemctl start postgresql redis).
#
# Usage: scripts/dev.sh {start|stop|restart|status|logs} [api|worker|beat|nginx ...]
#   no service names = all of them.   logs takes exactly one service.
# Then open http://localhost:8080 (Nginx) or http://localhost:8000/docs (API).
set -euo pipefail
cd "$(dirname "$0")/.."

RUN=".run"
BIN=".venv/bin"
ALL=(api worker beat nginx)
NGINX_ARGS=(-p "$PWD" -c nginx/nginx.conf -e "$RUN/nginx/error.log")
mkdir -p "$RUN/nginx"

say()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarn:\033[0m %s\n' "$*" >&2; }

pidfile() { if [[ "$1" == nginx ]]; then echo "$RUN/nginx/nginx.pid"; else echo "$RUN/$1.pid"; fi; }
is_running() { local f; f="$(pidfile "$1")"; [[ -f "$f" ]] && kill -0 "$(cat "$f")" 2>/dev/null; }

redis_ok() {
  "$BIN/python" - <<'PY' >/dev/null 2>&1
import redis
from app.core.config import get_settings
redis.Redis.from_url(get_settings().REDIS_URL, socket_connect_timeout=2).ping()
PY
}

launch() {  # launch <name> <command...>
  local name="$1"; shift
  if is_running "$name"; then say "$name already running (pid $(cat "$(pidfile "$name")"))"; return; fi
  nohup "$@" >"$RUN/$name.log" 2>&1 < /dev/null &
  echo $! > "$(pidfile "$name")"
  sleep 1
  if is_running "$name"; then say "started $name (pid $(cat "$(pidfile "$name")"), log $RUN/$name.log)"
  else warn "$name exited right away - see $RUN/$name.log"; rm -f "$(pidfile "$name")"; fi
}

start_one() {
  case "$1" in
    api)    [[ -x "$BIN/uvicorn" ]] || { warn "no .venv - run ./setup.sh first"; return 1; }
            launch api "$BIN/uvicorn" app.main:app --host 127.0.0.1 --port 8000 ;;
    worker) redis_ok || warn "Redis not reachable at REDIS_URL (sudo systemctl start redis) - worker will keep retrying"
            launch worker "$BIN/celery" -A app.workers.celery_app worker --loglevel=info ;;
    beat)   launch beat "$BIN/celery" -A app.workers.celery_app beat --loglevel=info -s "$RUN/celerybeat-schedule" ;;
    nginx)  command -v nginx >/dev/null 2>&1 || { warn "nginx not installed (sudo dnf install nginx) - skipping"; return 0; }
            [[ -f frontend/dist/index.html ]] || warn "frontend/dist missing - run: (cd frontend && npm run build)"
            if is_running nginx; then say "nginx already running"; return; fi
            nginx "${NGINX_ARGS[@]}" -t >/dev/null 2>&1 || { nginx "${NGINX_ARGS[@]}" -t; return 1; }
            nginx "${NGINX_ARGS[@]}" && say "started nginx on http://localhost:8080" ;;
    *)      echo "unknown service: $1 (api|worker|beat|nginx)" >&2; return 1 ;;
  esac
}

stop_one() {
  if ! is_running "$1"; then say "$1 not running"; rm -f "$(pidfile "$1")"; return; fi
  if [[ "$1" == nginx ]]; then nginx "${NGINX_ARGS[@]}" -s quit; else kill "$(cat "$(pidfile "$1")")"; fi
  for _ in $(seq 1 30); do is_running "$1" || break; sleep 0.5; done
  if is_running "$1"; then warn "$1 did not stop in 15s - kill -9 $(cat "$(pidfile "$1")") if needed"
  else rm -f "$(pidfile "$1")"; say "stopped $1"; fi
}

status_one() {
  if is_running "$1"; then printf '  %-7s running (pid %s)\n' "$1" "$(cat "$(pidfile "$1")")"
  else printf '  %-7s stopped\n' "$1"; fi
}

cmd="${1:-}"; shift || true
svcs=("$@"); [[ ${#svcs[@]} -gt 0 ]] || svcs=("${ALL[@]}")

case "$cmd" in
  start)   for s in "${svcs[@]}"; do start_one "$s"; done ;;
  stop)    for ((i=${#svcs[@]}-1; i>=0; i--)); do stop_one "${svcs[i]}"; done ;;
  restart) "$0" stop "${svcs[@]}"; "$0" start "${svcs[@]}" ;;
  status)  for s in "${svcs[@]}"; do status_one "$s"; done ;;
  logs)    [[ ${#svcs[@]} -eq 1 ]] || { echo "usage: $0 logs <api|worker|beat|nginx>" >&2; exit 1; }
           if [[ "${svcs[0]}" == nginx ]]; then tail -n 50 -f "$RUN/nginx/error.log" "$RUN/nginx/access.log"
           else tail -n 50 -f "$RUN/${svcs[0]}.log"; fi ;;
  *)       sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
