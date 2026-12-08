#!/usr/bin/env bash
#
# Deployment entry point, executed on the target host after the GitHub Actions
# workflow has synced the repository to ~/vkazarme.
#
# It is idempotent and can also be run by hand:
#
#   ssh user@host 'cd ~/vkazarme && bash scripts/deploy.sh'
#
# Requirements on the host: Docker with the Compose plugin (or docker-compose).

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR"

log() { printf '\n[deploy] %s\n' "$*"; }

# Resolve the Compose command once and reuse it.
compose=()
if docker compose version >/dev/null 2>&1; then
  compose=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
  compose=(docker-compose)
elif command -v docker >/dev/null 2>&1; then
  echo "[deploy] Docker Compose is not installed (docker compose version failed)." >&2
  exit 1
else
  echo "[deploy] Docker is not installed on this host." >&2
  exit 1
fi

# Secrets are managed as GitHub repository/environment secrets. The deploy
# workflow writes them to .env before calling this script; for a manual run,
# create .env from .env.example first. Nothing here generates credentials.
if [ ! -f .env ]; then
  echo "[deploy] .env not found. The workflow generates it from GitHub Secrets;" >&2
  echo "[deploy] for a manual deployment create it first (see .env.example)." >&2
  exit 1
fi

for required in SECRET POSTGRES_USER POSTGRES_PASSWORD POSTGRES_DB; do
  if ! grep -q "^${required}=." .env; then
    echo "[deploy] .env is missing ${required}; set it as a GitHub secret and redeploy." >&2
    exit 1
  fi
done
chmod 600 .env 2>/dev/null || true

log "Building and starting containers"
"${compose[@]}" up -d --build --remove-orphans

api_is_up() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsS -m 5 -o /dev/null http://127.0.0.1:8000/openapi.json 2>/dev/null
  else
    "${compose[@]}" exec -T api python -c \
      "import urllib.request; urllib.request.urlopen('http://127.0.0.1:9999/openapi.json', timeout=5)" \
      >/dev/null 2>&1
  fi
}

log "Waiting for the API on 127.0.0.1:8000"
healthy=0
for _ in $(seq 1 30); do
  if api_is_up; then
    healthy=1
    break
  fi
  sleep 2
done

if [ "$healthy" -ne 1 ]; then
  echo "[deploy] The API did not become healthy; recent logs follow." >&2
  "${compose[@]}" ps >&2 || true
  "${compose[@]}" logs --tail=100 --no-color >&2 || true
  exit 1
fi

log "Removing dangling images"
docker image prune -f >/dev/null 2>&1 || true

log "Deployment finished successfully"
