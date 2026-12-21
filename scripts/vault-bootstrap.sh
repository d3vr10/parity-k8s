#!/usr/bin/env bash
# Init / unseal in-cluster Vault, enable KV + Kubernetes auth, write staging secrets.
# Unseal material is stored in Secret vault/vault-unseal (staging tradeoff: Vault is in-cluster).
set -euo pipefail

: "${VAULT_NAMESPACE:=vault}"
: "${VAULT_POD:=vault-0}"
: "${APP_HOST:?}"
: "${SPACES_BUCKET:?}"
: "${SPACES_ENDPOINT:?}"
: "${SPACES_ACCESS_ID:?}"
: "${SPACES_SECRET_KEY:?}"
: "${ALLOWLIST_PATH:=deploy/compose/service-keys/allowlist.yaml}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ "$ALLOWLIST_PATH" != /* ]]; then
  ALLOWLIST_PATH="${ROOT}/${ALLOWLIST_PATH}"
fi

vexec() {
  kubectl -n "$VAULT_NAMESPACE" exec "$VAULT_POD" -- env VAULT_ADDR=http://127.0.0.1:8200 "$@"
}

echo "waiting for vault pod"
for _ in $(seq 1 60); do
  phase="$(kubectl -n "$VAULT_NAMESPACE" get "pod/${VAULT_POD}" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  if [[ "$phase" == "Running" ]]; then
    break
  fi
  sleep 3
done
phase="$(kubectl -n "$VAULT_NAMESPACE" get "pod/${VAULT_POD}" -o jsonpath='{.status.phase}')"
if [[ "$phase" != "Running" ]]; then
  echo "vault pod not Running (phase=${phase})" >&2
  exit 1
fi

status_json="$(vexec vault status -format=json || true)"
initialized="$(printf '%s' "$status_json" | python3 -c 'import json,sys; d=json.loads(sys.stdin.read() or "{}"); print(str(d.get("initialized", False)).lower())')"

if [[ "$initialized" != "true" ]]; then
  echo "initializing vault (1-of-1 shamir; staging only)"
  init_json="$(vexec vault operator init -key-shares=1 -key-threshold=1 -format=json)"
  unseal="$(printf '%s' "$init_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["unseal_keys_b64"][0])')"
  root="$(printf '%s' "$init_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["root_token"])')"
  kubectl -n "$VAULT_NAMESPACE" create secret generic vault-unseal \
    --from-literal=unseal_key="$unseal" \
    --from-literal=root_token="$root" \
    --dry-run=client -o yaml | kubectl apply -f -
fi

if ! kubectl -n "$VAULT_NAMESPACE" get secret vault-unseal >/dev/null 2>&1; then
  echo "vault-unseal secret missing; cannot unseal" >&2
  exit 1
fi

UNSEAL="$(kubectl -n "$VAULT_NAMESPACE" get secret vault-unseal -o jsonpath='{.data.unseal_key}' | base64 -d)"
ROOT_TOKEN="$(kubectl -n "$VAULT_NAMESPACE" get secret vault-unseal -o jsonpath='{.data.root_token}' | base64 -d)"

sealed="$(vexec vault status -format=json | python3 -c 'import json,sys; print(str(json.load(sys.stdin).get("sealed", True)).lower())')"
if [[ "$sealed" == "true" ]]; then
  vexec vault operator unseal "$UNSEAL" >/dev/null
fi

vtoken() {
  kubectl -n "$VAULT_NAMESPACE" exec "$VAULT_POD" -- env VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN="$ROOT_TOKEN" "$@"
}

vtoken vault secrets list -format=json | grep -q '"secret/"' || vtoken vault secrets enable -path=secret kv-v2
vtoken vault auth list -format=json | grep -q '"kubernetes/"' || vtoken vault auth enable kubernetes

vtoken vault write auth/kubernetes/config kubernetes_host="https://kubernetes.default.svc:443"

kubectl -n "$VAULT_NAMESPACE" exec -i "$VAULT_POD" -- env VAULT_ADDR=http://127.0.0.1:8200 VAULT_TOKEN="$ROOT_TOKEN" \
  vault policy write eso-read - <<'EOF'
path "secret/data/parity/staging/*" { capabilities = ["read"] }
path "secret/data/postgres/staging/*" { capabilities = ["read"] }
path "secret/data/valkey/staging/*" { capabilities = ["read"] }
path "secret/data/rustfs/staging/*" { capabilities = ["read"] }
path "secret/data/coturn/staging/*" { capabilities = ["read"] }
path "secret/metadata/parity/staging/*" { capabilities = ["list", "read"] }
path "secret/metadata/postgres/staging/*" { capabilities = ["list", "read"] }
path "secret/metadata/valkey/staging/*" { capabilities = ["list", "read"] }
path "secret/metadata/rustfs/staging/*" { capabilities = ["list", "read"] }
path "secret/metadata/coturn/staging/*" { capabilities = ["list", "read"] }
EOF

vtoken vault write auth/kubernetes/role/eso \
  bound_service_account_names=external-secrets \
  bound_service_account_namespaces=external-secrets \
  policies=eso-read \
  ttl=1h

kv_exists() {
  vtoken vault kv get "$1" >/dev/null 2>&1
}

kv_put_json() {
  local path=$1
  local file=$2
  kubectl -n "$VAULT_NAMESPACE" cp "$file" "${VAULT_POD}:/tmp/kv.json"
  vtoken vault kv put "$path" @/tmp/kv.json
  kubectl -n "$VAULT_NAMESPACE" exec "$VAULT_POD" -- rm -f /tmp/kv.json
}

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

if ! kv_exists secret/parity/staging/registry; then
  python3 - "$WORKDIR" "$ALLOWLIST_PATH" <<'PY'
import json, subprocess, sys, pathlib
work = pathlib.Path(sys.argv[1])
allowlist = pathlib.Path(sys.argv[2]).read_text()
apps = ["identity","profiles","matching","calls","chat","moderation","presence","gateway","parityctl"]
pubs = {}
for name in apps:
    key = work / f"{name}.pem"
    subprocess.check_call(["openssl","genpkey","-algorithm","ED25519","-out",str(key)])
    pub = subprocess.check_output(["openssl","pkey","-in",str(key),"-pubout"], text=True)
    pubs[name] = pub
    (work / f"{name}.json").write_text(json.dumps({"private_key": key.read_text()}))
registry = "services:\n"
for name, pem in pubs.items():
    indented = "\n".join("      " + line for line in pem.strip().splitlines())
    registry += f"  {name}:\n    public_key_pem: |\n{indented}\n"
(work / "registry.json").write_text(json.dumps({"registry_yaml": registry}))
(work / "allowlist.json").write_text(json.dumps({"allowlist_yaml": allowlist}))
(work / "identity-jwt.json").write_text(json.dumps({"private_key": (work / "identity.pem").read_text()}))
PY
  for name in identity profiles matching calls chat moderation presence gateway parityctl; do
    kv_put_json "secret/parity/staging/${name}" "$WORKDIR/${name}.json"
  done
  kv_put_json secret/parity/staging/registry "$WORKDIR/registry.json"
  kv_put_json secret/parity/staging/allowlist "$WORKDIR/allowlist.json"
  kv_put_json secret/parity/staging/identity-jwt "$WORKDIR/identity-jwt.json"
fi

rand() { openssl rand -hex 24; }

put_json_if_missing() {
  local path=$1
  local file=$2
  if ! kv_exists "$path"; then
    kv_put_json "$path" "$file"
  fi
}

python3 - "$WORKDIR" "$SPACES_ACCESS_ID" "$SPACES_SECRET_KEY" "$SPACES_BUCKET" "$SPACES_ENDPOINT" "$APP_HOST" <<'PY'
import json, os, pathlib, secrets, sys
work = pathlib.Path(sys.argv[1])
access, secret, bucket, endpoint, host = sys.argv[2:]
def hx():
    return secrets.token_hex(24)
(work / "pg-super.json").write_text(json.dumps({"username": "parity", "password": hx()}))
for db in ["identity","profiles","matching","calls","chat","moderation","presence"]:
    (work / f"pg-{db}.json").write_text(json.dumps({
        "username": db, "password": hx(), "database": f"{db}_db"
    }))
(work / "valkey.json").write_text(json.dumps({"presence_password": hx(), "calls_password": hx()}))
(work / "s3.json").write_text(json.dumps({
    "access_key": access, "secret_key": secret, "bucket": bucket, "endpoint": endpoint
}))
(work / "coturn.json").write_text(json.dumps({"secret": hx()}))
(work / "telemetry.json").write_text(json.dumps({"jwt_secret": hx()}))
(work / "identity-app.json").write_text(json.dumps({
    "cors_origins": f"https://{host}",
    "webauthn_rp_id": host,
    "webauthn_origin": f"https://{host}",
    "app_origin": f"https://{host}",
}))
PY

put_json_if_missing secret/postgres/staging/superuser "$WORKDIR/pg-super.json"
for db in identity profiles matching calls chat moderation presence; do
  put_json_if_missing "secret/postgres/staging/${db}" "$WORKDIR/pg-${db}.json"
done
put_json_if_missing secret/valkey/staging/acl "$WORKDIR/valkey.json"
put_json_if_missing secret/parity/staging/profiles-s3 "$WORKDIR/s3.json"
put_json_if_missing secret/coturn/staging/auth "$WORKDIR/coturn.json"
put_json_if_missing secret/parity/staging/telemetry "$WORKDIR/telemetry.json"
put_json_if_missing secret/parity/staging/identity-app "$WORKDIR/identity-app.json"

# Compose DATABASE_URL into the app prefix so pods in `parity` never mount postgres-namespace secrets.
PGHOST="parity-pg-rw.postgres.svc.cluster.local"
for db in identity profiles matching calls chat moderation presence; do
  if kv_exists "secret/parity/staging/db-${db}"; then
    continue
  fi
  raw="$(vtoken vault kv get -format=json "secret/postgres/staging/${db}")"
  python3 - "$WORKDIR/db-${db}.json" "$PGHOST" "$raw" <<'PY'
import json, sys, urllib.parse
out, host, raw = sys.argv[1], sys.argv[2], sys.argv[3]
data = json.loads(raw)["data"]["data"]
user = urllib.parse.quote(data["username"], safe="")
pw = urllib.parse.quote(data["password"], safe="")
url = f"postgres://{user}:{pw}@{host}:5432/{data['database']}?sslmode=require"
open(out, "w").write(json.dumps({"url": url}))
PY
  kv_put_json "secret/parity/staging/db-${db}" "$WORKDIR/db-${db}.json"
done

echo "vault bootstrap complete"
