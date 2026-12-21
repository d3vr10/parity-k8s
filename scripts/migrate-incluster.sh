#!/usr/bin/env bash
set -euo pipefail
: "${PARITY_MIGRATE_URLS:?comma-separated svc=url pairs}"

IFS=',' read -ra pairs <<< "$PARITY_MIGRATE_URLS"
for pair in "${pairs[@]}"; do
  svc="${pair%%=*}"
  url="${pair#*=}"
  echo "==> $svc"
  atlas migrate apply --dir "file:///migrations/${svc}/migrations" --url "$url"
done
