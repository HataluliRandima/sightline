#!/usr/bin/env bash
# Throwaway Postgres and MySQL containers for the adapter tests (FR5).
# Usage: scripts/db.sh up | down
set -euo pipefail
PG_PORT="${SIGHTLINE_PG_PORT:-5432}"
MYSQL_PORT="${SIGHTLINE_MYSQL_PORT:-3306}"
case "${1:-up}" in
  up)
    docker run -d --rm --name sightline-pg -p "$PG_PORT:5432" \
      -e POSTGRES_PASSWORD=postgres postgres:16 >/dev/null
    docker run -d --rm --name sightline-mysql -p "$MYSQL_PORT:3306" \
      -e MYSQL_ROOT_PASSWORD=mysql mysql:8.4 >/dev/null
    echo "waiting for databases..."
    until docker exec sightline-pg pg_isready -U postgres >/dev/null 2>&1; do sleep 1; done
    until docker exec sightline-mysql mysqladmin ping -uroot -pmysql --silent >/dev/null 2>&1; do sleep 1; done
    echo "postgres on :$PG_PORT, mysql on :$MYSQL_PORT"
    ;;
  down)
    docker rm -f sightline-pg sightline-mysql >/dev/null 2>&1 || true
    ;;
  *) echo "usage: $0 up|down" >&2; exit 2 ;;
esac
