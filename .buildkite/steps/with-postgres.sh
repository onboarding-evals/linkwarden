#!/usr/bin/env bash
# Host-side helper for the steps that need a database (integration + e2e).
#
# Buildkite hosted agents don't give us a GitHub Actions-style `services:`
# block, so we start PostgreSQL 16 (the version .github/workflows uses) in its
# own container on a throwaway network, then run the given in-container script
# in a Node 20 container joined to that network. The checkout is bind-mounted
# at /workdir and the yarn download cache lives in it (.yarn-cache), so the
# step-level Buildkite cache can persist it.
#
# Usage: with-postgres.sh <path-to-in-container-script-relative-to-checkout>
set -euo pipefail

IN_CONTAINER_SCRIPT="$1"
CHECKOUT="${BUILDKITE_BUILD_CHECKOUT_PATH:-$PWD}"
JOB="${BUILDKITE_JOB_ID:-local}"
NET="ci-net-${JOB}"
PG="ci-pg-${JOB}"

cleanup() {
  docker rm -f "$PG" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "--- :postgres: Start PostgreSQL 16"
docker network create "$NET" >/dev/null
docker run -d --name "$PG" --network "$NET" \
  -e POSTGRES_PASSWORD=password \
  -e POSTGRES_DB=linkwarden \
  postgres:16-alpine >/dev/null

ready=""
for _ in $(seq 1 30); do
  if docker exec "$PG" pg_isready -U postgres -d linkwarden >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done
if [ -z "$ready" ]; then
  echo "PostgreSQL did not become ready in time:"
  docker logs "$PG" || true
  exit 1
fi
echo "PostgreSQL is ready"

echo "+++ :nodejs: Run ${IN_CONTAINER_SCRIPT} in node:20-bookworm"
docker run --rm --network "$NET" \
  -v "$CHECKOUT":/workdir -w /workdir \
  -e DATABASE_URL="postgresql://postgres:password@${PG}:5432/linkwarden" \
  -e NEXTAUTH_SECRET=very_sensitive_secret \
  -e NEXTAUTH_URL=http://127.0.0.1:3000/api/v1/auth \
  -e YARN_ENABLE_GLOBAL_CACHE=false \
  -e YARN_CACHE_FOLDER=/workdir/.yarn-cache \
  -e E2E_BASE_URL=http://127.0.0.1:3000 \
  -e TEST_USERNAME=test-user \
  -e TEST_PASSWORD=password \
  -e CI=true \
  -e SUITE="${SUITE:-}" \
  -e AREA="${AREA:-}" \
  -e AREAS="${AREAS:-}" \
  node:20-bookworm bash "/workdir/${IN_CONTAINER_SCRIPT}"
