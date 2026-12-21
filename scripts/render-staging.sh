#!/usr/bin/env bash
# Rewrite staging overlay image pins, IngressRoute host, and ACME email before apply.
# Operates on K8S_ROOT (default: this repo). Does not write secrets. Safe to re-run.
set -euo pipefail

ROOT="${K8S_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
ENV_DIR="${ROOT}/overlays/environments/staging"

: "${IMAGE_REGISTRY:?registry.digitalocean.com/<name>}"
: "${IMAGE_TAG:?}"
: "${APP_HOST:?}"
: "${ACME_EMAIL:?}"

if ! command -v kustomize >/dev/null 2>&1; then
  echo "kustomize is required" >&2
  exit 1
fi

(
  cd "$ENV_DIR"
  for name in identity profiles matching calls chat moderation presence gateway web; do
    kustomize edit set image "parity-${name}=${IMAGE_REGISTRY}/parity-${name}:${IMAGE_TAG}"
  done
)

python3 - "$ENV_DIR" "$APP_HOST" "$ACME_EMAIL" <<'PY'
from pathlib import Path
import sys

env_dir, host, email = sys.argv[1:]
bt = "`"
routes = [
    ("/v1/auth", "identity", 8080, 40),
    ("/ws", "gateway", 8080, 40),
    ("/v1", "gateway", 8080, 30),
    ("/", "web", 80, 10),
]
blocks = []
for path, svc, port, prio in routes:
    blocks.append(
        f"""    - match: Host({bt}{host}{bt}) && PathPrefix({bt}{path}{bt})
      kind: Rule
      priority: {prio}
      services:
        - name: {svc}
          port: {port}
      middlewares:
        - name: websocket-headers"""
    )
(Path(env_dir) / "patches/ingress-host.yaml").write_text(
    "apiVersion: traefik.io/v1alpha1\n"
    "kind: IngressRoute\n"
    "metadata:\n"
    "  name: parity\n"
    "  namespace: parity\n"
    "spec:\n"
    "  $patch: replace\n"
    "  entryPoints:\n"
    "    - websecure\n"
    "  routes:\n"
    + "\n".join(blocks)
    + "\n  tls: {}\n"
)
(Path(env_dir) / "patches/cluster-issuer-email.yaml").write_text(
    "apiVersion: cert-manager.io/v1\n"
    "kind: ClusterIssuer\n"
    "metadata:\n"
    "  name: letsencrypt\n"
    "spec:\n"
    "  acme:\n"
    f"    email: {email}\n"
    "    server: https://acme-v02.api.letsencrypt.org/directory\n"
    "    privateKeySecretRef:\n"
    "      name: letsencrypt-account\n"
    "    solvers:\n"
    "      - http01:\n"
    "          ingress:\n"
    "            class: traefik\n"
)
PY

echo "rendered staging overlay registry=${IMAGE_REGISTRY} tag=${IMAGE_TAG} host=${APP_HOST}"
