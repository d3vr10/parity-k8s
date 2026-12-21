#!/usr/bin/env bash
set -euo pipefail
: "${VAULT_NAMESPACE:=vault}"
: "${VAULT_POD:=vault-0}"

for _ in $(seq 1 60); do
  phase="$(kubectl -n "$VAULT_NAMESPACE" get "pod/${VAULT_POD}" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  if [[ "$phase" == "Running" ]]; then
    break
  fi
  sleep 3
done
if ! kubectl -n "$VAULT_NAMESPACE" get secret vault-unseal >/dev/null 2>&1; then
  echo "vault-unseal secret missing" >&2
  exit 1
fi
UNSEAL="$(kubectl -n "$VAULT_NAMESPACE" get secret vault-unseal -o jsonpath='{.data.unseal_key}' | base64 -d)"
sealed="$(kubectl -n "$VAULT_NAMESPACE" exec "$VAULT_POD" -- env VAULT_ADDR=http://127.0.0.1:8200 vault status -format=json 2>/dev/null | python3 -c 'import json,sys; print(str(json.load(sys.stdin).get("sealed", True)).lower())' || echo true)"
if [[ "$sealed" == "true" ]]; then
  kubectl -n "$VAULT_NAMESPACE" exec "$VAULT_POD" -- env VAULT_ADDR=http://127.0.0.1:8200 vault operator unseal "$UNSEAL" >/dev/null
fi
