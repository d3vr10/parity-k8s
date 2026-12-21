#!/usr/bin/env bash
# After ESO syncs postgres role secrets, write per-service DATABASE_URL secrets in namespace postgres
# and copy them into parity via a second ExternalSecret is preferred; this Job patches URL secrets.
# Simpler path: apps read username/password and we set PARITY_DATABASE_URL in a bootstrap Job.
set -euo pipefail

PGHOST="${PGHOST:-parity-pg-rw.postgres.svc.cluster.local}"

for db in identity profiles matching calls chat moderation presence; do
  user="$(kubectl -n postgres get secret "pg-${db}" -o jsonpath='{.data.username}' | base64 -d)"
  pass="$(kubectl -n postgres get secret "pg-${db}" -o jsonpath='{.data.password}' | base64 -d)"
  name="$(kubectl -n postgres get secret "pg-${db}" -o jsonpath='{.data.database}' | base64 -d)"
  url="postgres://${user}:${pass}@${PGHOST}:5432/${name}?sslmode=require"
  kubectl -n parity create secret generic "db-${db}" \
    --from-literal=url="$url" \
    --dry-run=client -o yaml | kubectl apply -f -
done
echo "database url secrets rendered"
