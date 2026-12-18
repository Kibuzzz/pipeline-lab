#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export APP_VERSION=${1:?Supply a release version}
[[ $APP_VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
compose=(docker compose -f docker-compose.deploy.yml)
start=$SECONDS
"${compose[@]}" pull --quiet
"${compose[@]}" up -d --no-build --pull never
curl -fsS --retry 10 --retry-all-errors --retry-delay 1 --max-time 4 localhost:8080/health |
  tee >(cat >&2) | jq -e '.status == "ok"' >/dev/null
curl -fsS localhost:8080/ | tee >(cat >&2) |
  jq -e --arg v "$APP_VERSION" '.version == $v' >/dev/null
"${compose[@]}" ps --format 'table {{.Name}}\t{{.Image}}\t{{.Status}}'
echo "Deploy $APP_VERSION: $((SECONDS-start)) s"
